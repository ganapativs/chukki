// Backgrounds: the theme's background (one layer group fixed to the window, with optional far/mid/near Retina-parallel
// parallax strata), the grid that moves with the canvas, and the depth effect. DESIGN.md section 2.
// Every procedural world is rendered at native Retina pixel resolution (1 texel == 1 physical pixel) via a lazy
// Metal compute shader library (with a multi-core CPU fallback if Metal is unavailable), cached in a tight
// single-world store, and animated purely via spring-driven, pixel-snapped CATransform3D translations (m34 = 0,
// zero oblique tilt blur, 0% idle CPU).
import AppKit
import CoreImage
import ImageIO
import Metal
import MetalFX
import QuartzCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Strength of a grid dot or line of rank r (0 = finest, 3 = every 8th) when the finer level has come in by u
/// (0...1). At each zoom doubling rank r becomes r-1 as u goes 0 to 1, so nothing pops. Every 4th dot of the
/// visible level is brighter (`major`).
func gridAlpha(_ r: Int, _ u: CGFloat, minor: CGFloat, major: CGFloat) -> CGFloat {
    [minor * u, minor, minor + (major - minor) * u, major][min(max(r, 0), 3)]
}

enum Backgrounds {
    // pictures over 4 ms are made here, never on the main thread
    static let queue = DispatchQueue(label: "chukki.backgrounds", qos: .userInitiated)
    /// macOS's blur behind a window, with a radius (iTerm2 uses it; it has no public form). nil: this macOS has it no more, and
    /// the picture stays.
    static let setBlur: (@convention(c) (UInt32, Int, Int32) -> Int32)? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "CGSSetWindowBackgroundBlurRadius"
    ).map { unsafeBitCast($0, to: (@convention(c) (UInt32, Int, Int32) -> Int32).self) }
    static let ci = CIContext(options: [.cacheIntermediates: false])
    static var why = ""  // queue only: why the last desktop picture was not made
    static var dark: CGFloat = 0  // queue only: how dark the last glass is
    static var shot = false  // queue only: the last look for the wallpaper took a new picture of it
    /// The desktop picture at the screen's own pixels: Desktop's, when none can be taken (a full screen Space has none).
    static let deskFile =
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("Chukki/desktop.jpg")

    /// One pre-baked depth stratum of a procedural world. `unitRect` is in normalized bottom-up canvas coordinates
    /// (`y = 0` bottom, `y = 1` top), letting transparent sky rows stay unallocated while preserving 1:1 Retina pixels.
    /// When `inverseParallax` is true, specular catchlight strata glide opposite to camera motion across veins/water.
    struct ParallaxPlane {
        let image: CGImage
        let depth: CGFloat
        let opacity: Float
        let unitRect: CGRect
        let inverseParallax: Bool

        init(
            image: CGImage,
            depth: CGFloat,
            opacity: Float = 1,
            unitRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
            inverseParallax: Bool = false
        ) {
            self.image = image
            self.depth = depth
            self.opacity = opacity
            self.unitRect = unitRect
            self.inverseParallax = inverseParallax
        }
    }

    // MARK: Tight Memory Cache & Pressure Relief

    /// Holds at most 1 full-screen canvas world (stratum 0 at native 4K-6K Retina, soft atmospheric overlays at 0.5x
    /// = ~51-57 MB for plate worlds, <= 81 MB for analytical Citadel) plus a compact 8 MB LRU ring for Settings swatches.
    static let maxCacheBytes = 96 * 1024 * 1024
    private static let maxSwatchBytes = 8 * 1024 * 1024
    private static let cacheLock = NSLock()
    private static var activeWorld: (key: String, planes: [ParallaxPlane], bytes: Int)?
    private static var swatchStore: [String: (planes: [ParallaxPlane], bytes: Int)] = [:]
    private static var swatchOrder: [String] = []
    private static var swatchBytes = 0
    private static var pressureSource: DispatchSourceMemoryPressure?

    static var cachedBytes: Int {
        cacheLock.withLock { (activeWorld?.bytes ?? 0) + swatchBytes }
    }

    static var cachedWorldCount: Int {
        cacheLock.withLock { activeWorld == nil ? 0 : 1 }
    }

    /// Drops the cached full-screen world, swatch planes, active MetalFX plate, texture tiles, and Core Image pools.
    static func clearCache() {
        cacheLock.withLock {
            activeWorld = nil
            swatchStore.removeAll()
            swatchOrder.removeAll()
            swatchBytes = 0
        }
        if Thread.isMainThread { worldPlanesReady = nil } else { DispatchQueue.main.async { worldPlanesReady = nil } }
        MetalWorldRenderer.shared?.clearActivePlate()
        tileLock.withLock { tiles.removeAll() }
        ci.clearCaches()
        malloc_zone_pressure_relief(nil, 0)
    }

    static var settingsOpen: Bool {
        get { MetalWorldRenderer.settingsOpen }
        set {
            let wasOpen = MetalWorldRenderer.settingsOpen
            MetalWorldRenderer.settingsOpen = newValue
            if wasOpen && !newValue { clearSwatchCache() }
        }
    }

    static func clearActivePlate() {
        MetalWorldRenderer.clearActivePlate()
    }

    /// Marks the active 4K GPU world plate volatile while the canvas is off-space or occluded so macOS can reclaim
    /// VRAM under pressure and reloads transparently if purged before the next render.
    static func markActiveWorldVolatile() {
        MetalWorldRenderer.shared?.markActivePlateVolatile()
    }

    /// Drops only the Settings swatch LRU cache while keeping the active canvas world intact.
    static func clearSwatchCache() {
        cacheLock.withLock {
            swatchStore.removeAll()
            swatchOrder.removeAll()
            swatchBytes = 0
        }
    }

    /// Drops only the full-screen canvas world and active plate once switching to a non-world theme completes.
    static func clearActiveWorld() {
        cacheLock.withLock { activeWorld = nil }
        if Thread.isMainThread { worldPlanesReady = nil } else { DispatchQueue.main.async { worldPlanesReady = nil } }
        MetalWorldRenderer.shared?.clearActivePlate()
        ci.clearCaches()
        malloc_zone_pressure_relief(nil, 0)
    }

    static func installMemoryPressureMonitorIfNeeded() {
        cacheLock.withLock {
            guard pressureSource == nil else { return }
            let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
            src.setEventHandler {
                SystemPressure.noteMemoryPressure()
                clearCache()
            }
            src.resume()
            pressureSource = src
        }
    }

    private static func imageCost(_ img: CGImage) -> Int {
        max(1, img.bytesPerRow * img.height)
    }

    private static func isSwatchSize(_ w: Int, _ h: Int) -> Bool {
        w <= 512 && h <= 360
    }

    private static func cachedPlanes(for key: String, swatch: Bool) -> [ParallaxPlane]? {
        cacheLock.withLock {
            if swatch {
                guard let hit = swatchStore[key] else { return nil }
                if let idx = swatchOrder.firstIndex(of: key) { swatchOrder.remove(at: idx) }
                swatchOrder.append(key)
                return hit.planes
            }
            return activeWorld?.key == key ? activeWorld?.planes : nil
        }
    }

    static func cachedPlanes(
        for th: Theme,
        size: CGSize,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil,
        scale: CGFloat = 1
    ) -> [ParallaxPlane]? {
        guard case .world(var recipe) = th.backdrop, recipe.kind == .citadel else { return nil }
        let reqW = max(24, size.width * max(scale, 1))
        let reqH = max(24, size.height * max(scale, 1))
        let maxSide: CGFloat = 6144
        let down = max(reqW, reqH) > maxSide ? maxSide / max(reqW, reqH) : 1
        let pw = max(24, Int((reqW * down).rounded()))
        let ph = max(16, Int((reqH * down).rounded()))
        let v = min(max(variant ?? th.variant, 0), 7)
        if let lightAngle, lightAngle.isFinite {
            let rem = lightAngle.truncatingRemainder(dividingBy: 360)
            recipe.lightAngle = rem < 0 ? rem + 360 : rem
        }
        let key =
            "\(recipe.kind.rawValue)|v\(v)|a\(Int(recipe.lightAngle.rounded()))|"
            + "\(hexText(th.base)),\(hexText(recipe.tone)),\(hexText(recipe.accent))|\(pw)x\(ph)"
        return cachedPlanes(for: key, swatch: false)
    }

    private static func storePlanes(_ planes: [ParallaxPlane], for key: String, swatch: Bool) {
        let cost = planes.reduce(0) { $0 + imageCost($1.image) }
        installMemoryPressureMonitorIfNeeded()
        cacheLock.withLock {
            if swatch {
                guard cost <= maxSwatchBytes else { return }
                if let old = swatchStore.removeValue(forKey: key) {
                    swatchBytes -= old.bytes
                    swatchOrder.removeAll { $0 == key }
                }
                while !swatchOrder.isEmpty && swatchBytes + cost > maxSwatchBytes {
                    let victim = swatchOrder.removeFirst()
                    if let dropped = swatchStore.removeValue(forKey: victim) {
                        swatchBytes -= dropped.bytes
                    }
                }
                swatchStore[key] = (planes, cost)
                swatchOrder.append(key)
                swatchBytes += cost
            } else {
                guard cost <= maxCacheBytes else { return }
                activeWorld = (key, planes, cost)
            }
        }
    }

    // MARK: Cached Parallax Settings

    fileprivate static var cachedDepthEnabled = true
    fileprivate static var cachedParallaxStrength: CGFloat = 0.60

    static func syncParallaxSettings() {
        let s = Settings.shared
        let depthOn = s.bool(.depth)
        let strength = s.bgParallaxLevel
        cachedDepthEnabled = depthOn
        cachedParallaxStrength = strength
        parallaxLock.withLock {
            spring.intensity = depthOn ? strength : 0
            spring.calm = calm || !depthOn || strength <= 0.0005
        }
        if calm || !depthOn || strength <= 0.0005 {
            stopParallaxSpring()
        }
    }

    // MARK: CoreGraphics Helpers

    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static func context(_ w: Int, _ h: Int) -> CGContext? {
        guard w > 0, h > 0 else { return nil }
        return CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: sRGBSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    static func cg(_ c: [NSColor]) -> CGGradient {
        CGGradient(colorsSpace: sRGBSpace, colors: c.map(\.cgColor) as CFArray, locations: nil)
            ?? CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [NSColor.black.cgColor, NSColor.black.cgColor] as CFArray,
                locations: nil)!
    }
    static func cg(_ stops: [(NSColor, CGFloat)]) -> CGGradient {
        let locs = stops.map(\.1)
        return locs.withUnsafeBufferPointer { ptr in
            CGGradient(
                colorsSpace: sRGBSpace,
                colors: stops.map { $0.0.cgColor } as CFArray,
                locations: ptr.baseAddress)
                ?? CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor.black.cgColor, NSColor.black.cgColor] as CFArray, locations: nil)!
        }
    }

    /// Applies ±1 LSB interleaved gradient noise (Jimenez) directly into an opaque 8-bit sRGB pixel buffer so smooth
    /// gradients and blurred backdrops show zero Mach bands without needing a separate tiled replicator overlay.
    static func applyIGNDither(_ c: CGContext) {
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let w = c.width
        let h = c.height
        let stride = c.bytesPerRow
        for y in 0..<h {
            let row = p + y * stride
            let fy = 0.00583715 * Double(y)
            for x in 0..<w {
                let ign = (52.9829189 * ((0.06711056 * Double(x) + fy).truncatingRemainder(dividingBy: 1.0)))
                    .truncatingRemainder(dividingBy: 1.0)
                // Symmetric {-1, 0, +1} LSB keeps flat fills within <= 2/255 across edges while eliminating 8-bit banding.
                let d = ign < (1.0 / 3.0) ? -1 : (ign > (2.0 / 3.0) ? 1 : 0)
                if d == 0 { continue }
                let q = row + x * 4
                q[0] = UInt8(clamping: Int(q[0]) + d)
                q[1] = UInt8(clamping: Int(q[1]) + d)
                q[2] = UInt8(clamping: Int(q[2]) + d)
            }
        }
    }

    /// Pre-bakes a static radial or axial drawn background (base + light + IGN dither) once off the main thread into
    /// an opaque CGImage so WindowServer composites a single opaque texture instead of per-frame gradient shaders and
    /// hundreds of replicator dither quads.
    static func bakeDrawnLight(_ th: Theme, size: CGSize, gradient: Gradient, wide: Bool) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        // Cap long edge at 2560 px so 4K/5K HiDPI screens keep full 1:1 point resolution matching mesh themes.
        let maxSide: CGFloat = 2560
        let k = min(1, maxSide / max(size.width, size.height))
        let w = max(64, Int((size.width * k).rounded()))
        let h = max(64, Int((size.height * k).rounded()))
        guard let c = context(w, h) else { return nil }
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        c.setFillColor(th.base.cgColor)
        c.fill(r)
        let at = { (p: CGPoint) in CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }
        switch th.backdrop {
        case .radial(let light, let a, let b):
            let scale: CGFloat = wide ? 1.8 : 1.0
            let col = wide ? mix(light, over: th.base, 0.6) : light
            let rx = max(abs(b.x - a.x) * scale * r.width, 1)
            let ry = max(abs(b.y - a.y) * scale * r.height, 1)
            c.saveGState()
            c.translateBy(x: at(a).x, y: at(a).y)
            c.scaleBy(x: rx, y: ry)
            c.drawRadialGradient(
                cg([col, th.base]), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1,
                options: .drawsAfterEndLocation)
            c.restoreGState()
        case .axial:
            guard !wide else { return nil }
            let (a, b) = gradient.points
            c.drawLinearGradient(
                cg(gradient.shown.colors), start: at(a), end: at(b),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        default:
            return nil
        }
        applyIGNDither(c)
        return c.makeImage()
    }

    // MARK: Retina-Parallel Spring Parallax Engine (m34 = 0, Zero Tilt Blur, 0% Idle CPU)

    private struct HostState {
        weak var host: CALayer?
        var planeLayers: [CALayer] = []
        var depths: [CGFloat] = []
        var unitRects: [CGRect] = []
        var inverseFlags: [Bool] = []
        var backingScale: CGFloat = 2
        var themeStrength: CGFloat = 1.0
        var bleed: CGFloat = 64
        var lastSignature: (Int, Int, Int, Int, Int, Bool) = (Int.min, Int.min, Int.min, Int.min, Int.min, false)
    }

    private struct SpringState {
        var curPtr = CGPoint(x: 0.5, y: 0.5)
        var velPtr = CGPoint.zero
        var targetPtr = CGPoint(x: 0.5, y: 0.5)
        var curCam = CGPoint.zero
        var velCam = CGPoint.zero
        var targetCam = CGPoint.zero
        var curScale: CGFloat = 1
        var targetScale: CGFloat = 1
        var intensity: CGFloat = 0.6
        var calm = false
    }

    private static let parallaxLock = NSLock()
    private static var hosts: [ObjectIdentifier: HostState] = [:]
    private static var primaryHostID: ObjectIdentifier?
    private static var spring = SpringState()
    private static var springActive = false

    /// Conservative bleed margin guaranteeing zero exposed border seams under maximum parallel displacement
    /// (±34 pt camera + ±16 pt pointer = ±50 pt) across every screen aspect ratio.
    static func parallaxBleed(for bounds: CGRect) -> CGFloat {
        max(56, (max(bounds.width, bounds.height) * 0.042).rounded(.up))
    }

    /// Computes a stratum's exact layer frame inside `host` given its `unitRect` and the parallax bleed envelope.
    private static func planeFrame(for bounds: CGRect, bleed: CGFloat, unitRect: CGRect) -> CGRect {
        let env = bounds.insetBy(dx: -bleed, dy: -bleed)
        return CGRect(
            x: env.minX + unitRect.minX * env.width,
            y: env.minY + unitRect.minY * env.height,
            width: unitRect.width * env.width,
            height: unitRect.height * env.height
        )
    }

    /// Attaches or updates pre-baked procedural strata inside `host`, disabling implicit Core Animation actions so
    /// frames and pixel-snapped transforms commit instantaneously in the render server.
    static func attachParallaxPlanes(
        _ planes: [ParallaxPlane],
        in host: CALayer,
        bounds: CGRect,
        backingScale: CGFloat = 2,
        parallaxStrength: CGFloat = 1.0
    ) {
        let bleed = parallaxBleed(for: bounds)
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
                l.staysSharpWhenSmaller()
                host.addSublayer(l)
                return l
            }
        }

        for (i, plane) in planes.enumerated() {
            let l = existing[i]
            l.transform = CATransform3DIdentity
            let frame = planeFrame(for: bounds, bleed: bleed, unitRect: plane.unitRect)
            l.frame = frame
            l.contents = plane.image
            l.contentsScale = max(1, min(backingScale, CGFloat(plane.image.width) / max(frame.width, 1)))
            l.opacity = plane.opacity
            l.isOpaque = i == 0 && plane.opacity >= 0.999 && plane.unitRect == CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        CATransaction.commit()

        let state = HostState(
            host: host,
            planeLayers: existing,
            depths: planes.map(\.depth),
            unitRects: planes.map(\.unitRect),
            inverseFlags: planes.map(\.inverseParallax),
            backingScale: max(backingScale, 1),
            themeStrength: min(max(parallaxStrength, 0), 1),
            bleed: bleed,
            lastSignature: (Int.min, Int.min, Int.min, Int.min, Int.min, false))
        parallaxLock.withLock {
            hosts = hosts.filter { $0.value.host != nil }
            hosts[id] = state
            if primaryHostID == nil { primaryHostID = id }
        }
    }

    /// Resizes existing parallax sublayers synchronously during live window resizes before re-bake arrives.
    static func resizeParallaxPlanes(in host: CALayer, bounds: CGRect) {
        let id = ObjectIdentifier(host)
        let snapshot = parallaxLock.withLock { hosts[id] }
        guard let state = snapshot, !state.planeLayers.isEmpty else { return }
        let bleed = parallaxBleed(for: bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, l) in state.planeLayers.enumerated() {
            let current = l.transform
            l.transform = CATransform3DIdentity
            l.frame = planeFrame(for: bounds, bleed: bleed, unitRect: state.unitRects[i])
            l.transform = current
        }
        CATransaction.commit()
        parallaxLock.withLock { hosts[id]?.bleed = bleed }
    }

    /// Removes any attached parallax plane sublayers when switching to a classic single-layer theme.
    static func detachParallaxPlanes(from host: CALayer) {
        stopParallaxSpring()
        let id = ObjectIdentifier(host)
        let layers = parallaxLock.withLock { hosts.removeValue(forKey: id)?.planeLayers ?? [] }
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

    /// Pure Retina-parallel multi-stratum transform solver (`m34 = 0`, zero rotation/tilt resampling blur).
    /// Translates each depth plane differentially along XY (inverted for specular catchlight strata) with optional
    /// device-pixel snapping at rest. Returns identity transforms when `calm == true` or `intensity <= 0`.
    static func computeParallaxTransforms(
        cameraOffset: CGPoint,
        scale: CGFloat,
        pointer: CGPoint = CGPoint(x: 0.5, y: 0.5),
        intensity: CGFloat = 0.6,
        calm: Bool = calm,
        depths: [CGFloat] = [-1.0, -0.35, 0.38],
        inverseFlags: [Bool]? = nil,
        snapScale: CGFloat = 0
    ) -> [CATransform3D] {
        let strength = min(max(intensity, 0), 1)
        guard !calm, strength > 0.0005, !depths.isEmpty else {
            return Array(repeating: CATransform3DIdentity, count: depths.count)
        }
        let panX = CGFloat(tanh(Double(cameraOffset.x) / 960.0))
        let panY = CGFloat(tanh(Double(cameraOffset.y) / 960.0))
        let safeScale = max(Double(scale), 0.05)
        let zoomPull = CGFloat(tanh(log2(safeScale / 0.5) * 0.42))
        let px = min(max((pointer.x - 0.5) * 2.0, -1.0), 1.0)
        let py = min(max((pointer.y - 0.5) * 2.0, -1.0), 1.0)

        return depths.enumerated().map { idx, d in
            let isInverse = inverseFlags.map { idx < $0.count && $0[idx] } ?? false
            // Far sky shifts least (0.20), mid architecture/terrain shifts moderately (0.52), near veil/crest shifts
            // most (0.90). Specular catchlight strata slide counter-direction (-0.65×) so glints sweep across veins.
            let rawMobility = min(max(0.20 + (d + 1.0) * 0.48, 0.16), 0.96)
            let mobility = isInverse ? -rawMobility * 0.65 : rawMobility
            var dx = (panX * 26.0 + px * 16.0) * mobility * strength
            var dy = (panY * 20.0 + py * 12.0) * mobility * strength
            if snapScale > 0 {
                dx = (dx * snapScale).rounded() / snapScale
                dy = (dy * snapScale).rounded() / snapScale
            }
            let zScale = 1.0 + zoomPull * 0.020 * abs(rawMobility) * strength
            var t = CATransform3DMakeTranslation(dx, dy, 0)
            if abs(zScale - 1.0) > 0.0005 {
                t = CATransform3DScale(t, zScale, zScale, 1)
            }
            return t
        }
    }

    /// Commits pixel-exact parallel parallax transforms immediately (used by direct callers, tests, and spring ticks).
    static func applyParallax(
        in host: CALayer? = nil,
        cameraOffset: CGPoint,
        scale: CGFloat,
        pointer: CGPoint = CGPoint(x: 0.5, y: 0.5),
        intensity: CGFloat = 0.6,
        calm: Bool = calm,
        snapToPixels: Bool = true
    ) {
        let (id, snapshot): (ObjectIdentifier?, HostState?) = parallaxLock.withLock {
            let key = host.map(ObjectIdentifier.init) ?? primaryHostID
            return (key, key.flatMap { hosts[$0] })
        }
        guard let id, let state = snapshot, let hostLayer = state.host, !state.planeLayers.isEmpty else { return }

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
                snapToPixels
            )
        if state.lastSignature == sig { return }

        let transforms = computeParallaxTransforms(
            cameraOffset: cameraOffset,
            scale: scale,
            pointer: unitPtr,
            intensity: effective,
            calm: inactive,
            depths: state.depths,
            inverseFlags: state.inverseFlags,
            snapScale: snapToPixels ? state.backingScale : 0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, transform) in zip(state.planeLayers, transforms) {
            layer.transform = transform
        }
        CATransaction.commit()

        parallaxLock.withLock {
            hosts[id]?.lastSignature = sig
            if !springActive {
                spring.curCam = cameraOffset
                spring.targetCam = cameraOffset
                spring.velCam = .zero
                spring.curScale = scale
                spring.targetScale = scale
                spring.curPtr = unitPtr
                spring.targetPtr = unitPtr
                spring.velPtr = .zero
            }
        }
    }

    /// Drives critically-damped physical spring inertia (`response = 0.30 s, damping = 1.0`) for pointer parallax on
    /// the primary canvas window, stepped inside `CanvasView.frame(_:)`'s single per-frame CATransaction (no competing
    /// CADisplayLink). Automatically stops at rest for 0.0% idle CPU & 0 wakeups/s.
    static func steerParallax(
        in host: CALayer,
        view: NSView,
        cameraOffset: CGPoint,
        scale: CGFloat,
        pointer: CGPoint,
        intensity: CGFloat,
        calm: Bool
    ) {
        let clamped = CGPoint(x: min(max(pointer.x, 0), 1), y: min(max(pointer.y, 0), 1))
        if calm || intensity <= 0.0005 {
            stopParallaxSpring()
            parallaxLock.withLock {
                spring.curPtr = clamped
                spring.targetPtr = clamped
                spring.velPtr = .zero
                spring.curCam = cameraOffset
                spring.targetCam = cameraOffset
                spring.velCam = .zero
                spring.curScale = scale
                spring.targetScale = scale
                spring.intensity = 0
                spring.calm = true
            }
            applyParallax(
                in: host, cameraOffset: cameraOffset, scale: scale, pointer: clamped,
                intensity: 0, calm: true, snapToPixels: true)
            return
        }

        let activate = view.window != nil
        parallaxLock.withLock {
            spring.targetPtr = clamped
            spring.targetCam = cameraOffset
            spring.targetScale = scale
            spring.intensity = intensity
            spring.calm = false
            if activate { springActive = true }
        }
        if activate {
            (view as? CanvasView)?.wake()
        }
    }

    static var isParallaxSpringRunning: Bool {
        parallaxLock.withLock { springActive }
    }

    /// Where the pointer's part of the backdrop stood, if it was on its way: a move of the view goes on from there.
    @discardableResult static func stopParallaxSpring() -> CGPoint? {
        parallaxLock.withLock {
            defer { springActive = false }
            return springActive ? spring.curPtr : nil
        }
    }

    /// Advances pointer parallax spring by `dt` inside `CanvasView.frame(_:)`'s single per-frame CATransaction.
    /// Returns true while the spring is still settling so `CanvasView.link` stays awake until rest.
    @discardableResult
    static func stepParallax(dt rawDt: CFTimeInterval) -> Bool {
        let state:
            (
                active: Bool, targetPtr: CGPoint, curPtr: CGPoint, velPtr: CGPoint,
                targetCam: CGPoint, curCam: CGPoint, velCam: CGPoint,
                curScale: CGFloat, targetScale: CGFloat, intensity: CGFloat, isCalm: Bool
            ) = parallaxLock.withLock {
                (
                    springActive,
                    spring.targetPtr, spring.curPtr, spring.velPtr,
                    spring.targetCam, spring.curCam, spring.velCam,
                    spring.curScale, spring.targetScale,
                    spring.intensity, spring.calm
                )
            }
        guard state.active else { return false }

        if state.isCalm || calm || !cachedDepthEnabled || state.intensity <= 0.0005 {
            stopParallaxSpring()
            applyParallax(
                cameraOffset: state.targetCam, scale: state.targetScale, pointer: state.targetPtr,
                intensity: 0, calm: true, snapToPixels: true)
            return false
        }

        let dt = CGFloat(min(max(rawDt, 0.001), 0.034))
        let omega: CGFloat = (2 * .pi) / 0.30  // critically damped 0.30 s response
        func advance(_ x: CGFloat, _ v: CGFloat, _ to: CGFloat) -> (CGFloat, CGFloat) {
            let d = x - to
            let c = v + omega * d
            let e = exp(-omega * dt)
            return (to + (d + c * dt) * e, (v - omega * c * dt) * e)
        }

        let (nx, nvx) = advance(state.curPtr.x, state.velPtr.x, state.targetPtr.x)
        let (ny, nvy) = advance(state.curPtr.y, state.velPtr.y, state.targetPtr.y)
        let (cx, cvx) = advance(state.curCam.x, state.velCam.x, state.targetCam.x)
        let (cy, cvy) = advance(state.curCam.y, state.velCam.y, state.targetCam.y)
        let ns = state.curScale + (state.targetScale - state.curScale) * min(1, omega * dt)

        let ptrErr = hypot(nx - state.targetPtr.x, ny - state.targetPtr.y)
        let ptrVel = hypot(nvx, nvy)
        let camErr = hypot(cx - state.targetCam.x, cy - state.targetCam.y)
        let settled = ptrErr < 0.0004 && ptrVel < 0.002 && camErr < 0.4 && abs(ns - state.targetScale) < 0.0005

        parallaxLock.withLock {
            if settled {
                spring.curPtr = state.targetPtr
                spring.velPtr = .zero
                spring.curCam = state.targetCam
                spring.velCam = .zero
                spring.curScale = state.targetScale
                springActive = false
            } else {
                spring.curPtr = CGPoint(x: nx, y: ny)
                spring.velPtr = CGPoint(x: nvx, y: nvy)
                spring.curCam = CGPoint(x: cx, y: cy)
                spring.velCam = CGPoint(x: cvx, y: cvy)
                spring.curScale = ns
            }
        }

        applyParallax(
            cameraOffset: settled ? state.targetCam : CGPoint(x: cx, y: cy),
            scale: settled ? state.targetScale : ns,
            pointer: settled ? state.targetPtr : CGPoint(x: nx, y: ny),
            intensity: state.intensity,
            calm: false,
            snapToPixels: settled)
        return !settled
    }

    // MARK: Backdrop, Native-Retina Multi-Stratum Baker & Swatches

    /// Pre-bakes strata for `.world` or `.custom` themes:
    /// - `Citadel`: 3 native-Retina procedural Metal parallax strata (`far`, `mid`, `near` haze).
    /// - Photographic plates (`Thar`, `Taj`, `Borealis`, `Spiti`) & `.custom`: single-plane 1:1 native 4K backdrop
    ///   (zero redundant mist/vignette strata, saving ~66-82 MB RAM per world).
    static func planes(
        _ th: Theme,
        size: CGSize,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil,
        scale: CGFloat = 1,
        swatch explicitSwatch: Bool = false
    ) -> [ParallaxPlane] {
        let reqW = max(24, size.width * max(scale, 1))
        let reqH = max(24, size.height * max(scale, 1))
        let maxSide: CGFloat = 6144
        let down = max(reqW, reqH) > maxSide ? maxSide / max(reqW, reqH) : 1
        let pw = max(24, Int((reqW * down).rounded()))
        let ph = max(16, Int((reqH * down).rounded()))
        let swatch = explicitSwatch || isSwatchSize(pw, ph)

        switch th.backdrop {
        case .custom(let id):
            let img =
                swatch
                ? (CustomWallStore.thumbnailImage(id: id)
                    ?? CustomWallStore.fullImage(id: id, maxSize: size, scale: scale, cacheAsActive: false))
                : CustomWallStore.fullImage(id: id, maxSize: size, scale: scale)
            guard let img else { return [] }
            return [ParallaxPlane(image: img, depth: 0, opacity: 1)]
        case .world(var recipe):
            if recipe.kind != .citadel {
                guard let img = photoBackdrop(kind: recipe.kind, size: size, scale: scale, swatch: swatch) else {
                    return []
                }
                return [ParallaxPlane(image: img, depth: 0, opacity: 1)]
            }
            let v = min(max(variant ?? th.variant, 0), 7)
            if let lightAngle, lightAngle.isFinite {
                let rem = lightAngle.truncatingRemainder(dividingBy: 360)
                recipe.lightAngle = rem < 0 ? rem + 360 : rem
            }
            let key =
                "\(recipe.kind.rawValue)|v\(v)|a\(Int(recipe.lightAngle.rounded()))|"
                + "\(hexText(th.base)),\(hexText(recipe.tone)),\(hexText(recipe.accent))|\(pw)x\(ph)"
            if let hit = cachedPlanes(for: key, swatch: swatch) { return hit }

            // Evict the previous full-screen world BEFORE allocating new 4K strata so peak CG Raster RAM never
            // doubles during world switches.
            if !swatch {
                cacheLock.withLock { activeWorld = nil }
            }
            let built = autoreleasepool {
                renderWorldPlanes(
                    base: th.base, light: th.light, recipe: recipe, variant: v, width: pw, height: ph, swatch: swatch)
            }
            if !built.isEmpty { storePlanes(built, for: key, swatch: swatch) }
            if !swatch { malloc_zone_pressure_relief(nil, 0) }
            return built
        default:
            return []
        }
    }

    /// Renders one of the 4 photographic world plates (`Thar`, `Taj`, `Borealis`, `Spiti`) as a clean single-plane
    /// 1:1 Retina backdrop (zero mist/vignette extra bitmaps, zero fake flip/relighting). Swatches decode a bounded
    /// ImageIO thumbnail directly on CPU (0 Metal, 0 MetalFX). Full-screen renders upscale once via MetalFX Spatial
    /// Scaler when smaller than display pixels and immediately purge all GPU textures (0 MB persistent VRAM).
    static func photoBackdrop(kind: WorldKind, size: CGSize, scale: CGFloat, swatch: Bool) -> CGImage? {
        let reqW = max(24, size.width * max(scale, 1))
        let reqH = max(24, size.height * max(scale, 1))
        let maxSide: CGFloat = 6144
        let down = max(reqW, reqH) > maxSide ? maxSide / max(reqW, reqH) : 1
        let pw = max(24, Int((reqW * down).rounded()))
        let ph = max(16, Int((reqH * down).rounded()))
        let isSwatch = swatch || isSwatchSize(pw, ph)
        let key = "photo|\(kind.assetID)|\(pw)x\(ph)"
        if let hit = cachedPlanes(for: key, swatch: isSwatch)?.first?.image { return hit }

        if !isSwatch {
            cacheLock.withLock { activeWorld = nil }
        }
        guard let url = locatePlateURL(for: kind) else { return nil }
        let built: CGImage? = autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            if isSwatch {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(pw, ph) * 2,
                ]
                guard
                    let raw = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                        ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
                else { return nil }
                return aspectFillCrop(raw, width: pw, height: ph)
            }
            guard let raw = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            let plate: CGImage
            if raw.width < pw || raw.height < ph, let gpu = MetalWorldRenderer.shared {
                let targetScale = max(
                    CGFloat(pw) / CGFloat(max(raw.width, 1)), CGFloat(ph) / CGFloat(max(raw.height, 1)))
                // Apply one uniform scale capped at 3840x2160 so aspect ratio stays intact and neither axis shrinks.
                let cappedScale = min(
                    targetScale,
                    3840.0 / CGFloat(max(raw.width, 1)),
                    2160.0 / CGFloat(max(raw.height, 1)))
                if cappedScale > 1.0 {
                    let upW = max(raw.width, Int((CGFloat(raw.width) * cappedScale).rounded()))
                    let upH = max(raw.height, Int((CGFloat(raw.height) * cappedScale).rounded()))
                    plate = gpu.upscalePlateOnce(raw, outW: upW, outH: upH, label: kind.assetID) ?? raw
                } else {
                    plate = raw
                }
            } else {
                plate = raw
            }
            return aspectFillCrop(plate, width: pw, height: ph)
        }
        if let built {
            storePlanes([ParallaxPlane(image: built, depth: 0, opacity: 1)], for: key, swatch: isSwatch)
            if !isSwatch { malloc_zone_pressure_relief(nil, 0) }
        }
        return built
    }

    static func locatePlateURL(for kind: WorldKind) -> URL? {
        if let u = Bundle.main.url(forResource: kind.assetID, withExtension: "heic", subdirectory: "worlds") {
            return u
        }
        let fm = FileManager.default
        for path in [
            "Chukki.app/Contents/Resources/worlds/\(kind.assetID).heic",
            "assets/worlds/\(kind.assetID).heic",
        ] {
            let u = URL(fileURLWithPath: path)
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// Aspect-fill center-crop of `src` into exact `(width, height)` sRGB pixels with high-quality filtering.
    static func aspectFillCrop(_ src: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, src.width > 0, src.height > 0 else { return nil }
        let srcW = CGFloat(src.width)
        let srcH = CGFloat(src.height)
        let dstAspect = CGFloat(width) / CGFloat(height)
        let srcAspect = srcW / srcH
        let cropRect: CGRect
        if srcAspect > dstAspect {
            let cw = srcH * dstAspect
            cropRect = CGRect(x: ((srcW - cw) * 0.5).rounded(), y: 0, width: cw.rounded(), height: srcH)
        } else {
            let ch = srcW / dstAspect
            cropRect = CGRect(x: 0, y: ((srcH - ch) * 0.5).rounded(), width: srcW, height: ch.rounded())
        }
        let clipped = cropRect.intersection(CGRect(x: 0, y: 0, width: srcW, height: srcH))
        let cropped =
            (!clipped.isNull && clipped.width >= 1 && clipped.height >= 1) ? (src.cropping(to: clipped) ?? src) : src
        guard let c = context(width, height) else { return cropped }
        c.interpolationQuality = .high
        c.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage() ?? cropped
    }

    /// Stores or retrieves a single-plane custom image inside `Backgrounds`'s bounded single-world cache.
    fileprivate static func cachedCustomImage(for key: String) -> CGImage? {
        cachedPlanes(for: key, swatch: false)?.first?.image
    }

    fileprivate static func evictActiveWorldForBake() {
        cacheLock.withLock { activeWorld = nil }
    }

    fileprivate static func storeCustomImage(_ img: CGImage, for key: String) {
        storePlanes([ParallaxPlane(image: img, depth: 0, opacity: 1)], for: key, swatch: false)
        malloc_zone_pressure_relief(nil, 0)
    }

    /// The picture of a bitmap theme for `size` points.
    /// - Texture: its repeatable tile at `Texture.scale`.
    /// - Mesh: `size / 4` when `scale <= 1` (compatibility invariant), `size / 2` on Retina (`scale >= 2`).
    /// - Halftone: 1 pixel per cell, integer-upscaled at Retina so Space swipes never shimmer.
    /// - Clear and Frosted of a theme with a picture: `size / 2` (glass).
    /// - World: single-plane 1:1 native photographic plate (`Thar`, `Taj`, `Borealis`, `Spiti`) or composited Citadel.
    /// - Custom: aspect-fill center-cropped user image stored in `CustomWallStore`.
    static func backdrop(
        _ th: Theme,
        size: CGSize,
        shoot: CGRect? = nil,
        at: CGPoint = .zero,
        cell: CGFloat = 1,
        scale: CGFloat = 1,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil,
        finish: Finish = .sharp,
        blur: CGFloat = 0,
        dark: CGFloat = 0
    ) -> CGImage? {
        if finish != .sharp { return glass(th, size, finish, blur: blur, dark: dark, shoot: shoot) }
        if let t = th.texture { return tile(t.kind, t.color) }
        let v = min(max(variant ?? th.variant, 0), 7)
        switch th.backdrop {
        case .mesh(let blobs, let a):
            let positioned = v == 0 ? blobs : blobs.enumerated().map { $1.shifted(variant: v, index: $0) }
            if scale >= 2 {
                // Proportional 1:1 cap (max side 2048 on soft .mesh) avoids aspect distortion and single-core stalls.
                let reqW = max(8, size.width * scale)
                let reqH = max(8, size.height * scale)
                let maxSide: CGFloat = 2048
                let down = min(1, maxSide / max(reqW, reqH))
                return mesh(CGSize(width: reqW * down, height: reqH * down), th.base, positioned, a, addGrain: false)
            }
            return mesh(
                CGSize(width: size.width / 4, height: size.height / 4), th.base, positioned, a,
                addGrain: false)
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
            let pw = max(8, Int((size.width * scale).rounded()))
            let ph = max(8, Int((size.height * scale).rounded()))
            guard let c = context(pw, ph) else { return raw }
            c.interpolationQuality = .none
            c.draw(raw, in: CGRect(x: 0, y: 0, width: pw, height: ph))
            return c.makeImage() ?? raw
        case .desktop: return desk(shoot: shoot)
        case .custom(let id):
            return CustomWallStore.fullImage(id: id, maxSize: size, scale: scale)
        case .world(let recipe):
            if recipe.kind != .citadel {
                return photoBackdrop(kind: recipe.kind, size: size, scale: scale, swatch: false)
            }
            let layers = planes(th, size: size, variant: v, lightAngle: lightAngle, scale: scale)
            guard let first = layers.first else { return nil }
            if layers.count == 1 { return first.image }
            let w = first.image.width
            let h = first.image.height
            guard let c = context(w, h) else { return first.image }
            for p in layers {
                let r = CGRect(
                    x: p.unitRect.minX * CGFloat(w),
                    y: p.unitRect.minY * CGFloat(h),
                    width: p.unitRect.width * CGFloat(w),
                    height: p.unitRect.height * CGFloat(h))
                c.setAlpha(CGFloat(p.opacity))
                c.draw(p.image, in: r)
            }
            c.setAlpha(1)
            return c.makeImage() ?? first.image
        default:
            return nil
        }
    }

    /// Crisp 1:1 Retina swatch for Settings (exact integer pixel alignment, zero fractional smear).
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
        c.scaleBy(x: scale, y: scale)
        let all = CGRect(origin: .zero, size: size)
        var th = th
        let v = variant ?? (th.variant != 0 ? th.variant : Settings.shared.bgVariantIndex)
        let angle = lightAngle ?? Settings.shared.bgLightAngle(for: th)

        if th.multiPlane {
            let layers = planes(th, size: size, variant: v, lightAngle: angle, scale: scale, swatch: true)
            if !layers.isEmpty {
                c.interpolationQuality = .high
                for p in layers {
                    c.setAlpha(CGFloat(p.opacity))
                    let r = CGRect(
                        x: (p.unitRect.minX * size.width * scale).rounded() / scale,
                        y: (p.unitRect.minY * size.height * scale).rounded() / scale,
                        width: (p.unitRect.width * size.width * scale).rounded() / scale,
                        height: (p.unitRect.height * size.height * scale).rounded() / scale)
                    c.draw(p.image, in: r)
                }
                c.setAlpha(1)
            } else {
                c.setFillColor(th.base.cgColor)
                c.fill(all)
            }
        } else if case .world(let recipe) = th.backdrop {
            if let pic = photoBackdrop(kind: recipe.kind, size: size, scale: scale, swatch: true) {
                c.interpolationQuality = .high
                c.draw(pic, in: all)
            } else {
                c.setFillColor(th.base.cgColor)
                c.fill(all)
            }
        } else if case .desktop = th.backdrop {
            let pic = desk(small: Int(max(pw, ph)) * 2)
            c.interpolationQuality = .high
            if let pic = pic.flatMap({ aspectFillCrop($0, width: pw, height: ph) }) {
                c.draw(pic, in: all)
            } else {  // none taken yet
                c.setFillColor(th.base.cgColor)
                c.fill(all)
            }
        } else if case .custom(let id) = th.backdrop {
            if let pic = CustomWallStore.thumbnailImage(id: id)
                ?? CustomWallStore.fullImage(id: id, maxSize: size, scale: scale, cacheAsActive: false)
            {
                let fitted = aspectFillCrop(pic, width: pw, height: ph) ?? pic
                c.interpolationQuality = .high
                c.draw(fitted, in: all)
            } else {
                c.setFillColor(th.base.cgColor)
                c.fill(all)
            }
        } else {
            let isMesh: Bool = {
                if case .mesh = th.backdrop { return true }
                return false
            }()
            // Render mesh swatches directly at swatch size (blobs use normalized 0..1 coordinates), avoiding a
            // 1200x800 px intermediate bitmap for a 304x202 px swatch.
            let targetSize = (th.name == "Halftone" || isMesh) ? size : CGSize(width: 600, height: 400)
            let pic =
                th.bitmap
                ? backdrop(th, size: targetSize, cell: cell, scale: scale, variant: v)
                : nil
            if let pic, let t = th.texture {
                c.setFillColor(th.base.cgColor)
                c.fill(all)
                light(c, th, all, gradient)
                c.setAlpha(t.alpha)
                c.interpolationQuality = .high
                c.draw(
                    pic,
                    in: CGRect(
                        x: 0, y: 0, width: CGFloat(pic.width) / Texture.scale / 2,
                        height: CGFloat(pic.height) / Texture.scale / 2), byTiling: true)
                c.setAlpha(1)
            } else if let pic {
                c.interpolationQuality = th.name == "Halftone" ? .none : .high
                c.draw(pic, in: all)
            } else {
                if th.bitmap { th = Theme.all[0] }
                c.setFillColor(th.base.cgColor)
                c.fill(all)
                light(c, th, all, gradient)
            }
        }

        // Grid as at 50% zoom: 20 pt pitch, crisp 1-device-pixel lines / smooth dots.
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
                c.fill(CGRect(x: (mid.x + 20 * i).rounded(), y: 0, width: Tokens.hairline, height: size.height))
                c.fill(CGRect(x: 0, y: (mid.y + 20 * i).rounded(), width: size.width, height: Tokens.hairline))
            }
        }

        // Preview tile scaled cleanly inside the swatch frame (never covers the focal landmark on Taj/Thar/etc.).
        let tile = CGRect(
            x: (size.width * 0.48).rounded(), y: (size.height * 0.20).rounded(),
            width: (size.width * 0.42).rounded(), height: (size.height * 0.39).rounded())
        let shape = CGPath(roundedRect: tile, cornerWidth: 4, cornerHeight: 4, transform: nil)
        c.saveGState()
        c.setShadow(
            offset: CGSize(width: 0, height: -3 * scale), blur: 8 * scale,
            color: NSColor(white: 0, alpha: th.light ? 0.16 : 0.48).cgColor)
        c.addPath(shape)
        c.setFillColor(th.light ? .white : hex(0x232428).cgColor)
        c.fillPath()
        c.restoreGState()
        c.addPath(
            CGPath(roundedRect: tile.insetBy(dx: 0.25, dy: 0.25), cornerWidth: 4, cornerHeight: 4, transform: nil))
        c.setLineWidth(Tokens.hairline)
        c.setStrokeColor(
            (th.light ? NSColor(white: 0, alpha: 0.10) : NSColor(white: 1, alpha: th.edge > 0 ? 0.20 : 0.12)).cgColor)
        c.strokePath()
        c.setFillColor(th.ink(Tokens.inks(light: th.light).tertiary).cgColor)
        c.fill(CGRect(x: tile.minX, y: tile.maxY + 4, width: 22, height: 2.5))
        return c.makeImage()
    }

    /// The theme's light into `r` of a context, as the canvas's CAGradientLayer draws it.
    static func light(_ c: CGContext, _ th: Theme, _ r: CGRect, _ gradient: Gradient) {
        let at = { (p: CGPoint) in CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }
        switch th.backdrop {
        case .radial(let light, let a, let b):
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

    /// A mesh: each blob a C2 quintic radial fade on the base, so large transitions show zero rim or Mach stepping.
    static func mesh(
        _ size: CGSize, _ base: NSColor, _ blobs: [Blob], _ alpha: CGFloat, addGrain: Bool = false
    ) -> CGImage? {
        let w = max(8, Int(size.width))
        let h = max(8, Int(size.height))
        guard let c = context(w, h) else { return nil }
        c.setFillColor(base.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // 1 - quintic smoothstep (C2 continuous): eliminates both rim edge and inflection banding.
        let soft = (0...12).map { i -> CGFloat in
            let u = CGFloat(i) / 12
            return 1 - u * u * u * (u * (6 * u - 15) + 10)
        }
        for b in blobs {
            let at = CGPoint(x: b.x * CGFloat(w), y: b.y * CGFloat(h))
            c.drawRadialGradient(
                cg(soft.map { b.color.withAlphaComponent(alpha * $0) }), startCenter: at, startRadius: 0, endCenter: at,
                endRadius: b.r * CGFloat(w), options: [])
        }
        if addGrain { grain(c) } else { applyIGNDither(c) }
        return c.makeImage()
    }

    /// A texture's tile in its own colour, alpha-shaped (cell layer opacity sets strength), made once and kept.
    /// Contours: 384 pt (768×768 px) analytical anti-aliased iso-contours. Waves: 256×128 pt (512×256 px) exact
    /// per-pixel SDF anti-aliased Seigaiha fans (zero stair-stepping, zero `.clear` punch artifacts).
    static var tiles: [String: CGImage] = [:]
    static let tileLock = NSLock()
    static var wanted = ""
    static func tile(_ kind: Texture, _ color: NSColor) -> CGImage? {
        tileLock.lock()
        defer { tileLock.unlock() }
        let col = color.usingColorSpace(.sRGB) ?? color
        let key = "\(kind) \(col.redComponent) \(col.greenComponent) \(col.blueComponent)"
        if let t = tiles[key] { return t }
        if tiles.count > 3 { tiles = [:] }
        let pt = kind == .contours ? CGSize(width: 384, height: 384) : CGSize(width: 256, height: 128)
        let k = Texture.scale
        let w = Int(pt.width * k)
        let h = Int(pt.height * k)
        guard let c = context(w, h), let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rgb = [col.redComponent, col.greenComponent, col.blueComponent].map { Double($0) }
        let put = { (q: UnsafeMutablePointer<UInt8>, a: Double) in
            let cl = min(1.0, max(0.0, a))
            q[0] = UInt8((cl * rgb[0] * 255).rounded())
            q[1] = UInt8((cl * rgb[1] * 255).rounded())
            q[2] = UInt8((cl * rgb[2] * 255).rounded())
            q[3] = UInt8((cl * 255).rounded())
        }
        switch kind {
        case .contours:
            let waves: [(Double, Double, Double, Double)] = [
                (1, 0, 1, 0.3), (0, 2, 0.7, 1.9), (2, 1, 0.5, 4.1), (1, -3, 0.35, 2.4),
            ]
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
                    let d = abs(v - n) / max(1e-6, (gx * gx + gy * gy).squareRoot() * levels)
                    let aa = min(1.0, max(0.0, 1.15 - d))
                    put(row + x * 4, aa * (Int(n) % 5 == 0 ? 1.0 : 0.58))
                }
            }
        case .waves:
            // Exact periodic Seigaiha SDF: radius 32 pt (64 px), row pitch 16 pt (32 px), horizontal pitch 64 pt (128 px).
            let rOuter = 32.0 * Double(k)
            let radii: [(Double, Double)] = [
                (31.25 * Double(k), 1.0),
                (23.25 * Double(k), 0.70),
                (15.25 * Double(k), 0.50),
                (7.25 * Double(k), 0.35),
            ]
            let lineHalf = 0.68  // ~1.35 px stroke in 2x tile space
            let pitchX = 64.0 * Double(k)
            let pitchY = 16.0 * Double(k)
            let tileW = Double(w)
            let tileH = Double(h)
            // Front-to-back evaluation: first fan whose outer disc covers (x, y) owns the pixel cleanly.
            for y in 0..<h {
                let row = p + y * c.bytesPerRow
                let py = Double(y)
                for x in 0..<w {
                    let px = Double(x)
                    var alpha = 0.0
                    var hit = false
                    let baseRow = Int((py / pitchY).rounded())
                    for rIdx in stride(from: baseRow + 2, through: baseRow - 2, by: -1) {
                        let cy = Double(rIdx) * pitchY
                        let stagger = (rIdx & 1) == 0 ? 0.0 : pitchX * 0.5
                        let baseCol = Int(((px - stagger) / pitchX).rounded())
                        for cIdx in (baseCol - 1)...(baseCol + 1) {
                            let cx = Double(cIdx) * pitchX + stagger
                            // Wrap periodically across tile edges so seams vanish cleanly.
                            var dx = px - cx
                            if dx > tileW * 0.5 { dx -= tileW } else if dx < -tileW * 0.5 { dx += tileW }
                            var dy = py - cy
                            if dy > tileH * 0.5 { dy -= tileH } else if dy < -tileH * 0.5 { dy += tileH }
                            let dist = (dx * dx + dy * dy).squareRoot()
                            if dist <= rOuter + 1.0 {
                                for (rad, weight) in radii {
                                    let ringD = abs(dist - rad)
                                    let cov = min(1.0, max(0.0, (lineHalf + 0.7 - ringD) / 1.4))
                                    if cov > 0 { alpha = max(alpha, cov * weight) }
                                }
                                if dist <= rOuter - 0.5 {
                                    hit = true
                                    break
                                }
                            }
                        }
                        if hit { break }
                    }
                    put(row + x * 4, alpha)
                }
            }
        }
        let img = c.makeImage()
        tiles[key] = img
        return img
    }

    /// One step up, down or none per pixel, the same every time, preventing 8-bit gradient banding.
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

    /// Halftone: warm print. Bayer 8x8 dither of lit cells (#3A352E) on #0A0A0A, densest at lamp `at`.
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
            let dy = Double(y) - cy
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

    /// Half-resolution pixel dimensions for `.clear`/`.frosted` baked glass finishes; flooring prevents 1 pt
    /// notch-clamp differences (e.g. 1084 vs 1085) from invalidating the cache and re-baking at launch.
    static func glassHalfSize(_ size: CGSize) -> CGSize {
        CGSize(width: max(8, floor(size.width / 2)), height: max(8, floor(size.height / 2)))
    }
    /// Clear and Frosted: the theme's picture, blurred at half `size` and as dark as text on it needs (a light theme: as
    /// white). Made once and shown as a still picture, so a frame costs what it does without: nothing is blurred live.
    /// `blur`: in points. `dark`: darker than that, 0...1 of the way to nine tenths.
    static func glass(
        _ th: Theme, _ size: CGSize, _ finish: Finish, blur: CGFloat, dark: CGFloat, shoot: CGRect? = nil
    ) -> CGImage? {
        let half = glassHalfSize(size)
        let src: CGImage?
        switch th.backdrop {
        case .desktop: src = desk(shoot: shoot, small: Int(max(half.width, half.height)) * 2)
        case .custom(let id): src = CustomWallStore.fullImage(id: id, maxSize: half, scale: 1, cacheAsActive: false)
        case .world(let w): src = photoBackdrop(kind: w.kind, size: half, scale: 1, swatch: true)
        default: src = nil
        }
        guard let src, let c = context(Int(half.width), Int(half.height)) else { return nil }
        let all = CGRect(origin: .zero, size: half)
        let k = max(half.width / CGFloat(src.width), half.height / CGFloat(src.height))
        let place = CGAffineTransform(translationX: all.midX, y: all.midY).scaledBy(x: k, y: k)
            .translatedBy(x: -CGFloat(src.width) / 2, y: -CGFloat(src.height) / 2)
        // clamped before it is scaled: after, its outer pixels are half see-through, a dark edge
        let blurred = CIImage(cgImage: src).clampedToExtent().transformed(by: place, highQualityDownsample: true)
            .applyingGaussianBlur(sigma: blur / 2)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: finish == .clear ? 1.2 : 1.35])
        guard let soft = ci.createCGImage(blurred, from: all) else { return nil }
        c.draw(soft, in: all)
        // Desktop's text is dark or white by its picture
        let th = th.isDesktop ? .desktop(light: CustomWallStore.analyzePolarity(soft).light) : th
        let need = veil(c, th)
        self.dark = need + max(0, 0.9 - need) * dark
        c.setFillColor(gray: th.light ? 1 : 0, alpha: self.dark)
        c.fill(all)
        applyIGNDither(c)
        return c.makeImage()
    }
    /// How much black (light: white) must lie over a picture, 0...1, for Tokens.inkPrimary to be 4.5:1 on all but the worst
    /// hundredth of it, also on the key cap with a window's number, which makes its place lighter.
    static func veil(_ c: CGContext, _ th: Theme) -> CGFloat {
        guard let px = c.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        var seen: [(luma: Int, at: Int)] = []
        for y in stride(from: 0, to: c.height, by: 4) {
            for x in stride(from: 0, to: c.width, by: 4) {
                let i = y * c.bytesPerRow + x * 4
                seen.append((2126 * Int(px[i]) + 7152 * Int(px[i + 1]) + 722 * Int(px[i + 2]), i))
            }
        }
        seen.sort { th.light ? $0.luma < $1.luma : $0.luma > $1.luma }
        let i = seen[seen.count / 100].at
        let worst = NSColor(
            srgbRed: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
        let over = th.light ? NSColor.white : NSColor.black
        return stride(from: 0, to: 1, by: 0.01).first {
            contrast(
                th.ink, Tokens.inkPrimary, on: mix(th.ink, over: mix(over, over: worst, $0), Tokens.keyCapFill)) >= 4.5
        } ?? 1
    }
    /// Desktop: the picture as it is on the screen, not blurred. `shoot`: take it now. `small`: from the kept copy, at
    /// most this many pixels wide.
    static func desk(shoot: CGRect? = nil, small: Int? = nil) -> CGImage? {
        if let r = shoot, let img = shootWall(on: r, until: DispatchTime.now() + 2) { return img }
        guard let src = CGImageSourceCreateWithURL(deskFile as CFURL, nil) else { return nil }
        guard let small else {
            return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return CGImageSourceCreateThumbnailAtIndex(
            src, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: small,
            ] as CFDictionary)
    }
    /// The part of the screen's picture that lies under a window: 0...1 from the bottom left, as a layer counts.
    static func deskPart(_ w: CGRect, screen s: CGRect) -> CGRect {
        guard s.width > 0, s.height > 0, w.width > 0, w.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return CGRect(
            x: (w.minX - s.minX) / s.width, y: (w.minY - s.minY) / s.height, width: w.width / s.width,
            height: w.height / s.height)
    }
    /// A full screen Space has no desktop picture of its own on the screen: it takes the copy it has (nil here), and only
    /// without one a picture of another Space.
    static func shootWall(on r: CGRect, until end: DispatchTime) -> CGImage? {
        guard CGPreflightScreenCaptureAccess() else {  // never asks: a background is no reason for a system dialog
            why = "no permission to record the screen"
            return nil
        }
        // Never fire SCScreenshotManager during display, Space, or swipe transitions where replayd's menu-bar
        // update can collide with WindowServer fence batches.
        let now = CACurrentMediaTime()
        guard DisplayGate.isQuiet(at: now), now - Tile.lastSpaceChangeAt >= 1.0, now - fingersAt >= 2.0 else {
            why = "display or Space transition in progress"
            return nil
        }
        let gotLock = NSLock()
        var got: CGImage?
        let done = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { c, _ in
            let area = { (w: SCWindow) -> CGFloat in
                let i = w.frame.intersection(r)
                return i.isNull ? 0 : i.width * i.height
            }
            let walls = (c?.windows ?? []).filter {
                $0.windowLayer < 0 && $0.title?.hasPrefix("Wallpaper") == true && area($0) > 0
            }
            let shown = walls.filter(\.isOnScreen)
            let kept = shown.isEmpty && FileManager.default.fileExists(atPath: deskFile.path)
            guard !kept, let w = (shown.isEmpty ? walls : shown).max(by: { area($0) < area($1) }), w.frame.width > 0
            else {
                done.signal()
                return
            }
            let cfg = SCStreamConfiguration()
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let wide = (w.frame.width * CGFloat(filter.pointPixelScale)).rounded()
            cfg.width = Int(wide)
            cfg.height = max(8, Int((wide * w.frame.height / w.frame.width).rounded()))
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                gotLock.lock()
                got = img
                gotLock.unlock()
                done.signal()
            }
        }
        let waited = done.wait(timeout: end) == .success
        gotLock.lock()
        let captured = got
        gotLock.unlock()
        guard waited, let captured else {
            why = "no wallpaper window to take a picture of"
            return nil
        }
        shot = true
        try? FileManager.default.createDirectory(
            at: deskFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        queue.async {  // the picture first, its copy after
            try? ci.jpegRepresentation(
                of: CIImage(cgImage: captured), colorSpace: sRGBSpace,
                options: [
                    CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.9
                ]
            )?.write(to: deskFile, options: .atomic)
        }
        return captured
    }

    // MARK: 4K Native-Retina Metal Procedural World Renderer

    struct StratumSpec {
        let depth: CGFloat
        let opacity: Float
        let yMin: CGFloat
        let yMax: CGFloat
        let inverseParallax: Bool
    }

    static func stratumSpecs(for kind: WorldKind, hasPlate: Bool = false) -> [StratumSpec] {
        switch kind {
        case .citadel:
            return [
                StratumSpec(depth: -0.92, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.28, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: 0.38, opacity: 1.0, yMin: 0.0, yMax: 0.48, inverseParallax: false),
            ]
        case .thar, .taj, .borealis, .spiti:
            return [StratumSpec(depth: 0.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false)]
        }
    }

    private struct WorldUniforms {
        var fullSize: SIMD2<Float>
        var lightDir: SIMD2<Float>
        var yRange: SIMD2<Float>
        var plateSize: SIMD2<Float>
        var baseColor: SIMD4<Float>
        var toneColor: SIMD4<Float>
        var accentColor: SIMD4<Float>
        var defaultBase: SIMD4<Float>
        var defaultTone: SIMD4<Float>
        var defaultAccent: SIMD4<Float>
        var toneAlpha: Float
        var accentAlpha: Float
        var variant: UInt32
        var stratum: UInt32
        var isLight: UInt32
        var aaSamples: UInt32
        var seed: UInt32
        var worldIdx: UInt32
    }

    private static func worldIndex(for kind: WorldKind) -> UInt32 {
        UInt32(WorldKind.allCases.firstIndex(of: kind) ?? 0)
    }

    private static func defaultPalette(for kind: WorldKind) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        if let th = Theme.all.first(where: {
            if case .world(let r) = $0.backdrop { return r.kind == kind }
            return false
        }), case .world(let rec) = th.backdrop {
            return (srgbVec(th.base), srgbVec(rec.tone), srgbVec(rec.accent))
        }
        return (SIMD4(0, 0, 0, 1), SIMD4(0, 0, 0, 1), SIMD4(1, 1, 1, 1))
    }

    private static func srgbVec(_ c: NSColor) -> SIMD4<Float> {
        let s = c.usingColorSpace(.sRGB) ?? c
        return SIMD4<Float>(Float(s.redComponent), Float(s.greenComponent), Float(s.blueComponent), 1.0)
    }

    private static func renderWorldPlanes(
        base: NSColor, light: Bool, recipe: WorldRecipe, variant: Int, width w: Int, height h: Int,
        swatch: Bool = false
    ) -> [ParallaxPlane] {
        let rad = Double(recipe.lightAngle) * .pi / 180.0
        let lv = SIMD2<Float>(Float(sin(rad)), Float(cos(rad)))
        let specs = stratumSpecs(for: recipe.kind)
        let seedSalt = UInt32(truncatingIfNeeded: (variant + 1) * 0x45D9_F3B)

        if let gpu = MetalWorldRenderer.shared {
            let rendered = gpu.render(
                kind: recipe.kind,
                specs: specs,
                width: w,
                height: h,
                lightDir: lv,
                baseColor: srgbVec(base),
                toneColor: srgbVec(recipe.tone),
                accentColor: srgbVec(recipe.accent),
                toneAlpha: Float(recipe.toneAlpha),
                accentAlpha: Float(recipe.accentAlpha),
                variant: UInt32(variant),
                isLight: light,
                aaSamples: swatch ? 1 : 4,
                seed: seedSalt,
                swatch: swatch)
            if !rendered.isEmpty { return rendered }
        }

        // Software fallback only when Metal is unavailable (e.g., headless CI VM without GPU).
        return renderWorldPlanesCPUFallback(
            base: base, light: light, recipe: recipe, specs: specs, width: w, height: h, lightDir: lv)
    }

    private static func renderWorldPlanesCPUFallback(
        base: NSColor, light: Bool, recipe: WorldRecipe, specs: [StratumSpec], width w: Int, height h: Int,
        lightDir lv: SIMD2<Float>
    ) -> [ParallaxPlane] {
        let b = srgbVec(base)
        let t = srgbVec(recipe.tone)
        let a = srgbVec(recipe.accent)
        return specs.enumerated().compactMap { idx, sp in
            let sh = max(8, Int((CGFloat(h) * (sp.yMax - sp.yMin)).rounded()))
            guard let c = context(w, sh), let ptr = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let rowBytes = c.bytesPerRow
            DispatchQueue.concurrentPerform(iterations: sh) { y in
                let row = ptr + y * rowBytes
                let v = Float(sp.yMax) - (Float(y) + 0.5) / Float(sh) * Float(sp.yMax - sp.yMin)
                for x in 0..<w {
                    let u = (Float(x) + 0.5) / Float(w)
                    let q = row + x * 4
                    if idx == 0 {
                        let g = max(0, min(1, 1.0 - hypot(u - (0.5 + 0.3 * lv.x), v - (0.5 + 0.3 * lv.y))))
                        let k = g * Float(recipe.toneAlpha)
                        let r = b.x + (t.x - b.x) * k + a.x * Float(recipe.accentAlpha) * g * g
                        let gr = b.y + (t.y - b.y) * k + a.y * Float(recipe.accentAlpha) * g * g
                        let bl = b.z + (t.z - b.z) * k + a.z * Float(recipe.accentAlpha) * g * g
                        q[0] = UInt8(min(max(r, 0), 1) * 255)
                        q[1] = UInt8(min(max(gr, 0), 1) * 255)
                        q[2] = UInt8(min(max(bl, 0), 1) * 255)
                        q[3] = 255
                    } else {
                        let alpha = max(0, min(0.35, (0.45 - v) * 0.9))
                        q[0] = UInt8(min(max(a.x * alpha, 0), 1) * 255)
                        q[1] = UInt8(min(max(a.y * alpha, 0), 1) * 255)
                        q[2] = UInt8(min(max(a.z * alpha, 0), 1) * 255)
                        q[3] = UInt8(min(max(alpha, 0), 1) * 255)
                    }
                }
            }
            guard let img = c.makeImage() else { return nil }
            return ParallaxPlane(
                image: img, depth: sp.depth, opacity: sp.opacity,
                unitRect: CGRect(x: 0, y: sp.yMin, width: 1, height: sp.yMax - sp.yMin),
                inverseParallax: sp.inverseParallax)
        }
    }

    // MARK: Lazy Singleton Metal Compute Pipeline

    private final class MetalWorldRenderer {
        static let shared: MetalWorldRenderer? = {
            guard let device = MTLCreateSystemDefaultDevice(),
                let queue = device.makeCommandQueue()
            else { return nil }
            return MetalWorldRenderer(device: device, queue: queue)
        }()

        private let device: MTLDevice
        private let queue: MTLCommandQueue
        private let lock = NSLock()
        private var library: MTLLibrary?
        private var pipelines: [String: MTLComputePipelineState] = [:]
        private var failed = false

        private init(device: MTLDevice, queue: MTLCommandQueue) {
            self.device = device
            self.queue = queue
        }

        static var settingsOpen: Bool {
            get { settingsLock.withLock { settingsOpenFlag } }
            set { settingsLock.withLock { settingsOpenFlag = newValue } }
        }
        private static let settingsLock = NSLock()
        private static var settingsOpenFlag = false

        static func clearActivePlate() { shared?.clearActivePlate() }

        func clearActivePlate() {}

        func markActivePlateVolatile() {}

        /// One-shot perceptual Apple MetalFX Spatial Scaler for photographic plates smaller than display pixels.
        /// Immediately purges both input and output GPU textures via `.empty` so zero VRAM persists at rest.
        func upscalePlateOnce(_ cg: CGImage, outW: Int, outH: Int, label: String) -> CGImage? {
            let srcW = cg.width
            let srcH = cg.height
            guard srcW > 0, srcH > 0, outW >= srcW, outH >= srcH, outW > srcW || outH > srcH,
                MTLFXSpatialScalerDescriptor.supportsDevice(device)
            else { return nil }
            return autoreleasepool {
                guard let inCtx = context(srcW, srcH), let inPtr = inCtx.data else { return nil }
                inCtx.draw(cg, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
                let inDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm, width: srcW, height: srcH, mipmapped: false)
                inDesc.usage = [.shaderRead]
                inDesc.storageMode = .shared
                guard let inTex = device.makeTexture(descriptor: inDesc) else { return nil }
                defer { _ = inTex.setPurgeableState(.empty) }
                inTex.replace(
                    region: MTLRegionMake2D(0, 0, srcW, srcH), mipmapLevel: 0,
                    withBytes: inPtr, bytesPerRow: inCtx.bytesPerRow)

                let fxDesc = MTLFXSpatialScalerDescriptor()
                fxDesc.inputWidth = srcW
                fxDesc.inputHeight = srcH
                fxDesc.outputWidth = outW
                fxDesc.outputHeight = outH
                fxDesc.colorTextureFormat = .rgba8Unorm
                fxDesc.outputTextureFormat = .rgba8Unorm
                fxDesc.colorProcessingMode = .perceptual
                guard let scaler = fxDesc.makeSpatialScaler(device: device) else { return nil }

                let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm, width: outW, height: outH, mipmapped: false)
                outDesc.usage = [.shaderRead, .renderTarget, scaler.outputTextureUsage]
                outDesc.storageMode = .private
                let stageDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm, width: outW, height: outH, mipmapped: false)
                stageDesc.usage = [.shaderRead]
                stageDesc.storageMode = .shared
                guard let outTex = device.makeTexture(descriptor: outDesc),
                    let stageTex = device.makeTexture(descriptor: stageDesc),
                    let cb = queue.makeCommandBuffer()
                else { return nil }
                defer {
                    _ = outTex.setPurgeableState(.empty)
                    _ = stageTex.setPurgeableState(.empty)
                }

                scaler.colorTexture = inTex
                scaler.outputTexture = outTex
                scaler.inputContentWidth = srcW
                scaler.inputContentHeight = srcH
                scaler.encode(commandBuffer: cb)
                guard let blit = cb.makeBlitCommandEncoder() else { return nil }
                blit.copy(
                    from: outTex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                    sourceSize: MTLSize(width: outW, height: outH, depth: 1),
                    to: stageTex, destinationSlice: 0, destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                blit.endEncoding()
                cb.commit()
                cb.waitUntilCompleted()
                guard cb.status == .completed else {
                    log(
                        "worlds: MetalFX upscale failed for \(label): \(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)")"
                    )
                    return nil
                }
                guard let outCtx = context(outW, outH), let outPtr = outCtx.data else { return nil }
                stageTex.getBytes(
                    outPtr, bytesPerRow: outCtx.bytesPerRow, from: MTLRegionMake2D(0, 0, outW, outH), mipmapLevel: 0)
                log("worlds: MetalFX upscaled \(label) \(srcW)x\(srcH) -> \(outW)x\(outH)")
                return outCtx.makeImage()
            }
        }

        private func pipeline(named name: String) -> MTLComputePipelineState? {
            lock.lock()
            defer { lock.unlock() }
            if failed { return nil }
            if let cached = pipelines[name] { return cached }
            if library == nil {
                do {
                    let t0 = CACurrentMediaTime()
                    let opts = MTLCompileOptions()
                    if #available(macOS 15.0, *) {
                        opts.mathMode = .fast
                    } else {
                        opts.fastMathEnabled = true
                    }
                    library = try device.makeLibrary(source: worldShaderSource, options: opts)
                    log(
                        "worlds: compiled Citadel 3D shader library in \(Int((CACurrentMediaTime() - t0) * 1000)) ms"
                    )
                } catch {
                    log("worlds: Metal compile failed: \(error.localizedDescription)")
                    failed = true
                    return nil
                }
            }
            guard let fn = library?.makeFunction(name: name) else { return nil }
            guard let pso = try? device.makeComputePipelineState(function: fn) else { return nil }
            pipelines[name] = pso
            return pso
        }

        func render(
            kind: WorldKind,
            specs: [StratumSpec],
            width: Int,
            height: Int,
            lightDir: SIMD2<Float>,
            baseColor: SIMD4<Float>,
            toneColor: SIMD4<Float>,
            accentColor: SIMD4<Float>,
            toneAlpha: Float,
            accentAlpha: Float,
            variant: UInt32,
            isLight: Bool,
            aaSamples: UInt32,
            seed: UInt32,
            swatch explicitSwatch: Bool = false
        ) -> [ParallaxPlane] {
            guard kind == .citadel else { return [] }
            let swatch = explicitSwatch || Backgrounds.isSwatchSize(width, height)
            guard let pso = pipeline(named: "world_citadel") else { return [] }
            let (defBase, defTone, defAccent) = Backgrounds.defaultPalette(for: kind)
            let pSize = SIMD2<Float>(1, 1)
            let wIdx = Backgrounds.worldIndex(for: kind)
            var out: [ParallaxPlane] = []
            out.reserveCapacity(specs.count)

            for (idx, sp) in specs.enumerated() {
                // Keep strata 0 & 1 at 1:1 native physical Retina resolution; render soft foreground haze (stratum 2)
                // at 0.5x when full-screen (> 1200 px) to keep Citadel comfortably under the 96 MB cache budget.
                let halfOverlay = !swatch && width > 1200 && idx == 2
                let sw = halfOverlay ? max(16, (width + 1) / 2) : width
                let fullSH = max(8, Int((CGFloat(height) * (sp.yMax - sp.yMin)).rounded()))
                let sh = halfOverlay ? max(8, (fullSH + 1) / 2) : fullSH
                guard
                    let img: CGImage = autoreleasepool(invoking: {
                        let desc = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .rgba8Unorm, width: sw, height: sh, mipmapped: false)
                        desc.usage = [.shaderWrite]
                        desc.storageMode = .shared
                        guard let tex = device.makeTexture(descriptor: desc),
                            let cb = queue.makeCommandBuffer(),
                            let enc = cb.makeComputeCommandEncoder()
                        else { return nil }

                        var u = WorldUniforms(
                            fullSize: SIMD2<Float>(Float(width), Float(height)),
                            lightDir: lightDir,
                            yRange: SIMD2<Float>(Float(sp.yMin), Float(sp.yMax)),
                            plateSize: pSize,
                            baseColor: baseColor,
                            toneColor: toneColor,
                            accentColor: accentColor,
                            defaultBase: defBase,
                            defaultTone: defTone,
                            defaultAccent: defAccent,
                            toneAlpha: toneAlpha,
                            accentAlpha: accentAlpha,
                            variant: variant,
                            stratum: UInt32(idx),
                            isLight: isLight ? 1 : 0,
                            aaSamples: aaSamples,
                            seed: seed,
                            worldIdx: wIdx)

                        enc.setComputePipelineState(pso)
                        enc.setTexture(tex, index: 0)
                        enc.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 0)
                        let tgW = min(16, pso.threadExecutionWidth)
                        let tgH = max(1, min(16, pso.maxTotalThreadsPerThreadgroup / tgW))
                        enc.dispatchThreads(
                            MTLSize(width: sw, height: sh, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1))
                        enc.endEncoding()
                        cb.commit()
                        cb.waitUntilCompleted()

                        guard cb.status == .completed else {
                            log(
                                "worlds: Metal compute failed for \(kind.assetID) stratum \(idx): \(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)")"
                            )
                            _ = tex.setPurgeableState(.empty)
                            return nil
                        }
                        guard let ctx = context(sw, sh), let dst = ctx.data else {
                            _ = tex.setPurgeableState(.empty)
                            return nil
                        }
                        // Use ctx.bytesPerRow (64-byte aligned by CoreGraphics), not sw * 4, so unaligned Retina
                        // widths like 3748 px never shear diagonally across rows.
                        tex.getBytes(
                            dst, bytesPerRow: ctx.bytesPerRow,
                            from: MTLRegionMake2D(0, 0, sw, sh), mipmapLevel: 0)
                        _ = tex.setPurgeableState(.empty)
                        return ctx.makeImage()
                    })
                else { return [] }

                out.append(
                    ParallaxPlane(
                        image: img,
                        depth: sp.depth,
                        opacity: sp.opacity,
                        unitRect: CGRect(x: 0, y: sp.yMin, width: 1, height: sp.yMax - sp.yMin),
                        inverseParallax: sp.inverseParallax))
            }
            return out
        }
    }
}

// MARK: - Custom User Wallpapers Store (Up to 50 Native-Sharpness Images)

enum CustomWallStore {
    static let maxCount = 50
    static let changed = Notification.Name("ChukkiCustomWallsChanged")
    /// Overridable storage folder for deterministic headless tests; defaults to Application Support/Chukki/custom-worlds.
    static var storageDirectory: URL?

    private static let lock = NSLock()
    private static let importQueue = DispatchQueue(label: "chukki.customwalls.import", qos: .utility)
    private static let maxInputFileBytes = 64 * 1024 * 1024
    private static let maxInputDimension = 20_000
    private static var cachedDir: URL?
    private static var cachedEntries: [CustomWallEntry]?

    private static func directoryURL() -> URL {
        if let custom = storageDirectory { return custom }
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Chukki/custom-worlds", isDirectory: true)
    }

    private static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90)
                || ($0.value >= 97 && $0.value <= 122) || $0 == "-" || $0 == "_"
        }
    }

    private static func plateURL(in dir: URL, id: String) -> URL { dir.appendingPathComponent("\(id).heic") }
    private static func thumbURL(in dir: URL, id: String) -> URL { dir.appendingPathComponent("\(id)-thumb.heic") }
    private static func indexURL(in dir: URL) -> URL { dir.appendingPathComponent("index.json") }
    private static func backupURL(in dir: URL) -> URL { dir.appendingPathComponent("index.json.bak") }

    private static func loadUnlocked(from dir: URL) -> [CustomWallEntry] {
        if cachedDir == dir, let entries = cachedEntries { return entries }
        let idx = indexURL(in: dir)
        let bak = backupURL(in: dir)
        let decoder = JSONDecoder()
        var loaded: [CustomWallEntry] = []
        if let data = try? Data(contentsOf: idx), let decoded = try? decoder.decode([CustomWallEntry].self, from: data)
        {
            loaded = decoded.filter { isValidID($0.id) }
        } else if let data = try? Data(contentsOf: bak),
            let decoded = try? decoder.decode([CustomWallEntry].self, from: data)
        {
            loaded = decoded.filter { isValidID($0.id) }
            try? data.write(to: idx, options: .atomic)
        }
        cachedDir = dir
        cachedEntries = loaded
        return loaded
    }

    private static func saveUnlocked(_ entries: [CustomWallEntry], to dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let idx = indexURL(in: dir)
        let bak = backupURL(in: dir)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(entries) {
            if fm.fileExists(atPath: idx.path),
                let prev = try? Data(contentsOf: idx),
                (try? JSONDecoder().decode([CustomWallEntry].self, from: prev)) != nil
            {
                try? prev.write(to: bak, options: .atomic)
            } else {
                try? data.write(to: bak, options: .atomic)
            }
            do {
                try data.write(to: idx, options: .atomic)
                cachedDir = dir
                cachedEntries = entries
            } catch {
                log("custom-walls: failed to write index: \(error.localizedDescription)")
            }
        }
    }

    static func invalidateCache() {
        lock.lock()
        cachedDir = nil
        cachedEntries = nil
        lock.unlock()
    }

    static func list() -> [CustomWallEntry] {
        let dir = directoryURL()
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked(from: dir)
    }

    static func entry(id: String) -> CustomWallEntry? {
        guard isValidID(id) else { return nil }
        return list().first { $0.id == id }
    }

    static func remainingSlots() -> Int {
        max(0, maxCount - list().count)
    }

    static func canAddMore() -> Bool {
        remainingSlots() > 0
    }

    private static func writeImage(_ img: CGImage, to url: URL, quality: CGFloat) -> Bool {
        let types: [CFString] = [UTType.heic.identifier as CFString, UTType.png.identifier as CFString]
        for uti in types {
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else { continue }
            let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(dest, img, opts as CFDictionary)
            if CGImageDestinationFinalize(dest) { return true }
        }
        return false
    }

    /// Computes Rec.709 average luminance and a WCAG >= 4.5:1 base hex color from a small thumbnail.
    static func analyzePolarity(_ thumb: CGImage) -> (light: Bool, baseHex: String) {
        let w = min(thumb.width, 160)
        let h = min(thumb.height, 108)
        guard w > 0, h > 0, let ctx = Backgrounds.context(w, h), let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else {
            return (false, "#0D0E10")
        }
        ctx.interpolationQuality = .medium
        ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rSum = 0.0
        var gSum = 0.0
        var bSum = 0.0
        var lumSum = 0.0
        let count = Double(w * h)
        for y in 0..<h {
            let row = ptr + y * ctx.bytesPerRow
            for x in 0..<w {
                let q = row + x * 4
                let r = Double(q[0]) / 255.0
                let g = Double(q[1]) / 255.0
                let b = Double(q[2]) / 255.0
                rSum += r
                gSum += g
                bSum += b
                lumSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
        }
        let avgLum = lumSum / max(count, 1)
        let light = avgLum >= 0.50
        let rawBase = NSColor(
            srgbRed: CGFloat(rSum / max(count, 1)),
            green: CGFloat(gSum / max(count, 1)),
            blue: CGFloat(bSum / max(count, 1)),
            alpha: 1)
        let ink = light ? hex(0x1D1D1F) : NSColor.white
        let target = light ? NSColor.white : NSColor.black
        let tertiary = Tokens.inks(light: light).tertiary
        var safeBase = light ? hex(0xF2F1ED) : hex(0x0D0E10)
        for k in 0...10 {
            let candidate = mix(target, over: rawBase, CGFloat(k) / 10)
            if contrast(ink, tertiary, on: candidate) >= 4.5 {
                safeBase = candidate
                break
            }
        }
        return (light, hexText(safeBase))
    }

    private static func sanitizedName(from url: URL) -> String {
        let raw = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        guard !raw.isEmpty else { return "Custom Image" }
        return String(raw.prefix(40))
    }

    /// Validates, normalizes (respecting EXIF orientation, <= 3840x2160 without upscaling), encodes HEIC + 304x202
    /// thumbnail, computes Rec.709 polarity, and appends to `index.json` atomically off the main thread.
    static func add(
        urls: [URL],
        completion: @escaping (_ added: [CustomWallEntry], _ skippedLimit: Int, _ failed: Int) -> Void
    ) {
        let dir = directoryURL()
        importQueue.async {
            var added: [CustomWallEntry] = []
            var skippedLimit = 0
            var failed = 0
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            for url in urls {
                let currentCount: Int = lock.withLock { loadUnlocked(from: dir).count }
                if currentCount >= maxCount {
                    skippedLimit += 1
                    continue
                }
                let imported: CustomWallEntry? = autoreleasepool {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let fileSize = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
                        fileSize.int64Value <= 0 || fileSize.int64Value > Int64(maxInputFileBytes)
                    {
                        return nil
                    }
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                        CGImageSourceGetCount(src) > 0,
                        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                        let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                        let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                        rawW > 0, rawH > 0, rawW <= maxInputDimension, rawH <= maxInputDimension
                    else { return nil }
                    let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                    let swapped = orientation >= 5 && orientation <= 8
                    let natW = swapped ? rawH : rawW
                    let natH = swapped ? rawW : rawH
                    let scaleDown = min(1.0, min(3840.0 / Double(natW), 2160.0 / Double(natH)))
                    let maxPx = max(1, Int((Double(max(natW, natH)) * scaleDown).rounded()))
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxPx,
                    ]
                    guard let oriented = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                        return nil
                    }
                    guard let thumb = Backgrounds.aspectFillCrop(oriented, width: 304, height: 202) else { return nil }
                    let id = UUID().uuidString.lowercased()
                    let pURL = plateURL(in: dir, id: id)
                    let tURL = thumbURL(in: dir, id: id)
                    guard writeImage(oriented, to: pURL, quality: 0.90),
                        writeImage(thumb, to: tURL, quality: 0.85)
                    else {
                        try? fm.removeItem(at: pURL)
                        try? fm.removeItem(at: tURL)
                        return nil
                    }
                    let (light, baseHex) = analyzePolarity(thumb)
                    return CustomWallEntry(
                        id: id,
                        name: sanitizedName(from: url),
                        light: light,
                        baseHex: baseHex,
                        createdAt: Date().timeIntervalSince1970,
                        pixelWidth: oriented.width,
                        pixelHeight: oriented.height)
                }
                if let entry = imported {
                    var kept = false
                    lock.withLock {
                        var entries = loadUnlocked(from: dir)
                        if entries.count < maxCount {
                            entries.append(entry)
                            saveUnlocked(entries, to: dir)
                            kept = true
                        }
                    }
                    if kept {
                        added.append(entry)
                    } else {
                        try? fm.removeItem(at: plateURL(in: dir, id: entry.id))
                        try? fm.removeItem(at: thumbURL(in: dir, id: entry.id))
                        skippedLimit += 1
                    }
                } else {
                    failed += 1
                }
            }

            if !added.isEmpty { malloc_zone_pressure_relief(nil, 0) }
            DispatchQueue.main.async {
                if !added.isEmpty {
                    NotificationCenter.default.post(name: changed, object: nil)
                }
                completion(added, skippedLimit, failed)
            }
        }
    }

    @discardableResult
    static func remove(id: String) -> Bool {
        guard isValidID(id) else { return false }
        let dir = directoryURL()
        var removed = false
        lock.withLock {
            var entries = loadUnlocked(from: dir)
            let before = entries.count
            entries.removeAll { $0.id == id }
            if entries.count != before {
                saveUnlocked(entries, to: dir)
                removed = true
            }
        }
        guard removed else { return false }
        let fm = FileManager.default
        try? fm.removeItem(at: plateURL(in: dir, id: id))
        try? fm.removeItem(at: thumbURL(in: dir, id: id))
        Backgrounds.clearActiveWorld()
        Backgrounds.clearSwatchCache()
        if Thread.isMainThread {
            NotificationCenter.default.post(name: changed, object: nil)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
        }
        return true
    }

    static func thumbnailImage(id: String) -> CGImage? {
        guard isValidID(id) else { return nil }
        let dir = directoryURL()
        let tURL = thumbURL(in: dir, id: id)
        if let src = CGImageSourceCreateWithURL(tURL as CFURL, nil),
            let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        {
            return img
        }
        let pURL = plateURL(in: dir, id: id)
        guard let src = CGImageSourceCreateWithURL(pURL as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 608,
        ]
        guard let raw = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return Backgrounds.aspectFillCrop(raw, width: 304, height: 202)
    }

    /// Loads a custom wallpaper aspect-fill center-cropped at native display pixels (never upscaling past the source
    /// image's own cropped sharpness). When `cacheAsActive` is true, caches in `Backgrounds`'s single-world slot.
    static func fullImage(id: String, maxSize: CGSize, scale: CGFloat, cacheAsActive: Bool = true) -> CGImage? {
        guard isValidID(id), maxSize.width > 0, maxSize.height > 0 else { return nil }
        let reqW = max(24, Int((maxSize.width * max(scale, 1)).rounded()))
        let reqH = max(16, Int((maxSize.height * max(scale, 1)).rounded()))
        let key = "custom|\(id)|\(reqW)x\(reqH)"
        if cacheAsActive, let hit = Backgrounds.cachedCustomImage(for: key) { return hit }

        let dir = directoryURL()
        let pURL = plateURL(in: dir, id: id)
        if cacheAsActive { Backgrounds.evictActiveWorldForBake() }
        let img: CGImage? = autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(pURL as CFURL, nil),
                let raw = CGImageSourceCreateImageAtIndex(src, 0, nil),
                raw.width > 0, raw.height > 0
            else { return nil }
            let dstAspect = CGFloat(reqW) / CGFloat(reqH)
            let srcAspect = CGFloat(raw.width) / CGFloat(raw.height)
            let cropW = srcAspect > dstAspect ? Int((CGFloat(raw.height) * dstAspect).rounded()) : raw.width
            let cropH = srcAspect > dstAspect ? raw.height : Int((CGFloat(raw.width) / dstAspect).rounded())
            let outW = max(24, min(reqW, cropW))
            let outH = max(16, min(reqH, cropH))
            return Backgrounds.aspectFillCrop(raw, width: outW, height: outH)
        }
        if cacheAsActive, let img { Backgrounds.storeCustomImage(img, for: key) }
        return img
    }
}

// MARK: - Metal Shading Language Library (Citadel 3D Procedural World)

private let worldShaderSource = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct WorldUniforms {
        float2 fullSize;
        float2 lightDir;
        float2 yRange;
        float2 plateSize;
        float4 baseColor;
        float4 toneColor;
        float4 accentColor;
        float4 defaultBase;
        float4 defaultTone;
        float4 defaultAccent;
        float toneAlpha;
        float accentAlpha;
        uint variant;
        uint stratum;
        uint isLight;
        uint aaSamples;
        uint seed;
        uint worldIdx;
    };

    inline float sat(float x) { return clamp(x, 0.0f, 1.0f); }
    inline float3 sat3(float3 x) { return clamp(x, 0.0f, 1.0f); }

    inline float hash21(float2 p) {
        p = fract(p * float2(123.34f, 456.21f));
        p += dot(p, p + 45.32f);
        return fract(p.x * p.y);
    }

    inline float ign(float2 px, uint seed) {
        float s = float(seed & 255u) * 0.137f;
        return fract(52.9829189f * fract(dot(px + s, float2(0.06711056f, 0.00583715f))));
    }

    inline float3 applyDither(float3 rgb, float2 px, uint seed, float amp) {
        float n1 = ign(px, seed);
        float n2 = ign(px + float2(17.0f, 31.0f), seed ^ 97u);
        float tri = (n1 + n2 - 1.0f) * amp;
        return sat3(rgb + tri);
    }

    inline float3 noised(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
        float2 du = 30.0f * f * f * (f * (f - 2.0f) + 1.0f);

        float a = hash21(i + float2(0.0f, 0.0f));
        float b = hash21(i + float2(1.0f, 0.0f));
        float c = hash21(i + float2(0.0f, 1.0f));
        float d = hash21(i + float2(1.0f, 1.0f));

        float k0 = a;
        float k1 = b - a;
        float k2 = c - a;
        float k3 = a - b - c + d;

        float val = k0 + k1 * u.x + k2 * u.y + k3 * u.x * u.y;
        float2 grad = du * float2(k1 + k3 * u.y, k2 + k3 * u.x);
        return float3(val, grad.x, grad.y);
    }

    inline float vnoise(float2 p) { return noised(p).x; }

    inline float fbm(float2 p, int octaves) {
        float sum = 0.0f, amp = 0.5f, norm = 0.0f;
        float2x2 m = float2x2(0.8f, -0.6f, 0.6f, 0.8f);
        for (int i = 0; i < octaves; ++i) {
            sum += amp * vnoise(p);
            norm += amp;
            p = m * p * 2.03f + float2(13.7f, 7.3f);
            amp *= 0.5f;
        }
        return sum / max(norm, 1e-4f);
    }

    inline float sdBox3(float3 p, float3 b) {
        float3 q = abs(p) - b;
        return length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f);
    }

    inline float3 acesFilm(float3 x) {
        const float a = 2.51f, b = 0.03f, c = 2.43f, d = 0.59f, e = 0.14f;
        return sat3((x * (a * x + b)) / (x * (c * x + d) + e));
    }

    inline float3 guardLuminance(float3 rgb, bool isLight) {
        if (isLight) {
            float lum = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
            if (lum < 0.76f) {
                float k = sat((0.76f - lum) / max(1.0f - lum, 1e-3f));
                rgb = mix(rgb, float3(0.95f, 0.95f, 0.93f), k * 0.85f);
            }
            return sat3(rgb);
        }
        float3 graded = max(rgb, float3(0.0f));
        float lum = dot(graded, float3(0.2126f, 0.7152f, 0.0722f));
        float shadowMask = exp(-lum * 6.5f);
        graded += float3(0.004f, 0.006f, 0.014f) * shadowMask;
        return sat3(acesFilm(graded * 1.18f));
    }

    inline float2 rgssOffset(uint sampleIdx, uint totalSamples) {
        if (totalSamples < 4u) return float2(0.0f);
        const float2 offsets[4] = {
            float2(-0.375f, -0.125f),
            float2(0.125f, -0.375f),
            float2(0.375f, 0.125f),
            float2(-0.125f, 0.375f),
        };
        return offsets[sampleIdx & 3u];
    }

    inline float2 getUV(uint2 gid, uint2 outSize, float2 fullSize, float2 yRange, float2 sub) {
        float x = (float(gid.x) + 0.5f + sub.x) / float(outSize.x);
        float ty = (float(gid.y) + 0.5f + sub.y) / float(outSize.y);
        float y = mix(yRange.y, yRange.x, ty);
        return float2(x, y);
    }

    inline void writePixel(texture2d<float, access::write> out, uint2 gid, float3 rgb, float a, uint seed, float ditherAmp) {
        float ca = sat(a);
        float3 cr = applyDither(rgb, float2(gid), seed, ditherAmp);
        out.write(float4(cr * ca, ca), gid);
    }

    // CITADEL — Monument Valley / Tadao Ando raymarched concrete sanctuary
    inline float citadelMap(float3 p, float vf) {
        float s = p.y + 1.0f;
        float seedShift = fmod(vf, 8.0f) * 0.30f;
        s = min(s, sdBox3(p - float3(0.0f, -0.60f, 0.0f), float3(3.8f, 0.40f, 3.0f)));
        float poolCut = sdBox3(p - float3(0.35f, -0.22f, 1.35f), float3(1.55f, 0.25f, 0.85f));
        s = max(s, -poolCut);

        float3 tc = float3(-0.65f + seedShift * 0.18f, 0.95f, -0.45f);
        float main = sdBox3(p - tc, float3(1.18f, 1.95f, 1.18f));
        float archBox = sdBox3(p - (tc + float3(0.0f, -0.95f, 0.95f)), float3(0.46f, 0.65f, 0.55f));
        float archTop = length(float2(p.x - tc.x, p.y - (tc.y - 0.30f))) - 0.46f;
        archTop = max(archTop, abs(p.z - (tc.z + 0.95f)) - 0.55f);
        main = max(main, -min(archBox, archTop));
        s = min(s, main);

        for (int st = 0; st < 5; ++st) {
            float fs = float(st);
            float stepY = -0.18f + fs * 0.09f;
            float stepZ = 0.82f - fs * 0.12f;
            s = min(s, sdBox3(p - float3(tc.x, stepY, stepZ), float3(0.55f, 0.06f, 0.14f)));
        }

        float3 wc = float3(1.75f, 0.48f, -0.75f + seedShift * 0.20f);
        float wing = sdBox3(p - wc, float3(0.95f, 1.48f, 1.05f));
        for (int a = -1; a <= 1; ++a) {
            float ax = wc.x + float(a) * 0.52f;
            float colHole = sdBox3(p - float3(ax, wc.y - 0.55f, wc.z + 0.90f), float3(0.16f, 0.48f, 0.45f));
            float colArc = max(length(float2(p.x - ax, p.y - (wc.y - 0.08f))) - 0.16f, abs(p.z - (wc.z + 0.90f)) - 0.45f);
            wing = max(wing, -min(colHole, colArc));
        }
        s = min(s, wing);

        s = min(s, sdBox3(p - float3(0.55f, 0.72f, -0.60f), float3(1.22f, 0.20f, 0.46f)));
        s = min(s, sdBox3(p - float3(-2.40f, 0.12f, 0.65f), float3(0.68f, 1.12f, 1.40f)));
        s = min(s, sdBox3(p - float3(2.35f, -0.05f, 1.05f), float3(0.52f, 0.55f, 0.95f)));
        return s;
    }

    inline float3 citadelNormal(float3 p, float vf) {
        float2 e = float2(0.004f, -0.004f);
        return normalize(
            e.xyy * citadelMap(p + e.xyy, vf) +
            e.yyx * citadelMap(p + e.yyx, vf) +
            e.yxy * citadelMap(p + e.yxy, vf) +
            e.xxx * citadelMap(p + e.xxx, vf));
    }

    inline float citadelShadow(float3 ro, float3 rd, float vf) {
        float res = 1.0f;
        float t = 0.06f;
        for (int i = 0; i < 22; ++i) {
            float h = citadelMap(ro + rd * t, vf);
            res = min(res, 8.0f * h / t);
            t += clamp(h, 0.07f, 0.42f);
            if (res < 0.02f || t > 7.5f) break;
        }
        return sat(res);
    }

    inline float citadelAO(float3 pos, float3 nor, float vf) {
        float occ = 0.0f, sca = 1.0f;
        for (int i = 0; i < 5; ++i) {
            float h = 0.08f + 0.16f * float(i);
            float d = citadelMap(pos + h * nor, vf);
            occ += (h - d) * sca;
            sca *= 0.72f;
        }
        return sat(1.0f - 1.45f * occ);
    }

    inline float4 evalCitadelStratum1(float2 uv, float aspect, float vf, float3 base, float3 concreteMid, float3 concreteLit, float3 L) {
        float2 p = float2((uv.x - 0.5f) * aspect, uv.y - 0.44f) * 6.9f;
        float3 fwd = normalize(float3(-0.78f, -0.52f, -0.82f));
        float3 right = normalize(cross(fwd, float3(0.0f, 1.0f, 0.0f)));
        float3 up = cross(right, fwd);
        float3 ro = float3(6.2f, 4.6f, 6.2f) + right * p.x + up * p.y;
        float3 rd = fwd;

        float t = 0.0f;
        bool hit = false;
        for (int i = 0; i < 68; ++i) {
            float d = citadelMap(ro + rd * t, vf);
            if (d < 0.007f) { hit = true; break; }
            t += d;
            if (t > 24.0f) break;
        }
        if (!hit) return float4(0.0f);
        float3 pos = ro + rd * t;
        float3 N = citadelNormal(pos, vf);
        float sh = citadelShadow(pos + N * 0.02f, L, vf);
        float ao = citadelAO(pos, N, vf);
        float ndl = sat(dot(N, L));

        float seedShift = fmod(vf, 8.0f) * 0.30f;
        float3 portalPos = float3(-0.65f + seedShift * 0.18f, 0.05f, 0.45f);
        float pDist = length(pos - portalPos);
        float warmLantern = exp(-pDist * pDist * 0.95f) * 0.92f;
        float3 lanternCol = float3(0.96f, 0.62f, 0.28f);

        float formJoint = smoothstep(0.036f, 0.0f, abs(fract(pos.y * 2.2f) - 0.5f)) * 0.09f;
        float grainTex = (fbm(pos.xz * 7.0f + pos.y * 4.5f, 3) - 0.5f) * 0.065f;
        float3 coolShadow = mix(base * 0.62f, float3(0.06f, 0.08f, 0.14f), 0.55f);
        float3 mat = mix(coolShadow, concreteLit * 1.15f, (ndl * sh * 0.78f + 0.12f) * ao + grainTex);
        mat += lanternCol * warmLantern * (0.45f + 0.55f * ao);

        bool inPool = pos.y < -0.44f && abs(pos.x - 0.35f) < 1.52f && abs(pos.z - 1.35f) < 0.82f;
        if (inPool) {
            float rip = sin(pos.x * 16.0f + pos.z * 12.0f + vf) * 0.5f + 0.5f;
            mat = mix(mat, mix(float3(0.08f, 0.12f, 0.18f), lanternCol * 0.65f, warmLantern * 0.8f), 0.65f);
            mat += lanternCol * pow(rip, 6.0f) * warmLantern * 0.22f;
        }

        mat *= (1.0f - formJoint);
        float distFade = exp(-max(0.0f, t - 6.0f) * 0.13f);
        return float4(mat, sat(0.90f * distFade + 0.10f));
    }

    kernel void world_citadel(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float3 base = u.baseColor.rgb;
        float3 concreteMid = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 concreteLit = mix(concreteMid, u.accentColor.rgb, u.accentAlpha * 2.4f);
        float3 L = normalize(float3(u.lightDir.x * 1.4f, 0.85f, u.lightDir.y * 1.1f + 0.35f));

        if (u.stratum == 0u) {
            float2 lPos = float2(0.5f + 0.34f * u.lightDir.x, 0.66f + 0.2f * u.lightDir.y);
            float glow = exp(-dot((uv - lPos) * float2(1.0f, 1.3f), (uv - lPos) * float2(1.0f, 1.3f)) * 1.5f);
            float3 col = mix(base, concreteMid * 1.15f, glow * 0.88f);
            col += float3(0.95f, 0.72f, 0.45f) * exp(-dot(uv - lPos, uv - lPos) * 8.0f) * 0.08f;
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.005f);
            return;
        }

        if (u.stratum == 1u) {
            uint nS = u.aaSamples >= 4u ? 4u : 1u;
            float3 premul = float3(0.0f);
            float alphaSum = 0.0f;
            for (uint s = 0u; s < nS; ++s) {
                float2 suv = getUV(gid, outSize, u.fullSize, u.yRange, rgssOffset(s, nS));
                float4 samp = evalCitadelStratum1(suv, aspect, vf, base, concreteMid, concreteLit, L);
                premul += samp.rgb * samp.a;
                alphaSum += samp.a;
            }
            float a = alphaSum / float(nS);
            float3 rgb = a > 1e-4f ? (premul / alphaSum) : float3(0.0f);
            writePixel(out, gid, guardLuminance(rgb, false), a, u.seed ^ 73u, 0.004f);
            return;
        }

        float frame = smoothstep(0.32f, 0.0f, uv.y) * 0.34f;
        writePixel(out, gid, base * 0.55f, frame, u.seed ^ 109u, 0.003f);
    }
    """#

// MARK: - CanvasView Background, Grid, Dither & Pour Integration

private var spreads: [CALayer] = []
private var inkLook = ("", false, false)
private weak var bgHookOwner: CanvasView?
private var bgPointerMonitor: Any?
private var worldPlanesReady: (key: String, planes: [Backgrounds.ParallaxPlane])?
private struct BakedLightEntry {
    weak var bg: CALayer?
    let wideLayer: CALayer
    let glowLayer: CALayer
    var hasLight = false
    var hasWide = false
    var vignetteEnabled = false
    var ready = false
    var colorKey = ""
    var key = ""
    var gen: UInt64 = 0
}
private var bakedLightHosts: [ObjectIdentifier: BakedLightEntry] = [:]
private var gridLayoutBounds: [ObjectIdentifier: CGSize] = [:]
private var lastGridScale: CGFloat = 0
private var gridGen = 0
private var rippleGen = 0

extension CanvasView {
    /// Built once in init. Under the world: base colour, pre-baked anti-banded gradients, multi-plane Retina world
    /// or texture, grid, and vignette.
    func makeBackground() {
        let still = Chrome.still("position", "bounds", "contents", "opacity", "hidden", "transform")
        bg.frame = bounds
        bg.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        bg.actions = still
        bg.isOpaque = !glassOn
        layer?.isOpaque = !glassOn
        for l in [wideGlow, glow, backdrop, texHost, gridHost, vignette] {
            l.frame = bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            l.actions = still
            bg.addSublayer(l)
        }
        installBakedLightLayers()
        Backgrounds.registerPrimaryParallaxHost(backdrop)
        var gridActions = gridRows.actions ?? [:]
        gridActions["transform"] = NSNull()
        gridRows.actions = gridActions
        gridHost.addSublayer(gridRows)
        vignette.type = .radial
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.21, y: 1.21)
        vignette.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor(white: 0, alpha: 0.45).cgColor]
        vignette.locations = [0, 0.35, 1]
        layer?.insertSublayer(bg, at: 0)
        Backgrounds.syncParallaxSettings()
        installBackgroundHooks()
    }

    private func installBakedLightLayers() {
        bakedLightHosts = bakedLightHosts.filter { $0.value.bg != nil }
        let id = ObjectIdentifier(bg)
        guard bakedLightHosts[id] == nil else { return }
        let still = Chrome.still("position", "bounds", "contents", "opacity", "hidden", "transform")
        let wideLayer = CALayer()
        let glowLayer = CALayer()
        for l in [wideLayer, glowLayer] {
            l.frame = bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            l.actions = still
            l.contentsScale = 1
            l.isOpaque = true
            l.isHidden = true
            l.magnificationFilter = .linear
            l.minificationFilter = .linear
        }
        bg.insertSublayer(wideLayer, above: wideGlow)
        bg.insertSublayer(glowLayer, above: glow)
        bakedLightHosts[id] = BakedLightEntry(bg: bg, wideLayer: wideLayer, glowLayer: glowLayer)
    }

    /// Pre-bakes radial/axial drawn lights with IGN dither off-main-thread. Live CAGradientLayers render frame 0
    /// synchronously (preserving headless render parity) and swap seamlessly to opaque bitmaps once ready.
    private func scheduleBakedLight(
        for th: Theme, gradient: Gradient, tint: String, hasLight: Bool, hasWide: Bool, vignetteEnabled: Bool
    ) {
        let id = ObjectIdentifier(bg)
        guard var entry = bakedLightHosts[id] else { return }
        entry.hasLight = hasLight
        entry.hasWide = hasWide
        entry.vignetteEnabled = vignetteEnabled
        guard hasLight else {
            entry.ready = false
            entry.colorKey = ""
            entry.key = ""
            entry.gen &+= 1
            entry.wideLayer.isHidden = true
            entry.wideLayer.contents = nil
            entry.glowLayer.isHidden = true
            entry.glowLayer.contents = nil
            bakedLightHosts[id] = entry
            return
        }
        let gradTag = {
            if case .axial = th.backdrop { return gradient.text }
            return ""
        }()
        let colorKey = "\(th.name)|\(tint)|\(gradTag)|\(hasWide ? 1 : 0)"
        let bakeKey = "\(colorKey)|\(Int(bounds.width.rounded()))x\(Int(bounds.height.rounded()))"
        if entry.ready, entry.key == bakeKey, entry.glowLayer.contents != nil,
            !hasWide || entry.wideLayer.contents != nil
        {
            glow.isHidden = true
            wideGlow.isHidden = true
            bakedLightHosts[id] = entry
            return
        }
        let canKeepStretched =
            entry.colorKey == colorKey && entry.glowLayer.contents != nil
            && (!hasWide || entry.wideLayer.contents != nil)
        if canKeepStretched {
            // Pure resize or display move with identical colours: keep stretched baked layers visible until the
            // newly sized bitmap swaps in atomically so drawn themes never flash flat base/black.
            entry.ready = true
        } else {
            entry.ready = false
            entry.colorKey = ""
            entry.glowLayer.isHidden = true
            entry.wideLayer.isHidden = true
        }
        guard bounds.width > 0, bounds.height > 0 else {
            entry.key = ""
            bakedLightHosts[id] = entry
            if !canKeepStretched { layoutDepth() }
            return
        }
        guard entry.key != bakeKey else {
            bakedLightHosts[id] = entry
            if !canKeepStretched { layoutDepth() }
            return
        }
        entry.key = bakeKey
        entry.gen &+= 1
        let gen = entry.gen
        let size = bounds.size
        bakedLightHosts[id] = entry
        if !canKeepStretched { layoutDepth() }
        Backgrounds.queue.async { [weak self] in
            let glowImg = Backgrounds.bakeDrawnLight(th, size: size, gradient: gradient, wide: false)
            let wideImg = hasWide ? Backgrounds.bakeDrawnLight(th, size: size, gradient: gradient, wide: true) : nil
            DispatchQueue.main.async {
                guard let self, var cur = bakedLightHosts[id], cur.gen == gen, cur.key == bakeKey, let glowImg,
                    !hasWide || wideImg != nil
                else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                cur.glowLayer.contents = glowImg
                cur.wideLayer.contents = wideImg
                cur.colorKey = colorKey
                cur.ready = true
                bakedLightHosts[id] = cur
                self.glow.isHidden = true
                self.wideGlow.isHidden = true
                self.layoutDepth()
                CATransaction.commit()
            }
        }
    }

    /// Event-driven critically-damped pointer parallax without polling or touching sibling files.
    private func installBackgroundHooks() {
        if bgHookOwner !== self {
            if let old = bgPointerMonitor {
                NSEvent.removeMonitor(old)
                bgPointerMonitor = nil
            }
            bgHookOwner = self
        }
        if bgPointerMonitor == nil {
            bgPointerMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] event in
                guard let self else {
                    if let m = bgPointerMonitor {
                        NSEvent.removeMonitor(m)
                        bgPointerMonitor = nil
                    }
                    return event
                }
                if !calm, !self.outOfSight, self.inside == nil, self.modal == nil,
                    !self.bg.isHidden, !self.immersed, self.fly == nil, self.steering == nil,
                    self.drag == nil, self.resizing == nil,
                    self.window?.isVisible == true, event.window === self.window,
                    self.backdrop.sublayers?.isEmpty == false,
                    Backgrounds.cachedDepthEnabled
                {
                    let pt = self.convert(event.locationInWindow, from: nil)
                    let norm = CGPoint(
                        x: min(max(pt.x / max(self.bounds.width, 1), 0), 1),
                        y: min(max(pt.y / max(self.bounds.height, 1), 0), 1))
                    Backgrounds.steerParallax(
                        in: self.backdrop, view: self, cameraOffset: self.cam.offset, scale: self.cam.scale,
                        pointer: norm, intensity: Backgrounds.cachedParallaxStrength, calm: calm)
                    self.depthPointer = norm
                }
                return event
            }
        }
    }

    /// Puts the chosen theme on: native-Retina background, multi-stratum world, dither, grid and ink.
    func applyTheme(animated: Bool = true) {
        let s = Settings.shared
        let chosen = s.theme
        let tint = s.string(Settings.tintKey(chosen))
        var th = chosen
        let finish = s.finish
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let variant = s.bgVariantIndex
        let lightAngle = s.bgLightAngle(for: th)

        if th.bitmap {
            let at = th.name == "Halftone" ? s.halftoneAt : .zero
            let cell = s.halftoneCell
            let size = bounds.size
            let (blur, dark) = (s.glassBlur, s.glassTint)
            let glass = finish == .sharp ? "" : " \(finish.rawValue) \(Int(blur)) \(Int(dark * 100))"
            // the whole screen's picture: the window's size and place only choose the part
            let screenFrame = (window?.screen ?? NSScreen.main)?.frame ?? bounds  // no screen for a moment
            let desk =
                "Desktop \(Int(screenFrame.minX)),\(Int(screenFrame.minY)),"
                + "\(Int(screenFrame.width))x\(Int(screenFrame.height))@\(Int(backing))x"
            let key: String
            if th.texture != nil {
                key = "\(th.name) \(tint)"
            } else if th.multiPlane {
                let bleed = Backgrounds.parallaxBleed(for: bounds)
                let envSize = CGSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
                key =
                    "\(th.name) \(tint) v\(variant) a\(Int(lightAngle.rounded())) "
                    + "\(Int(envSize.width))x\(Int(envSize.height))@\(Int(backing))x"
            } else if th.isDesktop {
                key = desk + glass
            } else {
                let vTag = variant == 0 ? "" : " v\(variant)"
                let keySize = finish == .sharp ? size : Backgrounds.glassHalfSize(size)
                key =
                    "\(th.name) \(tint)\(vTag) \(Int(keySize.width))x\(Int(keySize.height))"
                    + (th.name == "Halftone"
                        ? " \(cell) @\(Int(backing))x \(at.x),\(at.y)" : " @\(Int(backing))x\(glass)")
            }

            var needsKeyMatchBake = false
            if picKey == key, th.multiPlane {
                if picWanted != key {
                    picWanted = key
                    Backgrounds.tileLock.withLock { Backgrounds.wanted = key }
                }
                if worldPlanesReady?.key != key || (worldPlanesReady?.planes.isEmpty ?? true) {
                    let bleed = Backgrounds.parallaxBleed(for: bounds)
                    let envSize = CGSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
                    if let cached = Backgrounds.cachedPlanes(
                        for: th, size: envSize, variant: variant, lightAngle: lightAngle, scale: backing),
                        !cached.isEmpty
                    {
                        worldPlanesReady = (key, cached)
                    } else {
                        needsKeyMatchBake = true
                        picKey = nil
                        picWanted = nil
                    }
                }
            }
            guard !needsKeyMatchBake, picKey == key else {
                guard picWanted != key, size.width > 0, size.height > 0 else { return }
                picWanted = key
                let screen = window?.screen ?? NSScreen.main
                let t = th
                // Another finish of the picture you see is made from its kept copy: a new one stops the screen for 80 to
                // 170 ms.
                let kept =
                    picKey?.hasPrefix(desk) == true && FileManager.default.fileExists(atPath: Backgrounds.deskFile.path)
                let shoot =
                    th.isDesktop && !kept
                    ? (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(
                        CGDisplayBounds) : nil
                if shoot != nil {
                    wallSeen = (
                        screen.flatMap(NSWorkspace.shared.desktopImageURL), CACurrentMediaTime(),
                        NSApp.effectiveAppearance.name
                    )
                }
                let bleed = Backgrounds.parallaxBleed(for: bounds)
                let renderSize =
                    t.multiPlane
                    ? CGSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
                    : t.isDesktop ? screenFrame.size : size
                if t.multiPlane { worldPlanesReady = nil }
                Backgrounds.tileLock.withLock { Backgrounds.wanted = key }
                Backgrounds.queue.async { [weak self] in
                    guard Backgrounds.tileLock.withLock({ Backgrounds.wanted == key }) else { return }
                    let t0 = CACurrentMediaTime()
                    if t.multiPlane {
                        let layers = Backgrounds.planes(
                            t, size: renderSize, variant: variant, lightAngle: lightAngle, scale: backing)
                        let ms = Int((CACurrentMediaTime() - t0) * 1000)
                        DispatchQueue.main.async {
                            guard let self, self.picWanted == key else { return }
                            let desc =
                                layers.first.map { "\($0.image.width)x\($0.image.height) px x\(layers.count)" }
                                ?? "not made"
                            log("theme: \(t.name) 4K strata \(desc) in \(ms) ms off the main thread")
                            worldPlanesReady = (key, layers)
                            self.picKey = key
                            self.picture = layers.first?.image
                            self.applyTheme(animated: animated)
                        }
                    } else {
                        Backgrounds.shot = false
                        let img = Backgrounds.backdrop(
                            t, size: renderSize, shoot: shoot, at: at, cell: cell,
                            scale: backing, variant: variant, lightAngle: lightAngle, finish: finish, blur: blur,
                            dark: dark)
                        let veil = Backgrounds.dark
                        let light = t.isDesktop ? img.map { CustomWallStore.analyzePolarity($0).light } : nil
                        let ms = Int((CACurrentMediaTime() - t0) * 1000)
                        let why = Backgrounds.why
                        let shot = Backgrounds.shot
                        DispatchQueue.main.async {
                            guard let self else { return }
                            // none taken (a full screen Space has no wallpaper): the next Space is asked again
                            if shoot != nil, !shot {
                                self.wallSeen.url = nil
                                if why == "display or Space transition in progress" { self.wallAgain() }
                            }
                            guard self.picWanted == key else { return }
                            let logName = t.isCustom ? "Custom" : t.name
                            log(
                                "theme: \(logName) background \(img.map { "\($0.width)x\($0.height) px" } ?? "not made") in \(ms) ms off the main thread"
                                    + (img == nil ? "; \(why): Graphite's background instead" : ""))
                            worldPlanesReady = nil
                            self.picKey = key
                            self.picture = img
                            self.glassVeil = veil
                            if t.isDesktop {
                                Settings.shared.deskNote = img == nil ? Copy.Pref.deskFallback : ""
                            }
                            if let light {
                                if light != t.light {
                                    UserDefaults.standard.set(light, forKey: Settings.deskLight)
                                    return self.settingChanged(.theme)  // the text turns dark or white
                                }
                            }
                            self.applyTheme(animated: animated)
                        }
                    }
                }
                return
            }
            if picture == nil { th = Theme.named("Graphite") }
            picWanted = key
            Backgrounds.tileLock.withLock { Backgrounds.wanted = key }
        } else {
            picWanted = ""
            Backgrounds.tileLock.withLock { Backgrounds.wanted = "" }
        }

        let style = s.gridStyle
        let look =
            "\(th.name) \(style) \(s.string(.gradient)) \(tint) v\(variant) a\(Int(lightAngle.rounded())) \(picKey ?? "")"
        endRipple()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let moved =
            animated && th.name == "Halftone" && shownLook?.hasPrefix("Halftone ") == true
            && shownLook?.split(separator: " ").last != look.split(separator: " ").last
        if !moved || calm { endSpread() }
        if moved, calm {
            let a = CABasicAnimation(keyPath: "contents")
            a.fromValue = backdrop.contents
            a.duration = Tokens.calmFade
            a.timingFunction = easeOut
            backdrop.add(a, forKey: "light")
        } else if moved {
            let f = CALayer()
            f.frame = backdrop.frame
            f.contents = picture
            f.contentsScale = backing
            f.magnificationFilter = .linear
            f.staysSharpWhenSmaller()
            let b = f.bounds
            let p = CGPoint(x: s.halftoneAt.x * b.width, y: (1 - s.halftoneAt.y) * b.height)
            let r =
                ([
                    CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY),
                    CGPoint(x: b.maxX, y: b.maxY),
                ].map { hypot($0.x - p.x, $0.y - p.y) }.max() ?? 0) + 2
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
            if !calm, !shown.hasPrefix(th.name + " ") {
                if glassOn {  // it leaves from its picture, which looks the same
                    backdrop.isHidden = false
                    bg.backgroundColor = Theme.black.cgColor
                }
                pour(from: pourAt ?? CGPoint(x: bounds.midX, y: bounds.midY))
            } else if !glassOn || finish != .sharp {  // from no background to a picture a fade begins with a flash
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Tokens.themeChange
                fade.timingFunction = easeOut
                bg.add(fade, forKey: "theme")
            }
        }
        pourAt = nil
        bg.backgroundColor = th.base.cgColor
        layer?.backgroundColor = th.base.cgColor
        glow.isHidden = false
        glow.locations = nil
        let vignetteOn = s.bool(.depth) && !calm && !th.isDesktop
        vignette.isHidden = !vignetteOn
        var wide = false
        switch th.backdrop {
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
        let hasLight = !glow.isHidden
        let hasWide = wide && hasLight && vignetteOn
        wideGlow.isHidden = !hasWide
        if !hasWide { glow.opacity = 1 }
        backdrop.isHidden = !th.bitmap || th.texture != nil

        if th.multiPlane {
            if worldPlanesReady?.key != picKey || (worldPlanesReady?.planes.isEmpty ?? true) {
                let bleed = Backgrounds.parallaxBleed(for: bounds)
                let envSize = CGSize(width: bounds.width + bleed * 2, height: bounds.height + bleed * 2)
                if let cached = Backgrounds.cachedPlanes(
                    for: th, size: envSize, variant: variant, lightAngle: lightAngle, scale: backing),
                    !cached.isEmpty, let picKey
                {
                    worldPlanesReady = (picKey, cached)
                }
            }
        }
        if th.multiPlane, let ready = worldPlanesReady, ready.key == picKey, !ready.planes.isEmpty {
            Backgrounds.attachParallaxPlanes(
                ready.planes, in: backdrop, bounds: bounds, backingScale: backing,
                parallaxStrength: th.parallaxStrength)
        } else {
            Backgrounds.detachParallaxPlanes(from: backdrop)
            if spreads.isEmpty { backdrop.contents = th.bitmap && th.texture == nil ? picture : nil }
            backdrop.contentsScale =
                (th.name == "Halftone" || th.isPhotoWorld || th.isCustom || th.isDesktop) ? backing : 1
            backdrop.isOpaque = th.isPhotoWorld || th.isCustom || th.isDesktop
            backdrop.magnificationFilter = .linear
            backdrop.staysSharpWhenSmaller()
            if !th.multiPlane {
                worldPlanesReady = nil
                if !th.bitmap {
                    picture = nil
                    picKey = nil
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.pour) {
                    let cur = Settings.shared.theme
                    // on glass the sharp picture is needed no more: 30 MB
                    if Settings.shared.finish != .sharp || !cur.multiPlane && !cur.isPhotoWorld && !cur.isCustom {
                        Backgrounds.clearActiveWorld()
                    }
                }
            }
        }

        layoutDesk()
        putTexture(th)
        scheduleBakedLight(
            for: th, gradient: s.gradient, tint: tint, hasLight: hasLight, hasWide: hasWide,
            vignetteEnabled: vignetteOn)
        let edge = th.light ? hex(0x8C7650, 0.10) : NSColor(white: 0, alpha: 0.45)
        vignette.colors = [edge.withAlphaComponent(0).cgColor, edge.withAlphaComponent(0).cgColor, edge.cgColor]
        let g = (style: style, color: th.gridColor, minor: th.minor, major: th.major)
        if gridLook != g || abs(lastGridScale - backing) > 0.01 {
            gridLook = g
            lastGridScale = backing
            gridPictures = [:]
            gridStep = -1
            gridP = -1
            if style != .off { prewarmGridPictures(look: g, backing: backing) }
        }
        gridRows.isHidden = style == .off
        let ik = ("\(th.name) \(th.light) \(finish)", highContrast, solidMaterials)
        if !moved, ik != inkLook {
            inkLook = ik
            paintInk(th)
        }
        layGlass()
        CATransaction.commit()
        layoutGrid()
        layoutDepth()
        if shownLook != look {
            let logName = th.isCustom ? "Custom" : th.name
            log(
                "theme: \(logName), grid \(style.rawValue.lowercased())\(animated && shownLook != nil ? calm || shownLook!.hasPrefix(th.name + " ") ? ", crossfade" : ", pour" : "")"
            )
        }
        shownLook = look
    }

    /// Texture tile repeated across the window with crisp linear/trilinear filtering.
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
        cell.magnificationFilter = .linear
        cell.staysSharpWhenSmaller()
        row.instanceCount = Int((bounds.width / size.width).rounded(.up))
        row.instanceTransform = CATransform3DMakeTranslation(size.width, 0, 0)
        rows.instanceCount = Int((bounds.height / size.height).rounded(.up))
        rows.instanceTransform = CATransform3DMakeTranslation(0, size.height, 0)
        rows.addSublayer(row)
        row.addSublayer(cell)
        texHost.addSublayer(rows)
    }

    /// Signature move 1, the pour (DESIGN.md 12, item 5).
    func pour(from p: CGPoint) {
        let old = CALayer()
        old.frame = bounds
        old.backgroundColor = bg.backgroundColor
        let baked = bakedLightHosts[ObjectIdentifier(bg)]
        let sources: [CALayer] = [wideGlow, baked?.wideLayer, glow, baked?.glowLayer, backdrop, texHost].compactMap {
            $0
        }
        for l in sources where !l.isHidden {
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
                    copy.bounds = pl.bounds
                    copy.position = pl.position
                    copy.anchorPoint = pl.anchorPoint
                    copy.contents = pl.contents
                    copy.contentsScale = pl.contentsScale
                    copy.opacity = pl.opacity
                    copy.transform = pl.transform
                    copy.magnificationFilter = pl.magnificationFilter
                    copy.minificationFilter = pl.minificationFilter
                    copy.minificationFilterBias = pl.minificationFilterBias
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
                c.contentsRect = l.contentsRect
                c.magnificationFilter = l.magnificationFilter
                c.backgroundColor = l.backgroundColor
            }
            c.frame = bounds
            c.opacity = l.opacity
            old.addSublayer(c)
        }
        let r =
            ([
                CGPoint(x: 0, y: 0), CGPoint(x: bounds.width, y: 0), CGPoint(x: 0, y: bounds.height),
                CGPoint(x: bounds.width, y: bounds.height),
            ].map { hypot($0.x - p.x, $0.y - p.y) }.max() ?? 0) + 2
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
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.pour) {
            old.removeFromSuperlayer()
            for sub in old.sublayers ?? [] {
                sub.sublayers?.forEach { $0.contents = nil }
                sub.sublayers = nil
                sub.contents = nil
            }
            old.sublayers = nil
        }
    }

    func clickBackground(at p: CGPoint) {
        guard modal == nil, inside == nil, !subviews.contains(where: { !$0.isHidden && $0.frame.contains(p) }) else {
            return
        }
        poke(at: p)
    }
    func poke(at p: CGPoint) { if Settings.shared.theme.name == "Halftone" { moveLight(to: p) } else { ripple(at: p) } }
    func moveLight(to p: CGPoint) {
        guard Settings.shared.theme.name == "Halftone", bounds.width > 0, bounds.height > 0 else { return }
        Settings.shared.set(.halftoneAt, "\(p.x / bounds.width),\(1 - p.y / bounds.height)")
    }
    func endSpread(_ f: CALayer? = nil) {
        guard let i = f.map({ l in spreads.firstIndex { $0 === l } }) ?? spreads.indices.last else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.contents = spreads[i].contents
        spreads[...i].forEach { $0.removeFromSuperlayer() }
        spreads.removeSubrange(...i)
        CATransaction.commit()
    }
    func ripple(at p: CGPoint) {
        endRipple()
        let R = Tokens.Ripple.self
        let k = window?.backingScaleFactor ?? 2
        let p = CGPoint(x: (p.x * k).rounded() / k, y: (p.y * k).rounded() / k)
        guard HotSettings.shared.ripple, !calm, !gridRows.isHidden, let cell = gridPictures[gridStep] else { return }
        let gridOrigin = gridRows.position
        let tileSide = 8 * (gridP > 0 ? gridP : 20)
        let snapCam = cam
        let snapBounds = bounds
        rippleGen &+= 1
        let gen = rippleGen
        let pxSide = Int(2 * R.radius * k)
        Backgrounds.queue.async { [weak self] in
            guard let c = Backgrounds.context(pxSide, pxSide) else { return }
            c.scaleBy(x: k, y: k)
            c.translateBy(x: R.radius - p.x, y: R.radius - p.y)
            c.draw(
                cell, in: CGRect(origin: gridOrigin, size: CGSize(width: tileSide, height: tileSide)), byTiling: true)
            guard let patch = c.makeImage() else { return }
            DispatchQueue.main.async {
                guard let self, rippleGen == gen, self.cam == snapCam, !self.gridRows.isHidden,
                    !calm, self.modal == nil, self.inside == nil
                else { return }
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
                h.addRect(snapBounds)
                h.addEllipse(
                    in: CGRect(x: p.x - R.radius, y: p.y - R.radius, width: 2 * R.radius, height: 2 * R.radius))
                hole.path = h
                hole.fillRule = .evenOdd
                self.gridHost.mask = hole
                self.bg.insertSublayer(host, above: self.gridHost)
                self.rippleHost = host
                self.rippleCam = snapCam
                CATransaction.commit()
            }
        }
    }
    func endRipple() {
        rippleGen &+= 1
        guard let h = rippleHost else { return }
        rippleHost = nil
        h.removeFromSuperlayer()
        h.sublayers?.forEach { $0.contents = nil }
        h.sublayers = nil
        gridHost.mask = nil
    }

    /// Text on a picture of your own, sharp: one ink cannot be read on all of it (white on mid grey is 3.7:1), so it stands on
    /// a soft shade of the theme's base. Drawn once and kept, so a moving canvas does not blur it anew each frame.
    func halo(_ l: CALayer, _ th: Theme) {
        // a picture on glass is dark enough itself; what lies behind a see-through window can be a white page
        let on = (th.isDesktop || th.isCustom) && (Settings.shared.finish == .sharp || glassOn)
        l.shadowOpacity = on ? 0.9 : 0
        l.shadowColor = th.base.cgColor
        l.shadowRadius = 3
        l.shadowOffset = .zero
        l.shouldRasterize = on
        l.rasterizationScale = 2
    }
    func paintInk(_ th: Theme) {
        ink = th.ink
        shadowRest = th.shadow
        shadowLift = th.light ? 0.4 : 1
        tileEdge = highContrast ? max(th.edge, 0.3) : th.edge
        let mark = { (ink: NSColor, symbol: String, what: String) in
            Chrome.mark(ink, symbol, what, size: 11, weight: .medium)
        }
        closeMark = mark(th.ink(Tokens.inkSecondary), "xmark", Copy.Strip.closeMark)
        headMarks = [
            "focus": mark(th.ink(Tokens.inkSecondary), "arrow.up.left.and.arrow.down.right", Copy.Strip.focusMark),
            "more": mark(th.ink(Tokens.inkSecondary), "ellipsis", Copy.Tip.tileMore),
            "conceal": mark(th.ink(Tokens.inkSecondary), "eye.slash", Copy.Strip.conceal),
            "reveal": mark(th.ink(Tokens.inkSecondary), "eye", Copy.Strip.reveal),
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
        layoutRing()
        window?.appearance = NSAppearance(named: th.light ? .aqua : .darkAqua)
        timeClock.paint(th.ink)
        (splitSeam ?? splitState.cachedSeam)?.paintTheme()
        for t in tiles.values {
            t.label.foregroundColor =
                th.ink(Tokens.onCanvas(t === hovered ? Tokens.inkPrimary : Tokens.inkSecondary)).cgColor
            halo(t.label, th)
            t.closer.contents = closeMark
            t.focusMark.contents = headMarks["focus"]
            t.moreMark.contents = headMarks["more"]
            paintHideMark(t)
            t.frost?.paint()
            updateStateMark(t)
            t.shadow.opacity = drag?.tile === t ? shadowLift : shadowRest
            paintCap(t)
            paintBadge(t)
            paintOpener(t)
            paintColour(t)
        }
        paintShade()
        for t in loaders {
            t.label.foregroundColor = th.ink(Tokens.onCanvas(Tokens.inkSecondary)).cgColor
            halo(t.label, th)
        }
        halo(timeClock.layer, th)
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
            content?.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
            if let content { machine(content, th, system: system) }
            for case let b as Press in content?.subviews ?? [] where b.image != nil {
                b.contentTintColor = th.ink(Tokens.inkPrimary)
                b.hoverInk = th.ink
            }
        }
        paintLock()
        paintZen(th)
        if let m = modal {
            if solidMaterials {
                m.backdrop.layer?.backgroundColor = Tokens.scrim.cgColor
            } else {
                m.backdrop.subviews.last?.layer?.backgroundColor = Tokens.veil(light: th.light).cgColor
            }
            var content = m.panel.subviews.first
            var system = false
            if #available(macOS 26.0, *), let g = m.panel as? NSGlassEffectView {
                content = g.contentView
                system = true
            }
            content?.wantsLayer = true
            content?.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
            if let content { machine(content, th, system: system) }
            if m.kind == .closeConfirm { closeConfirm?.paint(theme: th) }
        }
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

    private static func renderGridTile(
        step i: Int, style: GridStyle, color: NSColor, minor: CGFloat, major: CGFloat, backing: CGFloat
    ) -> CGImage? {
        let q = 20 * pow(2, (CGFloat(i) + 0.5) / 8)
        let u = (q - 20) / 20
        let n = max(16, Int((8 * q * backing).rounded()))
        let k = CGFloat(n) / (8 * q)
        let rank = { (a: Int) in a % 8 == 0 ? 3 : a % 4 == 0 ? 2 : a % 2 == 0 ? 1 : 0 }
        guard let c = Backgrounds.context(n, n) else { return nil }
        if style == .lines {
            let lineW = max(1.0, (backing * 0.5).rounded())
            for a in 0..<8 {
                c.setFillColor(color.withAlphaComponent(gridAlpha(rank(a), u, minor: minor, major: major)).cgColor)
                let pos = (CGFloat(a) * q * k).rounded()
                c.fill(CGRect(x: pos, y: 0, width: lineW, height: CGFloat(n)))
                c.fill(CGRect(x: 0, y: pos, width: CGFloat(n), height: lineW))
            }
        } else {
            let r = max(1.4, backing * 1.05)
            for a in 0...8 {
                for b in 0...8 {
                    c.setFillColor(
                        color.withAlphaComponent(gridAlpha(min(rank(a), rank(b)), u, minor: minor, major: major))
                            .cgColor)
                    let cx = (CGFloat(a) * q * k).rounded()
                    let cy = (CGFloat(b) * q * k).rounded()
                    c.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                }
            }
        }
        return c.makeImage()
    }

    private static let initialGridLock = NSLock()
    private static var initialGridCache:
        (
            step: Int, style: GridStyle, colorHex: String, minor: CGFloat, major: CGFloat, backing: CGFloat,
            image: CGImage
        )?

    /// Renders bucket-0's initial grid tile off the main thread during launch so `layoutGrid()` hits cache instead
    /// of synchronously rasterizing a 640x640 RGBA bitmap on the main thread.
    static func prewarmInitialGridTile(backing: CGFloat = 2) {
        let s = Settings.shared
        let style = s.gridStyle
        guard style != .off else { return }
        let th = s.theme
        let scale = max(backing, 1)
        let img = renderGridTile(
            step: 0, style: style, color: th.gridColor, minor: th.minor, major: th.major, backing: scale)
        guard let img else { return }
        let colorHex = hexText(th.gridColor)
        initialGridLock.withLock {
            initialGridCache = (0, style, colorHex, th.minor, th.major, scale, img)
        }
    }

    private static func takePrewarmedGridTile(
        step: Int, look g: (style: GridStyle, color: NSColor, minor: CGFloat, major: CGFloat), backing: CGFloat
    ) -> CGImage? {
        let colorHex = hexText(g.color)
        return initialGridLock.withLock {
            guard let hit = initialGridCache, hit.step == step, hit.style == g.style, hit.colorHex == colorHex,
                abs(hit.minor - g.minor) < 0.0001, abs(hit.major - g.major) < 0.0001,
                abs(hit.backing - backing) < 0.01
            else { return nil }
            initialGridCache = nil
            return hit.image
        }
    }

    /// Pre-bakes all 8 zoom-level grid tiles off the main thread so zooming flights never stall mid-animation
    /// drawing 640x640 RGBA bitmaps synchronously on the main thread.
    private func prewarmGridPictures(
        look g: (style: GridStyle, color: NSColor, minor: CGFloat, major: CGFloat), backing: CGFloat
    ) {
        gridGen += 1
        let gen = gridGen
        let style = g.style
        let color = g.color
        let minor = g.minor
        let major = g.major
        Backgrounds.queue.async { [weak self] in
            var built: [Int: CGImage] = [:]
            for idx in 0..<8 {
                autoreleasepool {
                    if let img = CanvasView.renderGridTile(
                        step: idx, style: style, color: color, minor: minor, major: major, backing: backing)
                    {
                        built[idx] = img
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self, gridGen == gen else { return }
                for (k, v) in built where self.gridPictures[k] == nil { self.gridPictures[k] = v }
                if self.gridStep >= 0, let exact = self.gridPictures[self.gridStep],
                    self.gridCell.contents as AnyObject !== exact
                {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.gridCell.contents = exact
                    CATransaction.commit()
                }
            }
        }
    }

    // Crisp Retina grid: matches tile bounds and replicator stride directly to the octave pitch with
    // `staysSharpWhenSmaller()` (trilinear + bias) inside a non-animated transaction so zoom never shimmers.
    func layoutGrid() {
        guard bounds.width > 0, !gridRows.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        var p = 40 * cam.scale
        while p < 20 { p *= 2 }
        while p >= 40 { p /= 2 }
        let side = 8 * p
        let i = min(7, max(0, Int(log2(p / 20) * 8)))
        if i != gridStep || abs(lastGridScale - backing) > 0.01 {
            if abs(lastGridScale - backing) > 0.01 {
                gridPictures = [:]
                lastGridScale = backing
                if gridLook.style != .off { prewarmGridPictures(look: gridLook, backing: backing) }
            }
            if gridPictures[i] == nil {
                if fly != nil || steering != nil,
                    let fallback = gridPictures.min(by: { abs($0.key - i) < abs($1.key - i) })?.value
                {
                    // Mid-flight: avoid synchronous 640x640 CGContext drawing on the main thread; use nearest
                    // warmed bucket until off-main prewarm or landing completes.
                    gridCell.contents = fallback
                    gridCell.contentsScale = backing
                    gridCell.magnificationFilter = .linear
                    gridCell.minificationFilter = .linear
                } else {
                    gridStep = i
                    let g = gridLook
                    gridPictures[i] =
                        CanvasView.takePrewarmedGridTile(step: i, look: g, backing: backing)
                        ?? CanvasView.renderGridTile(
                            step: i, style: g.style, color: g.color, minor: g.minor, major: g.major, backing: backing)
                    gridCell.contents = gridPictures[i]
                    gridCell.contentsScale = backing
                    gridCell.magnificationFilter = .linear
                    gridCell.minificationFilter = .linear
                }
            } else {
                gridStep = i
                gridCell.contents = gridPictures[i]
                gridCell.contentsScale = backing
                gridCell.magnificationFilter = .linear
                gridCell.minificationFilter = .linear
            }
        }
        let bgID = ObjectIdentifier(bg)
        if abs(gridP - p) > 0.001 || gridLayoutBounds[bgID] != bounds.size {
            gridP = p
            gridLayoutBounds[bgID] = bounds.size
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

    func layoutDepth() {
        let u = Float(min(max(log(cam.scale / 0.2) / log(5), 0), 1))
        let entry = bakedLightHosts[ObjectIdentifier(bg)]
        let vignetteOn = entry?.vignetteEnabled ?? !vignette.isHidden
        let hideVignette = !vignetteOn || (1 - u) <= 0.004
        if vignette.isHidden != hideVignette { vignette.isHidden = hideVignette }
        if !hideVignette, abs(vignette.opacity - (1 - u)) > 0.004 { vignette.opacity = 1 - u }
        if let entry, entry.hasLight {
            let activeGlow = entry.ready ? entry.glowLayer : glow
            let activeWide = entry.ready ? entry.wideLayer : wideGlow
            if entry.ready {
                if !glow.isHidden { glow.isHidden = true }
                if !wideGlow.isHidden { wideGlow.isHidden = true }
            } else {
                if !entry.glowLayer.isHidden { entry.glowLayer.isHidden = true }
                if !entry.wideLayer.isHidden { entry.wideLayer.isHidden = true }
            }
            if entry.hasWide {
                let hideGlow = u <= 0.004
                let hideWide = u >= 0.996
                if activeGlow.isHidden != hideGlow { activeGlow.isHidden = hideGlow }
                if activeWide.isHidden != hideWide { activeWide.isHidden = hideWide }
                if !hideGlow, abs(activeGlow.opacity - u) > 0.004 { activeGlow.opacity = u }
                if entry.ready {
                    let opaqueGlow = u >= 0.996
                    if activeGlow.isOpaque != opaqueGlow { activeGlow.isOpaque = opaqueGlow }
                }
            } else {
                if activeGlow.isHidden { activeGlow.isHidden = false }
                if !activeWide.isHidden { activeWide.isHidden = true }
                if activeGlow.opacity != 1 { activeGlow.opacity = 1 }
                if entry.ready, !activeGlow.isOpaque { activeGlow.isOpaque = true }
            }
        }

        if backdrop.sublayers?.isEmpty == false {
            let depthOn = Backgrounds.cachedDepthEnabled && !calm
            let inMotion = fly != nil || steering != nil
            // The spring writes the camera it began with, so it ends. The backdrop keeps the place it has, at the start of a
            // move and at its end: another one was a jump of up to 9 points in one frame. The pointer's next move springs
            // it on.
            if inMotion || drag != nil, let at = Backgrounds.stopParallaxSpring() { depthPointer = at }
            let strength = depthOn ? Backgrounds.cachedParallaxStrength : 0
            Backgrounds.applyParallax(
                in: backdrop, cameraOffset: cam.offset, scale: cam.scale,
                pointer: depthPointer, intensity: strength, calm: !depthOn, snapToPixels: !inMotion)
        }
    }

    func depthDip(except t: Tile) {
        guard HotSettings.shared.depth, !calm, fly?.long == true || dipped else { return }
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
    func depthNow(_ l: CALayer) -> CGFloat {
        guard let a = l.animation(forKey: "depth") as? CABasicAnimation, let f = a.fromValue as? NSNumber,
            let to = a.toValue as? NSNumber, a.duration > 0
        else { return 0 }
        let u = min(max((CACurrentMediaTime() - a.beginTime) / a.duration, 0), 1)
        let e = 1 - pow(1 - u, 3)
        return CGFloat(f.doubleValue + (to.doubleValue - f.doubleValue) * e)
    }

    override func setFrameSize(_ s: NSSize) {
        let oldBounds = bounds.size
        let resized = s != oldBounds
        let fanZoomed = splitPair == nil && resized && fan != nil ? nearCard : nil
        let was = splitPair == nil && resized ? (viewed ?? fanZoomed) : nil
        let flyingFull = splitPair == nil && resized && fly != nil ? full.flatMap { tiles[$0.id] } : nil
        super.setFrameSize(s)
        if let was {
            refill(was)
        } else if let t = flyingFull {
            refill(t)
        } else if resized, splitPair == nil, fan == nil, fly == nil, steering == nil, !tiles.isEmpty,
            oldBounds.width > 0, oldBounds.height > 0,
            full == nil
                && (s.width < oldBounds.width || s.height < oldBounds.height || cam.scale > nearReach
                    || !showsVisibleTile(at: cam))
        {
            // Keep the viewport's world center anchored when shrinking, clamping stale scales, or recovering off-screen tiles.
            cam.offset.x += (s.width - oldBounds.width) / 2
            cam.offset.y += (s.height - oldBounds.height) / 2
            cam = adaptCamera(cam)
            apply()
        }
        launchView()  // a start gets the whole screen after its first frame
        settled = false
        playBar?.place()
        layoutToolbar()
        shapeMap()
        layoutShelf()
        layoutClock()
        layoutZen()
        layoutHeadBar()
        layoutTransientOverlays(resized: resized)
        if let sp = splitPair { layoutSplitPair(sp, animated: false) }
        if pickBar != nil { layoutPickBar() }
        if fan != nil {
            if !inLiveResize { refan(zoomedCard: fanZoomed) } else { recenterShade() }
        } else if nearShaded != nil {
            recenterShade()
        }
        let near = nearReach
        let nextMaxScale = max(near, (full == nil && splitPair == nil ? near : reach) / (focus?.zoom ?? 1))
        if Camera.maxScale != nextMaxScale, !held || nextMaxScale > Camera.maxScale {
            Camera.maxScale = nextMaxScale
        }
        lens.bounds = bounds
        lens.position = CGPoint(x: bounds.midX, y: bounds.midY)
        guard bg.superlayer != nil else { return }
        endRipple()
        gridP = -1
        layoutGrid()
        if !inLiveResize { refreshBakedLight() }
        if Backgrounds.hasParallaxPlanes(in: backdrop) {
            Backgrounds.resizeParallaxPlanes(in: backdrop, bounds: bounds)
        }
        if Settings.shared.theme.texture != nil { putTexture(Settings.shared.theme) }
        layoutDesk()
        if !inLiveResize, !outOfSight, !enteringFullScreen, !systemAsleep, !lidClosed(),
            !stageIDs.contains(CGMainDisplayID())
        {
            scheduleScreenSettle()
        } else if outOfSight || enteringFullScreen {
            screenSettleNeeded = true
        }
    }

    private func refreshBakedLight() {
        guard let entry = bakedLightHosts[ObjectIdentifier(bg)], entry.hasLight else { return }
        let s = Settings.shared
        let th = s.theme
        scheduleBakedLight(
            for: th, gradient: s.gradient, tint: s.string(Settings.tintKey(th)), hasLight: true,
            hasWide: entry.hasWide, vignetteEnabled: entry.vignetteEnabled)
    }

    /// Reflows or dismisses transient overlays across viewport and display changes so popovers, toasts, mini
    /// players, rename fields, and top-anchored modals stay clamped inside the current canvas bounds.
    func layoutTransientOverlays(resized: Bool = false) {
        if resized, newWindowPopover != nil {
            closeNewWindowPopover(animated: false)
        } else if let pop = newWindowPopover {
            pop.position(in: bounds)
        }
        if resized, renaming != nil {
            endRename(commit: true)
        }
        if let m = mini {
            if bounds.width > 0, miniNow > 0 {
                miniNow = min(max(miniNow, 240), max(240, bounds.width * 0.6))
            }
            if !m.held {
                let raw = miniFrame(m)
                let minX = 16 + leftDockClearance()
                let maxX = max(minX, bounds.maxX - raw.width - 16 - rightDockClearance())
                let maxY = max(16, bounds.maxY - raw.height - 16 - notchOverlap)
                let f = CGRect(
                    x: min(max(raw.minX, minX), maxX).rounded(),
                    y: min(max(raw.minY, 16), maxY).rounded(),
                    width: raw.width, height: raw.height)
                if m.placed != f || m.frame != f {
                    m.placed = f
                    m.frame = f
                }
            }
        }
        layoutToastAndCoach()
        layoutModal()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // the other screen's size came first, with this one's scale
        if let sp = splitPair {
            layoutSplitPair(sp, animated: false)
        } else if let r = refilled, r.view == cam, fly == nil, let t = focus, t.id == r.id {
            refill(t)
        } else if full == nil, fan == nil, fly == nil, steering == nil, !tiles.isEmpty, cam.scale > nearReach {
            cam = adaptCamera(cam)
            apply()
        }
        gridPictures = [:]
        lastGridScale = 0
        gridP = -1
        layoutGrid()
        // Route backing-scale LOD and theme re-baking through the debounced 0.55 s screen-settle pass so
        // cross-display Space drags never decode HEIC or mutate SCStreams inside MenuBarAgent fence windows.
        if !inLiveResize, !outOfSight, !enteringFullScreen, !systemAsleep, !lidClosed(),
            !stageIDs.contains(CGMainDisplayID())
        {
            scheduleScreenSettle()
        } else {
            screenSettleNeeded = true
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if let sp = splitPair {
            layoutSplitPair(sp, animated: false)
        } else if let t = viewed {
            refill(t)
        }
        if fan != nil {
            refan()
        } else if nearShaded != nil {
            recenterShade()
        }
        if !outOfSight, !enteringFullScreen, Settings.shared.theme.bitmap, !systemAsleep, !lidClosed(),
            !stageIDs.contains(CGMainDisplayID())
        {
            applyTheme(animated: false)
        } else {
            refreshBakedLight()
        }
        if !outOfSight, !enteringFullScreen, !systemAsleep, !sessionInactive, !lidClosed(),
            !stageIDs.contains(CGMainDisplayID())
        {
            scheduleScreenSettle(delay: 0.1)
        } else if outOfSight || enteringFullScreen || systemAsleep || sessionInactive {
            screenSettleNeeded = true
        }
    }

    /// Real glass: with Desktop on Clear or Frosted the canvas has no background, and macOS blurs what lies behind the
    /// window. That costs nothing while the canvas rests, and the graphics chip while it moves (measured: 35% against 0
    /// for the picture, the same at any strength). The picture stands in where there is nothing to see (seesThrough).
    func layGlass() {
        guard let w = window, let setBlur = Backgrounds.setBlur else { return }
        let s = Settings.shared
        let on =
            picture != nil
            && seesThrough(
                desktop: s.theme.isDesktop, finish: s.finish, wanted: s.bool(.seeThrough), solid: solidMaterials,
                full: filling || w.styleMask.contains(.fullScreen), stage: !stages.isEmpty)
        let th = s.theme
        // behind a window in focus the canvas is black (solid)
        layer?.backgroundColor = bg.isHidden ? .black : on ? nil : th.base.cgColor
        bg.isOpaque = !on
        layer?.isOpaque = bg.isHidden || !on
        guard on || glassOn else { return }
        let changed = on != glassOn
        glassOn = on
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bg.backgroundColor =
            on
            ? (th.light ? Theme.white : Theme.black).withAlphaComponent(max(glassVeil, Tokens.glassTint)).cgColor
            : th.base.cgColor
        backdrop.isHidden = on || !th.bitmap || th.texture != nil
        if changed {
            w.isOpaque = !on
            w.backgroundColor = on ? .clear : .windowBackgroundColor
            w.invalidateShadow()
            for t in tiles.values + loaders {
                halo(t.label, th)
                paintCap(t)
            }
            halo(timeClock.layer, th)
            log("glass: \(on ? "see-through" : "its picture")")
        }
        CATransaction.commit()
        _ = setBlur(CGSMainConnectionID(), w.windowNumber, on && !bg.isHidden ? Int32(s.glassBlur) : 0)
    }

    /// Desktop: the part of the picture that lies under the window, pixel for pixel, so it looks like glass.
    func layoutDesk() {
        let all = CGRect(x: 0, y: 0, width: 1, height: 1)
        var part = all
        if Settings.shared.theme.isDesktop, picture != nil, let w = window, let s = w.screen {
            part = Backgrounds.deskPart(w.convertToScreen(convert(bounds, to: nil)), screen: s.frame)
        }
        guard backdrop.contentsRect != part else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.contentsRect = part
        CATransaction.commit()
    }

    /// You came to another Space. Its wallpaper is taken only if it is another one, a second after you got there: a
    /// picture of the whole screen in the middle of a swipe (80 to 170 ms, each time) made the swipe stutter.
    func wallAgain() {
        wallGen += 1
        let gen = wallGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if let self, self.wallGen == gen { self.takeWall() }
        }
    }
    private func takeWall() {
        let th = Settings.shared.theme
        guard th.isDesktop else { return }
        // the canvas is on another Space than the one you see: that Space's picture is not the one behind it
        guard
            deskIsHere(
                active: window?.isOnActiveSpace != false, full: window?.styleMask.contains(.fullScreen) == true)
        else { return }
        guard
            // one wallpaper file can hold a light and a dark picture
            wallSeen.look != NSApp.effectiveAppearance.name
                || wallDue(
                    seen: wallSeen.url, now: (window?.screen).flatMap(NSWorkspace.shared.desktopImageURL),
                    age: CACurrentMediaTime() - wallSeen.at)
        else { return }
        guard fly == nil, steering == nil, drag == nil, CACurrentMediaTime() - fingersAt > 2.0 else {
            return wallAgain()
        }
        picKey = nil
        picWanted = nil
        applyTheme()
    }
}

/// Real glass, not its picture? In full screen there is nothing behind the canvas. Without the hidden display the
/// browsers' own windows lie there, each seen twice.
func seesThrough(desktop: Bool, finish: Finish, wanted: Bool, solid: Bool, full: Bool, stage: Bool) -> Bool {
    desktop && finish != .sharp && wanted && !solid && !full && stage
}
/// Does the desktop picture you see now belong behind the canvas? A full screen Space has none of its own.
func deskIsHere(active: Bool, full: Bool) -> Bool { active || full }
/// Another wallpaper, or one taken half an hour ago: some change with the time of day under the same name.
func wallDue(seen: URL?, now: URL?, age: Double) -> Bool { now != seen || age > 1800 }

#if HOOKS
    func worldsCheck() {
        // 1. All 17 built-in themes, backward-compatible renamed aliases, categories, and capability truth table.
        assert(Theme.all.count == 17, "17 built-in themes: got \(Theme.all.count)")
        let expectedNames = [
            "Graphite", "Blueprint", "Dusk", "Ember", "Tide", "Dawn",
            "Topo", "Wave", "Halftone", "Void", "Paper",
            "Thar", "Taj", "Borealis", "Spiti", "Citadel", "Desktop",
        ]
        assert(Theme.all.map(\.name) == expectedNames, "all 17 built-in themes present in canonical order")
        for (legacy, modern) in [
            ("drafting", "Blueprint"), ("aurora", "Dusk"),
            ("yamuna", "Taj"), ("mehtab", "Taj"), ("taj mahal", "Taj"),
            ("monolith", "Citadel"),
            ("kolar", "Graphite"), ("khadi", "Graphite"), ("kintsugi", "Graphite"),
            ("horizon", "Spiti"), ("gridline", "Spiti"),
            ("caustic", "Borealis"), ("prism", "Borealis"),
            ("matcha", "Paper"), ("limestone", "Paper"),
        ] {
            assert(Theme.find(legacy)?.name == modern, "legacy id \(legacy) resolves to \(modern)")
        }
        for cat in ThemeCategory.allCases {
            assert(!cat.displayName.isEmpty, "ThemeCategory.\(cat) has displayName")
            if cat != .custom {
                assert(Theme.all.contains { $0.category == cat }, "ThemeCategory.\(cat) is populated")
            }
        }
        assert(ThemeCategory.custom.rawValue == "Your Images", "ThemeCategory.custom rawValue matches spec")
        assert(
            Theme.all.filter(\.light).map(\.name) == ["Dawn", "Paper"],
            "built-in light themes are Dawn and Paper")

        // Explicit capability truth table: static photos have a finish and no unusable variant/parallax/light/colour controls.
        for photo in ["Thar", "Taj", "Borealis", "Spiti"] {
            let th = Theme.named(photo)
            assert(
                th.isPhotoWorld && !th.multiPlane && !th.supportsVariants && !th.supportsParallax
                    && !th.supportsLightAngle && !th.supportsColourWells && th.colours.isEmpty && th.supportsFinish
                    && th.supportsGrid && th.supportsRipple,
                "\(photo) photo capability truth table")
        }
        let citadelCheck = Theme.named("Citadel")
        assert(
            citadelCheck.multiPlane && citadelCheck.supportsVariants && citadelCheck.supportsParallax
                && citadelCheck.supportsLightAngle && citadelCheck.supportsColourWells
                && citadelCheck.hasCustomizations,
            "Citadel procedural 3D capability truth table")
        for meshName in ["Ember", "Tide", "Dawn"] {
            let m = Theme.named(meshName)
            assert(
                m.supportsVariants && !m.supportsParallax && !m.supportsLightAngle && m.supportsColourWells,
                "\(meshName) mesh capability truth table")
        }
        assert(
            !Theme.named("Void").supportsGrid && !Theme.named("Void").supportsRipple, "Void disables grid and ripple")
        assert(
            Theme.named("Halftone").supportsGrid && !Theme.named("Halftone").supportsRipple,
            "Halftone disables ripple")

        // 2. Custom tint WCAG AA >= 4.5:1 enforcement across all 10 colourable themes.
        let colourable = Theme.all.filter(\.supportsColourWells)
        assert(colourable.count == 10, "10 built-in themes expose colour wells: got \(colourable.count)")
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

        // 3. Single-plane native 4K photographic plates + 3-plane Citadel unaligned row-stride regression.
        Backgrounds.clearCache()
        assert(Backgrounds.cachedBytes == 0, "clearCache empties all world and swatch caches")

        let hiRes = Backgrounds.planes(.named("Taj"), size: CGSize(width: 1728, height: 1117), variant: 0, scale: 2)
        assert(
            hiRes.count == 1 && hiRes[0].image.width == 3456 && hiRes[0].image.height == 2234,
            "Taj renders clean single-plane 1:1 Retina photo (got \(hiRes.count) planes \(hiRes.first.map { "\($0.image.width)x\($0.image.height)" } ?? "nil"))"
        )
        assert(
            Backgrounds.cachedBytes <= 40 * 1024 * 1024,
            "single-plane Taj stays <= 40 MB (got \(Backgrounds.cachedBytes / 1_048_576) MB)")

        let unalignedCitadel = Backgrounds.planes(
            .named("Citadel"), size: CGSize(width: 937, height: 600), variant: 0, lightAngle: 0, scale: 1)
        let alignedCitadel = Backgrounds.planes(
            .named("Citadel"), size: CGSize(width: 944, height: 600), variant: 0, lightAngle: 0, scale: 1)
        assert(
            unalignedCitadel.count == 3 && unalignedCitadel[1].image.width == 937
                && unalignedCitadel[1].image.bytesPerRow > 937 * 4,
            "Citadel 937 px wide tests non-64-byte-aligned row stride")
        if let uImg = unalignedCitadel[1].image.dataProvider?.data as Data?,
            let aImg = alignedCitadel[1].image.dataProvider?.data as Data?
        {
            let uBPR = unalignedCitadel[1].image.bytesPerRow
            let aBPR = alignedCitadel[1].image.bytesPerRow
            for row in [240, 420, 540] {
                var diffSum = 0.0
                var samples = 0
                for x in stride(from: 20, to: 917, by: 8) {
                    let ax = x * 944 / 937
                    let uOff = row * uBPR + x * 4
                    let aOff = row * aBPR + ax * 4
                    diffSum += abs(Double(uImg[uOff]) - Double(aImg[aOff]))
                    diffSum += abs(Double(uImg[uOff + 1]) - Double(aImg[aOff + 1]))
                    diffSum += abs(Double(uImg[uOff + 2]) - Double(aImg[aOff + 2]))
                    samples += 3
                }
                let meanDiff = diffSum / Double(max(samples, 1))
                assert(meanDiff < 12.0, "Citadel 937 px row \(row) sheared vs 944 px (meanDiff=\(meanDiff))")
            }
        }
        assert(Backgrounds.cachedWorldCount == 1, "active full-screen cache holds exactly 1 world")
        _ = Backgrounds.planes(.named("Thar"), size: CGSize(width: 1728, height: 1117), variant: 0, scale: 2)
        assert(
            Backgrounds.cachedWorldCount == 1,
            "switching worlds replaces active full-screen world instead of accumulating RAM")

        let sampleSize = CGSize(width: 240, height: 150)
        let citadel = Theme.named("Citadel")
        let cp = Backgrounds.planes(citadel, size: sampleSize, variant: 0)
        assert(
            cp.count == 3 && cp[0].depth < cp[1].depth && cp[1].depth < cp[2].depth,
            "Citadel renders 3 parallax strata ordered far -> mid -> near")
        if let l45 = Backgrounds.backdrop(citadel, size: sampleSize, variant: 1, lightAngle: 45)?.dataProvider?.data
            as Data?,
            let l225 = Backgrounds.backdrop(citadel, size: sampleSize, variant: 1, lightAngle: 225)?.dataProvider?.data
                as Data?
        {
            assert(l45 != l225, "Citadel raymarched shadows respond to lightAngle")
        } else {
            assertionFailure("Citadel backdrop images were not generated")
        }

        // All 17 built-in themes render crisp 2x swatches without populating activeWorld or invoking 4K MetalFX.
        Backgrounds.clearCache()
        for th in Theme.all {
            let sw = Backgrounds.swatch(
                th, size: CGSize(width: 152, height: 101), scale: 2,
                gradient: .dusk, grid: th.gridStyle(nil), variant: 0)
            assert(sw != nil && sw?.width == 304 && sw?.height == 202, "\(th.name) 2x swatch is 304x202 px")
        }
        assert(Backgrounds.cachedWorldCount == 0, "swatch generation must never populate full-screen activeWorld")
        Backgrounds.clearSwatchCache()
        assert(Backgrounds.cachedBytes == 0, "clearSwatchCache releases all swatch memory")

        // 4. CustomWallStore end-to-end test (add, Rec.709 polarity, Theme.find, swatch, fullImage, .bak recovery, remove).
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
            "chukki-custom-wall-test-\(UUID().uuidString)", isDirectory: true)
        let prevStorage = CustomWallStore.storageDirectory
        CustomWallStore.storageDirectory = tempRoot
        CustomWallStore.invalidateCache()
        defer {
            CustomWallStore.storageDirectory = prevStorage
            CustomWallStore.invalidateCache()
            try? FileManager.default.removeItem(at: tempRoot)
        }
        func makeTestPNG(_ name: String, w: Int, h: Int, fill: NSColor) -> URL {
            let url = tempRoot.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            if let ctx = Backgrounds.context(w, h) {
                ctx.setFillColor(fill.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                if let img = ctx.makeImage(),
                    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
                {
                    CGImageDestinationAddImage(dest, img, nil)
                    CGImageDestinationFinalize(dest)
                }
            }
            return url
        }
        let darkURL = makeTestPNG("Dark Studio.png", w: 640, h: 400, fill: hex(0x10141A))
        let lightURL = makeTestPNG("Bright Paper.png", w: 640, h: 400, fill: hex(0xF5F3EE))
        let badURL = tempRoot.appendingPathComponent("corrupt.png")
        try? Data("not-an-image".utf8).write(to: badURL)
        let addDone = DispatchSemaphore(value: 0)
        var addedEntries: [CustomWallEntry] = []
        var failedCount = 0
        CustomWallStore.add(urls: [darkURL, lightURL, badURL]) { added, _, failed in
            addedEntries = added
            failedCount = failed
            addDone.signal()
        }
        let deadline = Date().addingTimeInterval(5)
        while addDone.wait(timeout: .now()) != .success && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        assert(
            addedEntries.count == 2 && failedCount == 1, "CustomWallStore imports 2 valid images and rejects corrupt")
        assert(
            CustomWallStore.list().count == 2 && CustomWallStore.remainingSlots() == CustomWallStore.maxCount - 2,
            "CustomWallStore tracks remainingSlots")
        if let darkEntry = addedEntries.first(where: { $0.name == "Dark Studio" }),
            let lightEntry = addedEntries.first(where: { $0.name == "Bright Paper" })
        {
            assert(!darkEntry.light && lightEntry.light, "CustomWallStore detects dark vs light polarity via Rec.709")
            let darkKey = "custom:\(darkEntry.id)"
            let resolved = Theme.find(darkKey)
            assert(
                resolved?.name == darkKey && resolved?.displayName == "Dark Studio" && resolved?.isCustom == true
                    && resolved?.supportsFinish == true,
                "Theme.find resolves custom:<id> with clean capabilities")
            if let th = resolved {
                let sw = Backgrounds.swatch(
                    th, size: CGSize(width: 152, height: 101), scale: 2, gradient: .dusk, grid: .off)
                assert(sw != nil && sw?.width == 304 && sw?.height == 202, "custom theme swatch is 304x202")
                let full = CustomWallStore.fullImage(
                    id: darkEntry.id, maxSize: CGSize(width: 1440, height: 900), scale: 2)
                assert(
                    full != nil && full!.width <= 640 && full!.height <= 400, "fullImage never upscales small source")
            }
            // Corrupt index.json recovery from .bak
            try? Data("{bad".utf8).write(to: tempRoot.appendingPathComponent("index.json"))
            CustomWallStore.invalidateCache()
            assert(!CustomWallStore.list().isEmpty, "CustomWallStore recovers from corrupt index.json via .bak")
            assert(CustomWallStore.remove(id: darkEntry.id), "CustomWallStore.remove deletes entry")
            assert(
                Theme.find(darkKey) == nil && Theme.named(darkKey).name == "Graphite",
                "deleted custom theme falls back to Graphite")
        }

        // 5. Regression checks for Themes, Energy, SystemPressure, SolidStageWindow, and mid-flight deferral (#34/#48).
        assert(Gradient.parse("#112233,#445566,#778899,nan") == nil, "Gradient.parse rejects NaN angle")
        assert(Gradient.parse("#112233,#445566,#778899,inf") == nil, "Gradient.parse rejects infinite angle")
        assert(Gradient.parse("#112233,#445566,#778899,-45")?.angle == 315, "Gradient.parse wraps negative angle")
        let nanDelta = EnergyTracker.delta(prev: EnergySnapshot(), cur: EnergySnapshot(), dt: .nan)
        assert(nanDelta.cpuPct == 0 && nanDelta.wakeupsPerSec == 0, "EnergyTracker.delta guards non-finite dt")

        SystemPressure.resetForTesting()
        assert(!SystemPressure.isActive(now: 100, thermal: .nominal), "SystemPressure nominal at rest")
        SystemPressure.noteMemoryPressure(now: 100)
        assert(SystemPressure.isActive(now: 110, thermal: .nominal), "SystemPressure stays active within 30 s cooldown")
        assert(!SystemPressure.isActive(now: 131, thermal: .nominal), "SystemPressure decays after 30 s cooldown")
        assert(
            SystemPressure.isActive(now: 200, thermal: .serious), "SystemPressure activates on serious thermal state")
        assert(
            SystemPressure.shedFPS(60, focused: false, hovered: false, underPressure: true) == 5
                && SystemPressure.shedFPS(120, focused: true, hovered: false, underPressure: true) == 120
                && SystemPressure.shedFPS(30, focused: false, hovered: true, underPressure: true) == 30
                && SystemPressure.shedFPS(60, focused: false, hovered: false, underPressure: false) == 60,
            "SystemPressure sheds only non-focused/non-hovered background tiles while preserving 120 Hz focus")
        SystemPressure.resetForTesting()

        let lidWin = SolidStageWindow(level: .init(rawValue: 2), color: .black)
        assert(
            lidWin.isOpaque && lidWin.ignoresMouseEvents && !lidWin.hasShadow
                && lidWin.contentView?.wantsUpdateLayer == true && lidWin.contentView?.layer?.contents == nil,
            "SolidStageWindow uses zero-bitmap opaque CALayer backing")
        lidWin.backgroundColor = .white
        assert(lidWin.contentView?.layer?.backgroundColor != nil, "SolidStageWindow forwards backgroundColor to layer")
        lidWin.close()
        Backgrounds.markActiveWorldVolatile()

        assert(
            LOD.crispRes(zoom: 0.60) == 1.0 && LOD.crispRes(zoom: 0.35) == 0.75 && LOD.crispRes(zoom: 0.20) == 0.5,
            "LOD.crispRes keeps crisp 1.0/0.75/0.5 thresholds")

        // 6. 17-theme switch memory soak at full-bleed Retina resolution: photo worlds <= 40 MB, Citadel <= 96 MB,
        // cachedWorldCount <= 1, zero runaway accumulation across all theme switches.
        Backgrounds.clearCache()
        let soakSize = CGSize(width: 1874, height: 1230)
        var maxCachedBytes = 0
        for th in Theme.all {
            if th.multiPlane {
                let ps = Backgrounds.planes(th, size: soakSize, variant: 0, scale: 2)
                assert(
                    ps.count == 3 && ps[0].image.width == 3748 && ps[0].image.height == 2460,
                    "\(th.name) soak stratum 0 keeps 1:1 native 3748x2460 Retina sharpness")
                let bytes = Backgrounds.cachedBytes
                maxCachedBytes = max(maxCachedBytes, bytes)
                assert(
                    Backgrounds.cachedWorldCount == 1 && bytes <= Backgrounds.maxCacheBytes,
                    "\(th.name) soak stays <= \(Backgrounds.maxCacheBytes / 1_048_576) MB")
            } else if th.isPhotoWorld {
                let img = Backgrounds.backdrop(th, size: CGSize(width: 1728, height: 1117), scale: 2)
                assert(
                    img != nil && img!.width == 3456 && img!.height == 2234,
                    "\(th.name) single-plane photo renders 1:1 3456x2234 Retina")
                let bytes = Backgrounds.cachedBytes
                maxCachedBytes = max(maxCachedBytes, bytes)
                assert(
                    Backgrounds.cachedWorldCount == 1 && bytes <= 40 * 1024 * 1024,
                    "\(th.name) photo world stays <= 40 MB (got \(bytes / 1_048_576) MB)")
            } else if th.bitmap && !th.isDesktop {
                _ = Backgrounds.backdrop(th, size: CGSize(width: 600, height: 400), scale: 2, variant: 0)
                assert(Backgrounds.cachedWorldCount <= 1, "classic bitmap theme never accumulates worlds")
            }
        }
        Backgrounds.clearCache()
        assert(
            Backgrounds.cachedBytes == 0 && Backgrounds.cachedWorldCount == 0,
            "17-theme soak clearCache drops cachedBytes to 0 (peak \(maxCachedBytes / 1_048_576) MB)")

        // 7. Retina-parallel parallax invariants on Citadel: m34 == 0, monotonic shift, pixel snap, calm identity.
        let host = CALayer()
        host.bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let citadelPlanes = Backgrounds.planes(citadel, size: sampleSize, variant: 0)
        Backgrounds.attachParallaxPlanes(
            citadelPlanes, in: host, bounds: host.bounds, backingScale: 2, parallaxStrength: 1.0)
        assert(host.sublayers?.count == 3, "attachParallaxPlanes installs 3 Citadel plane sublayers")

        Backgrounds.applyParallax(
            in: host,
            cameraOffset: CGPoint(x: 640, y: -420),
            scale: 0.85,
            pointer: CGPoint(x: 1.0, y: 0.0),
            intensity: 1.0,
            calm: false,
            snapToPixels: true)
        let subs = host.sublayers!
        for sub in subs {
            assert(sub.animationKeys() == nil, "applyParallax disables implicit CAAnimations")
            assert(abs(sub.transform.m34) < 1e-9, "Retina-parallel parallax keeps m34 == 0 (zero tilt blur)")
            let tx2 = sub.transform.m41 * 2.0
            let ty2 = sub.transform.m42 * 2.0
            assert(
                abs(tx2 - tx2.rounded()) < 1e-5 && abs(ty2 - ty2.rounded()) < 1e-5,
                "at-rest transforms snap to device pixels")
        }
        assert(abs(subs[1].transform.m41) > abs(subs[0].transform.m41), "mid plane shifts further than far plane")
        assert(abs(subs[2].transform.m41) > abs(subs[1].transform.m41), "near plane shifts further than mid plane")

        Backgrounds.applyParallax(
            in: host,
            cameraOffset: CGPoint(x: 640, y: -420),
            scale: 0.85,
            pointer: CGPoint(x: 1.0, y: 0.0),
            intensity: 1.0,
            calm: true)
        assert(subs.allSatisfy { CATransform3DIsIdentity($0.transform) }, "calm == true resets transforms to identity")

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
