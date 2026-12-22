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
    // queue only: the last wallpaper ScreenCaptureKit gave (or its cached copy, for a swatch): Glass's only source
    static var wall: CIImage?
    static let wallFile =
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("Chukki/wallpaper.jpg")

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

    /// Holds at most 1 full-screen canvas world (sized for 3 native 4K-6K Retina strata without re-baking) plus a
    /// compact 8 MB LRU ring for Settings swatches. Everything drops immediately on memory warning or Settings close.
    static let maxCacheBytes = 128 * 1024 * 1024
    private static let maxSwatchBytes = 8 * 1024 * 1024
    private static let cacheLock = NSLock()
    private static var activeWorld: (key: String, planes: [ParallaxPlane], bytes: Int)?
    private static var swatchStore: [String: (planes: [ParallaxPlane], bytes: Int)] = [:]
    private static var swatchOrder: [String] = []
    private static var swatchBytes = 0
    private static var pressureSource: DispatchSourceMemoryPressure?
    private static var ditherTileCache: CGImage?

    static var cachedBytes: Int {
        cacheLock.withLock { (activeWorld?.bytes ?? 0) + swatchBytes }
    }

    static var cachedWorldCount: Int {
        cacheLock.withLock { activeWorld == nil ? 0 : 1 }
    }

    /// Drops the cached full-screen world, swatch planes, active MetalFX plate, texture tiles, dither tile, and Core Image pools.
    static func clearCache() {
        cacheLock.withLock {
            activeWorld = nil
            swatchStore.removeAll()
            swatchOrder.removeAll()
            swatchBytes = 0
            ditherTileCache = nil
        }
        if Thread.isMainThread { worldPlanesReady = nil } else { DispatchQueue.main.async { worldPlanesReady = nil } }
        MetalWorldRenderer.shared?.clearActivePlate()
        tileLock.withLock { tiles.removeAll() }
        ci.clearCaches()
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

    /// Seamless 256×256 interleaved-gradient-noise anti-banding tile (±1.5/255 alpha-modulated) for classic
    /// `CAGradientLayer`, mesh, and Glass backdrops so 8-bit dark fades show zero concentric Mach bands on Retina.
    static func ditherTile() -> CGImage? {
        if let hit = cacheLock.withLock({ ditherTileCache }) { return hit }
        let n = 256
        guard let c = context(n, n), let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<n {
            let row = p + y * c.bytesPerRow
            for x in 0..<n {
                // Interleaved gradient noise (Jimenez) produces uniform high-frequency blue-like distribution.
                let fx = Double(x)
                let fy = Double(y)
                let ign = (52.9829189 * ((0.06711056 * fx + 0.00583715 * fy).truncatingRemainder(dividingBy: 1.0)))
                    .truncatingRemainder(dividingBy: 1.0)
                let centered = ign - 0.5
                let q = row + x * 4
                let a = UInt8(min(max(abs(centered) * 6.0, 0), 3.0).rounded())
                if centered >= 0 {
                    q[0] = a
                    q[1] = a
                    q[2] = a
                    q[3] = a
                } else {
                    q[0] = 0
                    q[1] = 0
                    q[2] = 0
                    q[3] = a
                }
            }
        }
        guard let img = c.makeImage() else { return nil }
        cacheLock.withLock { ditherTileCache = img }
        return img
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
        var lastTick = 0.0
    }

    private static let parallaxLock = NSLock()
    private static var hosts: [ObjectIdentifier: HostState] = [:]
    private static var primaryHostID: ObjectIdentifier?
    private static var spring = SpringState()
    private static var springLink: CADisplayLink?
    private static let springDriver = SpringDriver()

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
                l.minificationFilter = .trilinear
                host.addSublayer(l)
                return l
            }
        }

        for (i, plane) in planes.enumerated() {
            let l = existing[i]
            l.transform = CATransform3DIdentity
            l.frame = planeFrame(for: bounds, bleed: bleed, unitRect: plane.unitRect)
            l.contents = plane.image
            l.contentsScale = backingScale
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
        stopSpringLink()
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
            if springLink == nil {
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
    /// the primary canvas window. Automatically invalidates the display link at rest for 0.0% idle CPU & 0 wakeups/s.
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
            stopSpringLink()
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

        let needStart = parallaxLock.withLock { () -> Bool in
            spring.targetPtr = clamped
            spring.targetCam = cameraOffset
            spring.targetScale = scale
            spring.intensity = intensity
            spring.calm = false
            return springLink == nil
        }
        if needStart, view.window != nil {
            parallaxLock.withLock { spring.lastTick = CACurrentMediaTime() }
            let link = view.displayLink(target: springDriver, selector: #selector(SpringDriver.step(_:)))
            link.add(to: .main, forMode: .common)
            springLink = link
        }
    }

    static var isParallaxSpringRunning: Bool {
        parallaxLock.withLock { springLink != nil }
    }

    static func stopParallaxSpring() {
        stopSpringLink()
    }

    private static func stopSpringLink() {
        springLink?.invalidate()
        springLink = nil
    }

    private final class SpringDriver: NSObject {
        @objc func step(_ link: CADisplayLink) {
            let now = link.timestamp
            let omega: CGFloat = (2 * .pi) / 0.30  // critically damped 0.30 s response
            let (dt, targetPtr, curPtr, velPtr, targetCam, curCam, velCam, curScale, targetScale, intensity, isCalm) =
                parallaxLock.withLock {
                    let raw = spring.lastTick > 0 ? now - spring.lastTick : 1.0 / 120.0
                    spring.lastTick = now
                    return (
                        CGFloat(min(max(raw, 0.001), 0.034)),
                        spring.targetPtr, spring.curPtr, spring.velPtr,
                        spring.targetCam, spring.curCam, spring.velCam,
                        spring.curScale, spring.targetScale,
                        spring.intensity, spring.calm
                    )
                }

            func advance(_ x: CGFloat, _ v: CGFloat, _ to: CGFloat) -> (CGFloat, CGFloat) {
                let d = x - to
                let c = v + omega * d
                let e = exp(-omega * dt)
                return (to + (d + c * dt) * e, (v - omega * c * dt) * e)
            }

            if isCalm || calm || !cachedDepthEnabled || intensity <= 0.0005 {
                stopSpringLink()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                applyParallax(
                    cameraOffset: targetCam, scale: targetScale, pointer: targetPtr,
                    intensity: 0, calm: true, snapToPixels: true)
                CATransaction.commit()
                return
            }

            let (nx, nvx) = advance(curPtr.x, velPtr.x, targetPtr.x)
            let (ny, nvy) = advance(curPtr.y, velPtr.y, targetPtr.y)
            let (cx, cvx) = advance(curCam.x, velCam.x, targetCam.x)
            let (cy, cvy) = advance(curCam.y, velCam.y, targetCam.y)
            let ns = curScale + (targetScale - curScale) * min(1, omega * dt)

            let ptrErr = hypot(nx - targetPtr.x, ny - targetPtr.y)
            let ptrVel = hypot(nvx, nvy)
            let camErr = hypot(cx - targetCam.x, cy - targetCam.y)
            let settled = ptrErr < 0.0004 && ptrVel < 0.002 && camErr < 0.4 && abs(ns - targetScale) < 0.0005

            parallaxLock.withLock {
                if settled {
                    spring.curPtr = targetPtr
                    spring.velPtr = .zero
                    spring.curCam = targetCam
                    spring.velCam = .zero
                    spring.curScale = targetScale
                } else {
                    spring.curPtr = CGPoint(x: nx, y: ny)
                    spring.velPtr = CGPoint(x: nvx, y: nvy)
                    spring.curCam = CGPoint(x: cx, y: cy)
                    spring.velCam = CGPoint(x: cvx, y: cvy)
                    spring.curScale = ns
                }
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyParallax(
                cameraOffset: settled ? targetCam : CGPoint(x: cx, y: cy),
                scale: settled ? targetScale : ns,
                pointer: settled ? targetPtr : CGPoint(x: nx, y: ny),
                intensity: intensity,
                calm: false,
                snapToPixels: settled)
            CATransaction.commit()

            if settled { stopSpringLink() }
        }
    }

    // MARK: Backdrop, Native-Retina Multi-Stratum Baker & Swatches

    /// Pre-bakes the alpha-composited parallax strata (`far`, `mid`, `near`) of a procedural `.world` theme at true
    /// native Retina resolution (1 texel == 1 physical pixel, safety cap 6144 px for 6K Pro Display XDR).
    static func planes(
        _ th: Theme,
        size: CGSize,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil,
        scale: CGFloat = 1,
        swatch explicitSwatch: Bool = false
    ) -> [ParallaxPlane] {
        guard case .world(var recipe) = th.backdrop else { return [] }
        let v = min(max(variant ?? th.variant, 0), 7)
        if let lightAngle, lightAngle.isFinite {
            let rem = lightAngle.truncatingRemainder(dividingBy: 360)
            recipe.lightAngle = rem < 0 ? rem + 360 : rem
        }
        let reqW = max(24, size.width * max(scale, 1))
        let reqH = max(24, size.height * max(scale, 1))
        // No 1360p downscaling cap: render 1:1 native physical pixels up to 6K XDR ceiling.
        let maxSide: CGFloat = 6144
        let down = max(reqW, reqH) > maxSide ? maxSide / max(reqW, reqH) : 1
        let pw = max(24, Int((reqW * down).rounded()))
        let ph = max(16, Int((reqH * down).rounded()))
        let swatch = explicitSwatch || isSwatchSize(pw, ph)

        let key =
            "\(recipe.kind.rawValue)|v\(v)|a\(Int(recipe.lightAngle.rounded()))|"
            + "\(hexText(th.base)),\(hexText(recipe.tone)),\(hexText(recipe.accent))|\(pw)x\(ph)"
        if let hit = cachedPlanes(for: key, swatch: swatch) { return hit }

        let built = autoreleasepool {
            renderWorldPlanes(
                base: th.base, light: th.light, recipe: recipe, variant: v, width: pw, height: ph, swatch: swatch)
        }
        if !built.isEmpty { storePlanes(built, for: key, swatch: swatch) }
        return built
    }

    /// The picture of a bitmap theme for `size` points.
    /// - Texture: its repeatable tile at `Texture.scale`.
    /// - Mesh: `size / 4` when `scale <= 1` (compatibility invariant), `size / 2` on Retina (`scale >= 2`) with smooth
    ///   quintic falloff and zero low-res blotch grain (full-res `ditherHost` prevents 8-bit banding).
    /// - Halftone: 1 pixel per cell, integer-upscaled at Retina so Space swipes never shimmer.
    /// - Glass: wallpaper blurred at `size / 2` (1280 px capture).
    /// - World: composited native-Retina Metal strata.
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
        case .glass:
            return glass(CGSize(width: size.width / 2, height: size.height / 2), shoot: shoot)
        case .world:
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
                if th.name == "Glass" {
                    c.setFillColor(gray: 0, alpha: 0.2)
                    c.fill(all)
                }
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
        if addGrain { grain(c) }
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

    /// Glass: the desktop picture, captured at 1280 px wide, blurred at half window size (zero blockiness) and 1.35x
    /// saturated. The desktop file is never read from ~/Downloads.
    static func glass(_ size: CGSize, shoot: CGRect? = nil) -> CGImage? {
        if let r = shoot, let w = shootWall(on: r, until: DispatchTime.now() + 2) { wall = w }
        if wall == nil, let d = try? Data(contentsOf: wallFile) { wall = CIImage(data: d) }
        guard let w = wall else {
            if shoot == nil { why = "no wallpaper picture taken yet" }
            return nil
        }
        return blurred(w, size)
    }
    static func blurred(_ src: CIImage, _ size: CGSize) -> CGImage? {
        guard src.extent.width > 0, src.extent.height > 0, src.extent.width.isFinite, src.extent.height.isFinite else {
            return nil
        }
        let w = max(8, size.width.rounded())
        let h = max(8, size.height.rounded())
        let k = max(w / src.extent.width, h / src.extent.height)
        let scaled = src.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let e = scaled.extent
        let img = scaled.transformed(by: CGAffineTransform(translationX: w / 2 - e.midX, y: h / 2 - e.midY))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 24)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        return ci.createCGImage(img, from: img.extent)
    }
    static func shootWall(on r: CGRect, until end: DispatchTime) -> CIImage? {
        let gotLock = NSLock()
        var got: CGImage?
        let done = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
            let area = { (w: SCWindow) -> CGFloat in
                let i = w.frame.intersection(r)
                return i.isNull ? 0 : i.width * i.height
            }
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
            cfg.width = 1280
            cfg.height = max(8, Int(1280 * w.frame.height / w.frame.width))
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
            ) { img, _ in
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
        let img = CIImage(cgImage: captured)
        try? FileManager.default.createDirectory(
            at: wallFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? ci.jpegRepresentation(of: img, colorSpace: sRGBSpace, options: [:])?.write(
            to: wallFile, options: .atomic)
        return img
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
        if hasPlate {
            switch kind {
            case .thar:
                return [
                    StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: -0.35, opacity: 1.0, yMin: 0.0, yMax: 0.72, inverseParallax: false),
                    StratumSpec(depth: 0.42, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                ]
            case .taj:
                return [
                    StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: -0.32, opacity: 1.0, yMin: 0.0, yMax: 0.65, inverseParallax: false),
                    StratumSpec(depth: 0.36, opacity: 1.0, yMin: 0.30, yMax: 1.0, inverseParallax: false),
                ]
            case .spiti:
                return [
                    StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: -0.38, opacity: 1.0, yMin: 0.0, yMax: 0.68, inverseParallax: false),
                    StratumSpec(depth: 0.40, opacity: 1.0, yMin: 0.30, yMax: 1.0, inverseParallax: false),
                ]
            case .borealis:
                return [
                    StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: -0.36, opacity: 1.0, yMin: 0.10, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: 0.42, opacity: 1.0, yMin: 0.30, yMax: 1.0, inverseParallax: false),
                ]
            case .horizon:
                return [
                    StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: -0.34, opacity: 1.0, yMin: 0.40, yMax: 0.92, inverseParallax: false),
                    StratumSpec(depth: 0.40, opacity: 1.0, yMin: 0.0, yMax: 0.24, inverseParallax: false),
                ]
            case .citadel:
                return [
                    StratumSpec(depth: -0.92, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: -0.28, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                    StratumSpec(depth: 0.38, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                ]
            default:
                break
            }
        }
        switch kind {
        case .thar:
            return [
                StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.35, opacity: 1.0, yMin: 0.0, yMax: 0.62, inverseParallax: false),
                StratumSpec(depth: 0.42, opacity: 1.0, yMin: 0.0, yMax: 0.38, inverseParallax: false),
            ]
        case .taj:
            return [
                StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.32, opacity: 1.0, yMin: 0.0, yMax: 0.80, inverseParallax: false),
                StratumSpec(depth: 0.36, opacity: 1.0, yMin: 0.0, yMax: 0.54, inverseParallax: true),
            ]
        case .khadi:
            return [
                StratumSpec(depth: -0.80, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.18, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: 0.28, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
            ]
        case .kolar, .kintsugi:
            return [
                StratumSpec(depth: -0.85, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.20, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: 0.38, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: true),
            ]
        case .borealis:
            return [
                StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.36, opacity: 1.0, yMin: 0.0, yMax: 0.96, inverseParallax: false),
                StratumSpec(depth: 0.42, opacity: 1.0, yMin: 0.14, yMax: 0.90, inverseParallax: false),
            ]
        case .horizon:
            return [
                StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.34, opacity: 1.0, yMin: 0.0, yMax: 0.64, inverseParallax: false),
                StratumSpec(depth: 0.40, opacity: 1.0, yMin: 0.0, yMax: 0.44, inverseParallax: false),
            ]
        case .spiti:
            return [
                StratumSpec(depth: -1.0, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.38, opacity: 1.0, yMin: 0.0, yMax: 0.62, inverseParallax: false),
                StratumSpec(depth: 0.40, opacity: 1.0, yMin: 0.0, yMax: 0.36, inverseParallax: false),
            ]
        case .citadel:
            return [
                StratumSpec(depth: -0.92, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.28, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: 0.38, opacity: 1.0, yMin: 0.0, yMax: 0.48, inverseParallax: false),
            ]
        case .caustic:
            return [
                StratumSpec(depth: -0.90, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.26, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: 0.40, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: true),
            ]
        case .matcha, .limestone:
            return [
                StratumSpec(depth: -0.80, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: -0.18, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
                StratumSpec(depth: 0.28, opacity: 1.0, yMin: 0.0, yMax: 1.0, inverseParallax: false),
            ]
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
        private var activePlate: (kind: WorldKind, tex: MTLTexture, native4K: Bool)?
        private var plateInUse: [ObjectIdentifier: Int] = [:]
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

        func clearActivePlate() {
            lock.lock()
            defer { lock.unlock() }
            if let old = activePlate?.tex {
                activePlate = nil
                if (plateInUse[ObjectIdentifier(old)] ?? 0) == 0 {
                    _ = old.setPurgeableState(.empty)
                }
            }
        }

        func markActivePlateVolatile() {
            lock.lock()
            defer { lock.unlock() }
            if let cur = activePlate?.tex, (plateInUse[ObjectIdentifier(cur)] ?? 0) == 0 {
                _ = cur.setPurgeableState(.volatile)
            }
        }

        private func locatePlateURL(for kind: WorldKind) -> URL? {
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

        /// Loads the bundled HEIC master plate (for all 11 plate-backed worlds including Kintsugi; Citadel stays an
        /// analytical 3D Metal shader). Swatches decode a bounded thumbnail without MetalFX upscaling or touching
        /// `activePlate`; native 4K (>= 3840x2160) plates bypass MetalFX completely; smaller full-screen plates
        /// upscale once on GPU via Apple MetalFX Spatial Scaler to 3840x2160.
        private func plateTexture(
            for kind: WorldKind, swatch: Bool
        ) -> (tex: MTLTexture, temporary: Bool, native4K: Bool)? {
            if kind == .citadel { return nil }
            if !swatch {
                lock.lock()
                if let cached = activePlate, cached.kind == kind {
                    let prev = cached.tex.setPurgeableState(.nonVolatile)
                    if prev != .empty {
                        plateInUse[ObjectIdentifier(cached.tex), default: 0] += 1
                        lock.unlock()
                        return (cached.tex, false, cached.native4K)
                    }
                    // OS purged the volatile 4K plate while idle/off-space; drop and reload cleanly.
                    activePlate = nil
                }
                lock.unlock()
            }

            guard let url = locatePlateURL(for: kind),
                let src = CGImageSourceCreateWithURL(url as CFURL, nil)
            else { return nil }

            let decoded: (tex: MTLTexture, w: Int, h: Int)? = autoreleasepool {
                let cg: CGImage?
                if swatch {
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 640,
                    ]
                    cg =
                        CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                        ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
                } else {
                    cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
                }
                guard let cg else { return nil }
                let srcW = cg.width
                let srcH = cg.height
                guard srcW > 0, srcH > 0, let ctx = context(srcW, srcH), let dst = ctx.data else { return nil }
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
                let inDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm, width: srcW, height: srcH, mipmapped: false)
                inDesc.usage = [.shaderRead]
                inDesc.storageMode = .shared
                guard let inTex = device.makeTexture(descriptor: inDesc) else { return nil }
                inTex.replace(
                    region: MTLRegionMake2D(0, 0, srcW, srcH), mipmapLevel: 0,
                    withBytes: dst, bytesPerRow: ctx.bytesPerRow)
                return (inTex, srcW, srcH)
            }
            guard let (inTex, srcW, srcH) = decoded else { return nil }

            if swatch {
                lock.lock()
                plateInUse[ObjectIdentifier(inTex), default: 0] += 1
                lock.unlock()
                return (inTex, true, false)
            }

            var finalTex: MTLTexture = inTex
            let outW = 3840
            let outH = 2160
            let isNative4K = srcW >= outW && srcH >= outH
            if isNative4K {
                log("worlds: native 4K plate \(kind.assetID) \(srcW)x\(srcH) (MetalFX bypassed)")
            } else if MTLFXSpatialScalerDescriptor.supportsDevice(device) {
                let fxDesc = MTLFXSpatialScalerDescriptor()
                fxDesc.inputWidth = srcW
                fxDesc.inputHeight = srcH
                fxDesc.outputWidth = outW
                fxDesc.outputHeight = outH
                fxDesc.colorTextureFormat = .rgba8Unorm
                fxDesc.outputTextureFormat = .rgba8Unorm
                fxDesc.colorProcessingMode = .perceptual
                if let scaler = fxDesc.makeSpatialScaler(device: device) {
                    let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: .rgba8Unorm, width: outW, height: outH, mipmapped: false)
                    outDesc.usage = [.shaderRead, .renderTarget, scaler.outputTextureUsage]
                    outDesc.storageMode = .private
                    if let outTex = device.makeTexture(descriptor: outDesc),
                        let cb = queue.makeCommandBuffer()
                    {
                        scaler.colorTexture = inTex
                        scaler.outputTexture = outTex
                        scaler.inputContentWidth = srcW
                        scaler.inputContentHeight = srcH
                        scaler.encode(commandBuffer: cb)
                        cb.commit()
                        cb.waitUntilCompleted()
                        if cb.status == .completed {
                            finalTex = outTex
                            inTex.setPurgeableState(.empty)
                            log("worlds: MetalFX upscaled \(kind.assetID) \(srcW)x\(srcH) -> \(outW)x\(outH)")
                        } else {
                            outTex.setPurgeableState(.empty)
                            log(
                                "worlds: MetalFX upscale failed for \(kind.assetID): \(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)")"
                            )
                        }
                    }
                }
            }

            lock.lock()
            let evicted = activePlate?.tex
            activePlate = (kind, finalTex, isNative4K)
            plateInUse[ObjectIdentifier(finalTex), default: 0] += 1
            if let evicted, evicted !== finalTex, (plateInUse[ObjectIdentifier(evicted)] ?? 0) == 0 {
                _ = evicted.setPurgeableState(.empty)
            }
            lock.unlock()
            return (finalTex, false, isNative4K)
        }

        private func releasePlateUse(_ tex: MTLTexture, temporary: Bool) {
            lock.lock()
            defer { lock.unlock() }
            let key = ObjectIdentifier(tex)
            let rem = max(0, (plateInUse[key] ?? 1) - 1)
            if rem == 0 {
                plateInUse.removeValue(forKey: key)
            } else {
                plateInUse[key] = rem
            }
            let stillActive = activePlate?.tex === tex
            if rem == 0 && (temporary || !stillActive) {
                _ = tex.setPurgeableState(.empty)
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
                        "worlds: compiled hybrid MetalFX + 4K shader library in \(Int((CACurrentMediaTime() - t0) * 1000)) ms"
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
            let swatch = explicitSwatch || Backgrounds.isSwatchSize(width, height)
            let plateEntry = plateTexture(for: kind, swatch: swatch)
            let plate = plateEntry?.tex
            let effectiveSpecs = plate != nil ? Backgrounds.stratumSpecs(for: kind, hasPlate: true) : specs
            defer {
                if let plateEntry {
                    if !swatch, !Self.settingsOpen {
                        clearActivePlate()
                    }
                    releasePlateUse(plateEntry.tex, temporary: plateEntry.temporary)
                }
            }
            let kernelName = plate != nil ? "world_cinema_plate" : "world_\(kind.rawValue)"
            guard let pso = pipeline(named: kernelName) else { return [] }
            let (defBase, defTone, defAccent) = Backgrounds.defaultPalette(for: kind)
            let isNativePlate = plateEntry?.native4K ?? false
            let flagsBits: UInt32 = (isLight ? 1 : 0) | (isNativePlate ? 2 : 0)
            let pSize = plate.map { SIMD2<Float>(Float($0.width), Float($0.height)) } ?? SIMD2<Float>(1, 1)
            let wIdx = Backgrounds.worldIndex(for: kind)
            var out: [ParallaxPlane] = []
            out.reserveCapacity(effectiveSpecs.count)

            for (idx, sp) in effectiveSpecs.enumerated() {
                let sh = max(8, Int((CGFloat(height) * (sp.yMax - sp.yMin)).rounded()))
                guard
                    let img: CGImage = autoreleasepool(invoking: {
                        let desc = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: .rgba8Unorm, width: width, height: sh, mipmapped: false)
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
                            isLight: plate != nil ? flagsBits : (isLight ? 1 : 0),
                            aaSamples: aaSamples,
                            seed: seed,
                            worldIdx: wIdx)

                        enc.setComputePipelineState(pso)
                        enc.setTexture(tex, index: 0)
                        if let plate { enc.setTexture(plate, index: 1) }
                        enc.setBytes(&u, length: MemoryLayout<WorldUniforms>.stride, index: 0)
                        let tgW = min(16, pso.threadExecutionWidth)
                        let tgH = max(1, min(16, pso.maxTotalThreadsPerThreadgroup / tgW))
                        enc.dispatchThreads(
                            MTLSize(width: width, height: sh, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1))
                        enc.endEncoding()
                        cb.commit()
                        cb.waitUntilCompleted()

                        guard cb.status == .completed else {
                            log(
                                "worlds: Metal compute failed for \(kind.assetID) stratum \(idx): \(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)")"
                            )
                            tex.setPurgeableState(.empty)
                            return nil
                        }
                        guard let ctx = context(width, sh), let dst = ctx.data else {
                            tex.setPurgeableState(.empty)
                            return nil
                        }
                        // Use ctx.bytesPerRow (64-byte aligned by CoreGraphics), not width * 4, so unaligned Retina
                        // widths like 3748 px never shear diagonally across rows.
                        tex.getBytes(
                            dst, bytesPerRow: ctx.bytesPerRow,
                            from: MTLRegionMake2D(0, 0, width, sh), mipmapLevel: 0)
                        tex.setPurgeableState(.empty)
                        return ctx.makeImage()
                    })
                else { continue }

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

// MARK: - Metal Shading Language Library (12 Studio 4K Procedural Worlds)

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

    // --- Shared Math, Noise, SDF, Color & Dither Primitives ---

    inline float sat(float x) { return clamp(x, 0.0f, 1.0f); }
    inline float3 sat3(float3 x) { return clamp(x, 0.0f, 1.0f); }

    inline float hash21(float2 p) {
        p = fract(p * float2(123.34f, 456.21f));
        p += dot(p, p + 45.32f);
        return fract(p.x * p.y);
    }

    inline float2 hash22(float2 p) {
        float3 p3 = fract(float3(p.xyx) * float3(0.1031f, 0.1030f, 0.0973f));
        p3 += dot(p3, p3.yzx + 33.33f);
        return fract((p3.xx + p3.yz) * p3.zy);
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

    inline float2x2 rot2(float a) {
        float s = sin(a), c = cos(a);
        return float2x2(c, -s, s, c);
    }

    // Quintic value noise returning (value, d/dx, d/dy) for analytical normals & erosion.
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

    // Rotated multi-octave FBM eliminating axial grid alignment.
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

    // Eroded derivative-weighted FBM (Inigo Quilez mountain/rock technique).
    inline float fbmEroded(float2 p, int octaves) {
        float sum = 0.0f, amp = 0.5f, norm = 0.0f;
        float2 d = float2(0.0f);
        float2x2 m = float2x2(0.8f, -0.6f, 0.6f, 0.8f);
        for (int i = 0; i < octaves; ++i) {
            float3 n = noised(p);
            d += n.yz;
            sum += amp * n.x / (1.0f + dot(d, d) * 0.45f);
            norm += amp;
            p = m * p * 2.02f + float2(9.2f, 5.7f);
            amp *= 0.52f;
        }
        return sum / max(norm, 1e-4f);
    }

    // Ridged multifractal for sharp alpine arêtes & cleaved slate strata.
    inline float ridgedFbm(float2 p, int octaves) {
        float sum = 0.0f, amp = 0.52f, weight = 1.0f, norm = 0.0f;
        float2x2 m = float2x2(0.82f, -0.57f, 0.57f, 0.82f);
        for (int i = 0; i < octaves; ++i) {
            float n = 1.0f - abs(vnoise(p) * 2.0f - 1.0f);
            n = n * n * weight;
            weight = sat(n * 1.65f);
            sum += n * amp;
            norm += amp;
            p = m * p * 2.08f + float2(17.1f, 3.9f);
            amp *= 0.50f;
        }
        return sum / max(norm, 1e-4f);
    }

    // Voronoi returning (edgeDist F2-F1, F1, cellHash.x, cellHash.y) with true metric edge distance.
    inline float4 voronoiEdge(float2 x, float jitter) {
        float2 n = floor(x);
        float2 f = fract(x);
        float2 mr = float2(0.0f), mg = float2(0.0f);
        float2 bestCell = float2(0.0f);
        float md = 8.0f;

        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                float2 g = float2(float(i), float(j));
                float2 o = hash22(n + g) * jitter;
                float2 r = g + o - f;
                float d = dot(r, r);
                if (d < md) {
                    md = d;
                    mr = r;
                    mg = g;
                    bestCell = n + g;
                }
            }
        }

        float edge = 8.0f;
        for (int j = -2; j <= 2; ++j) {
            for (int i = -2; i <= 2; ++i) {
                float2 g = mg + float2(float(i), float(j));
                float2 o = hash22(n + g) * jitter;
                float2 r = g + o - f;
                if (dot(mr - r, mr - r) > 1e-5f) {
                    edge = min(edge, dot(0.5f * (mr + r), normalize(r - mr)));
                }
            }
        }
        float2 cid = hash22(bestCell);
        return float4(edge, sqrt(md), cid.x, cid.y);
    }

    inline float sdBox2(float2 p, float2 b) {
        float2 d = abs(p) - b;
        return length(max(d, 0.0f)) + min(max(d.x, d.y), 0.0f);
    }

    inline float sdBox3(float3 p, float3 b) {
        float3 q = abs(p) - b;
        return length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f);
    }

    inline float sdRoundBox2(float2 p, float2 b, float r) {
        return sdBox2(p, b - r) - r;
    }

    inline float smin(float a, float b, float k) {
        float h = sat(0.5f + 0.5f * (b - a) / k);
        return mix(b, a, h) - k * h * (1.0f - h);
    }

    inline float aaMask(float d, float fw) {
        return sat(0.5f - d / max(fw, 1e-5f));
    }

    // ACES filmic tone mapping + calm ambient balance: keeps broad sky/ground deep for 4.5:1 ink readability while
    // allowing fine 1-3 px specular highlights (stars, gold glints, dune rims, aurora caustic borders, portal glow) to
    // sparkle cleanly with warm-key / cool-shadow cinema grading instead of crushing them to grey.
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
        // Gentle cool shadow bias (ultramarine-indigo depth) + ACES roll-off preserving crisp specular sparkle.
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
        float x = (float(gid.x) + 0.5f + sub.x) / fullSize.x;
        float ty = (float(gid.y) + 0.5f + sub.y) / float(outSize.y);
        float y = mix(yRange.y, yRange.x, ty);
        return float2(x, y);
    }

    inline void writePixel(texture2d<float, access::write> out, uint2 gid, float3 rgb, float a, uint seed, float ditherAmp) {
        float ca = sat(a);
        float3 cr = applyDither(rgb, float2(gid), seed, ditherAmp);
        out.write(float4(cr * ca, ca), gid);
    }

    // Crisp Airy-disk starfield at exact physical Retina pixel scale (3x3 cell search avoids halo clipping).
    inline float3 starField(float2 uv, float aspect, float seedOff, float density, float brightness) {
        float3 acc = float3(0.0f);
        float2 q = float2(uv.x * aspect, uv.y);
        // Two frequency tiers: sparse bright giants + abundant faint pinpoint stars.
        for (int tier = 0; tier < 2; ++tier) {
            float scale = tier == 0 ? (density * 0.42f) : (density * 1.15f);
            float2 g = q * scale + seedOff * float2(3.17f, 7.41f) + float(tier) * 19.3f;
            float2 baseCell = floor(g);
            float2 f = fract(g);
            float threshold = tier == 0 ? 0.90f : 0.72f;
            for (int oy = -1; oy <= 1; ++oy) {
                for (int ox = -1; ox <= 1; ++ox) {
                    float2 off = float2(float(ox), float(oy));
                    float2 cell = baseCell + off;
                    float r0 = hash21(cell + float(tier) * 41.7f);
                    if (r0 <= threshold) continue;
                    float2 jitter = hash22(cell + float2(11.3f, 29.7f)) * 0.72f + 0.14f;
                    float2 d = f - (off + jitter);
                    float dist = length(d);
                    if (dist > 1.25f) continue;
                    float mag = pow(sat((r0 - threshold) / (1.0f - threshold)), tier == 0 ? 2.2f : 2.8f);
                    float coreR = tier == 0 ? 0.044f : 0.032f;
                    float core = exp(-dist * dist / (coreR * coreR));
                    float halo = exp(-dist * (tier == 0 ? 7.8f : 14.5f)) * (tier == 0 ? 0.26f : 0.075f);
                    float spike = 0.0f;
                    if (tier == 0 && mag > 0.55f) {
                        float sx = exp(-abs(d.y) * 52.0f) * exp(-abs(d.x) * 5.2f);
                        float sy = exp(-abs(d.x) * 52.0f) * exp(-abs(d.y) * 5.2f);
                        spike = (sx + sy) * (mag - 0.55f) * 0.92f;
                    }
                    float temp = hash21(cell + float2(5.1f, 93.2f));
                    float3 tint = mix(float3(0.76f, 0.86f, 1.0f), float3(1.0f, 0.92f, 0.80f), temp);
                    acc += tint * (core + halo + spike) * (0.20f + 1.35f * mag) * brightness;
                }
            }
        }
        return acc;
    }

    // =========================================================================
    // 1. THAR — Blue-hour golden-obsidian barchan desert dune sea
    // =========================================================================

    inline float tharRidge(float x, float phase, float amp, float freq, float skew) {
        float p = x * freq + phase;
        // C-infinity asymmetric skewed dune curve eliminates vertical cusp-jump stripes.
        float w1 = 0.54f * sin(p + 0.38f * sin(p - skew));
        float w2 = 0.24f * sin(p * 1.93f + skew + 0.28f * sin(p * 1.93f - 0.6f));
        float w3 = 0.14f * (vnoise(float2(p * 1.85f, phase * 4.3f)) - 0.5f);
        return amp * (w1 + w2 + w3);
    }

    inline float4 evalTharStratum1(float2 uv, float aspect, float vf, float sunX, float hy, float sunDir, float pxW, float3 base, float3 warmMid, float3 gold) {
        float3 col = float3(0.0f);
        float alpha = 0.0f;
        for (int layer = 0; layer < 2; ++layer) {
            float lf = float(layer);
            float ph = vf * (1.73f + lf * 0.91f) + lf * 2.15f;
            float freq = layer == 0 ? 1.45f : 1.85f;
            float amp = layer == 0 ? 0.072f : 0.088f;
            float baseH = layer == 0 ? (hy - 0.08f) : (hy - 0.18f);
            float eps = 0.002f;
            float r0 = baseH + tharRidge(uv.x * aspect, ph, amp, freq, 1.3f + lf);
            float rx = baseH + tharRidge(uv.x * aspect + eps, ph, amp, freq, 1.3f + lf);
            float slope = (rx - r0) / eps;
            float cov = aaMask(uv.y - r0, pxW * 1.05f);
            if (cov > 0.0f) {
                float depth = sat((r0 - uv.y) / max(r0, 0.05f));
                // Curved diagonal slip-face terminator sweeps smoothly across the dune flank.
                float sway = (fbm(float2(uv.x * aspect * 2.2f + ph, uv.y * 3.8f), 3) - 0.5f) * 0.16f;
                float faceX = slope * sunDir * 2.15f + (uv.x - sunX) * sunDir * 0.65f;
                float slip = smoothstep(-0.18f, 0.28f, faceX - depth * 0.55f + sway);
                float sunProx = exp(-pow((uv.x - sunX) * 1.85f, 2.0f));
                float ripCoord = (uv.y - r0) * 235.0f + sin(uv.x * aspect * 11.5f + ph) * 1.6f
                    + fbm(uv * float2(14.0f, 28.0f), 3) * 3.4f;
                float ripple = sin(ripCoord) * smoothstep(0.02f, 0.22f, depth) * (1.0f - depth * 0.45f);
                // Warm-key vs cool twilight-violet slip-face shadow (Disney golden-hour palette)
                float3 shadowSide = mix(base * 0.52f, float3(0.045f, 0.032f, 0.072f), 0.68f);
                float3 litSide = mix(warmMid * 1.48f, gold * 0.94f, 0.26f + 0.38f * sunProx);
                float3 sand = mix(shadowSide, litSide, slip * (0.36f + 0.64f * exp(-depth * 1.85f)));
                // Warm terracotta subsurface scattering glow right beneath sunlit dune crest
                float sss = exp(-depth * 10.5f) * slip * sunProx;
                sand += float3(0.58f, 0.24f, 0.09f) * sss * 0.42f;
                sand += gold * ripple * slip * 0.036f;
                // Razor wind-swept sunlit gold rim highlight along crest
                float rim = exp(-abs(uv.y - r0) * (layer == 0 ? 540.0f : 440.0f)) * (0.35f + 0.65f * sunProx)
                    * (0.38f + 0.62f * slip);
                sand += mix(gold, float3(1.0f, 0.91f, 0.72f), 0.45f) * rim * (layer == 0 ? 0.80f : 1.08f);
                // Aerial perspective dusk haze at ridge trough
                sand = mix(sand, mix(warmMid * 1.1f, gold * 0.65f, 0.26f), exp(-depth * 4.8f) * (layer == 0 ? 0.26f : 0.09f));
                col = mix(col, sand, cov);
                alpha = max(alpha, cov);
            }
        }
        return float4(col, alpha);
    }

    kernel void world_thar(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float sunX = clamp(0.5f + 0.34f * u.lightDir.x + (hash21(float2(vf, 1.3f)) - 0.5f) * 0.12f, 0.14f, 0.86f);
        float hy = 0.46f + (hash21(float2(vf, 4.7f)) - 0.5f) * 0.04f;
        float sunDir = u.lightDir.x >= 0.0f ? 1.0f : -1.0f;

        float3 base = u.baseColor.rgb;
        float3 warmMid = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 gold = u.accentColor.rgb;
        float3 duskIndigo = float3(0.045f, 0.058f, 0.135f);
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);

        if (u.stratum == 0u) {
            float skyT = sat((uv.y - hy) / max(1.0f - hy, 0.01f));
            float3 col = mix(mix(warmMid * 1.35f, gold * 0.42f, 0.28f), mix(base, duskIndigo, 0.72f), pow(skyT, 0.68f));
            float2 sd = float2((uv.x - sunX) * aspect, (uv.y - hy) * 1.55f);
            float mie = exp(-dot(sd, sd) * 3.4f);
            float sunDisk = exp(-dot(sd, sd) * 95.0f);
            float horizonGlow = exp(-abs(uv.y - hy) * 6.8f) * exp(-abs(uv.x - sunX) * 1.35f);
            col += gold * (mie * 0.36f + horizonGlow * 0.26f);
            col += float3(1.0f, 0.86f, 0.62f) * sunDisk * 0.65f;
            // Backlit high-altitude golden dusk cloud wisps
            float wisps = fbm(float2(uv.x * aspect * 2.1f + vf * 1.7f, (uv.y - hy) * 10.5f), 5);
            col += mix(gold, float3(0.95f, 0.56f, 0.38f), 0.35f) * smoothstep(0.54f, 0.82f, wisps)
                * exp(-abs(uv.y - (hy + 0.10f)) * 8.5f) * 0.11f;
            col += starField(uv, aspect, vf + 2.0f, 40.0f, smoothstep(0.56f, 0.95f, uv.y) * 0.62f);

            float farY = hy - 0.015f + tharRidge(uv.x * aspect, vf * 1.37f + 0.4f, 0.044f, 1.05f, 0.8f);
            float farCov = aaMask(uv.y - farY, pxW * 1.3f);
            if (farCov > 0.0f) {
                float dDist = sat((farY - uv.y) / 0.14f);
                float3 farCol = mix(mix(warmMid, gold, 0.28f), mix(base, duskIndigo, 0.3f), dDist * 0.7f);
                col = mix(col, farCol, farCov);
            }
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.005f);
            return;
        }

        if (u.stratum == 1u) {
            uint nS = u.aaSamples >= 4u ? 4u : 1u;
            float3 premul = float3(0.0f);
            float alphaSum = 0.0f;
            for (uint s = 0u; s < nS; ++s) {
                float2 suv = getUV(gid, outSize, u.fullSize, u.yRange, rgssOffset(s, nS));
                float4 samp = evalTharStratum1(suv, aspect, vf, sunX, hy, sunDir, pxW, base, warmMid, gold);
                premul += samp.rgb * samp.a;
                alphaSum += samp.a;
            }
            float a = alphaSum / float(nS);
            float3 rgb = a > 1e-4f ? (premul / alphaSum) : float3(0.0f);
            writePixel(out, gid, guardLuminance(rgb, false), a, u.seed ^ 31u, 0.004f);
            return;
        }

        // Near foreground dune crest with crisp sunlit sand ripples & drifting golden motes
        float phN = vf * 2.41f + 4.3f;
        float rN = 0.165f + (hash21(float2(vf, 9.1f)) - 0.5f) * 0.04f + tharRidge(uv.x * aspect, phN, 0.068f, 1.48f, 2.2f);
        float rxN = 0.165f + (hash21(float2(vf, 9.1f)) - 0.5f) * 0.04f + tharRidge(uv.x * aspect + 0.002f, phN, 0.068f, 1.48f, 2.2f);
        float slopeN = (rxN - rN) / 0.002f;
        float covN = aaMask(uv.y - rN, pxW * 1.1f);
        float dust = exp(-pow((uv.y - (rN + 0.025f)) * 11.5f, 2.0f))
            * fbm(float2(uv.x * aspect * 3.0f + vf, uv.y * 8.0f), 4) * 0.22f;
        float3 col = gold * dust * 0.85f;
        float alpha = dust * 0.75f;
        // Fine backlit sand motes swept right off the windward crest
        float mote = pow(sat(vnoise(float2(uv.x * aspect * 135.0f + vf * 7.0f, uv.y * 175.0f))), 16.0f)
            * exp(-pow((uv.y - (rN + 0.015f)) * 22.0f, 2.0f)) * 0.85f;
        col += float3(1.0f, 0.88f, 0.62f) * mote;
        alpha = max(alpha, mote * 0.65f);
        if (covN > 0.0f) {
            float depth = sat((rN - uv.y) / max(rN, 0.05f));
            float swayN = (fbm(float2(uv.x * aspect * 2.5f + phN, uv.y * 4.2f), 3) - 0.5f) * 0.14f;
            float lit = smoothstep(-0.20f, 0.28f, slopeN * sunDir * 2.15f + (uv.x - sunX) * sunDir * 0.6f - depth * 0.5f + swayN);
            float sunProx = exp(-pow((uv.x - sunX) * 1.85f, 2.0f));
            float rip = sin((uv.y - rN) * 255.0f + fbm(uv * float2(16.0f, 28.0f), 3) * 3.6f);
            float3 fg = mix(float3(0.025f, 0.018f, 0.036f), mix(warmMid * 1.28f, gold * 0.58f, 0.34f),
                            lit * (0.30f + 0.70f * sunProx) * exp(-depth * 2.0f));
            fg += gold * rip * lit * 0.038f * (1.0f - depth * 0.5f);
            float rim = exp(-abs(uv.y - rN) * 440.0f) * (0.35f + 0.65f * sunProx) * (0.4f + 0.6f * lit);
            fg += mix(gold, float3(1.0f, 0.92f, 0.72f), 0.5f) * rim * 1.15f;
            col = mix(col, fg, covN);
            alpha = max(alpha, covN);
        }
        writePixel(out, gid, guardLuminance(col, false), alpha, u.seed ^ 71u, 0.004f);
    }

    // =========================================================================
    // 2. MEHTAB — Taj Mahal across the misty Yamuna at saffron-indigo dawn
    // =========================================================================

    // Continuous Euclidean 2D SDF of the Taj Mahal elevation (cx = 0, base y = 0) — zero horizontal clip seams.
    inline float sdOnionDome(float2 p, float radius, float stretch) {
        float2 q = float2(abs(p.x), p.y);
        // Intersection of two smooth circles produces an authentic pointed Mughal ogee profile without discontinuities.
        float shift = radius * 0.34f;
        float d = length(q - float2(-shift, 0.0f)) - (radius + shift);
        // Softly blend flat drum seating at bottom
        float baseCut = -(q.y + radius * 0.36f * stretch);
        return max(d, baseCut);
    }

    inline float sdTaj(float2 p, float mirrorSpread) {
        float d = 10.0f;
        // Broad riverfront plinth (chabutra) & marble terrace step
        d = min(d, sdBox2(p - float2(0.0f, 0.011f), float2(0.320f, 0.013f)));
        d = min(d, sdBox2(p - float2(0.0f, 0.025f), float2(0.140f, 0.004f)));
        // Main chamfered tomb facade
        d = min(d, sdBox2(p - float2(0.0f, 0.070f), float2(0.122f, 0.046f)));
        // Central tall pishtaq portal rising proud above side wings
        d = min(d, sdBox2(p - float2(0.0f, 0.090f), float2(0.046f, 0.068f)));
        // Drum neck beneath the great double dome
        d = min(d, sdBox2(p - float2(0.0f, 0.149f), float2(0.050f, 0.022f)));
        // Continuous bulbous Mughal onion dome unioned cleanly onto the drum
        float dome = sdOnionDome(p - float2(0.0f, 0.194f), 0.066f, 1.0f);
        d = smin(d, dome, 0.008f);
        // Inverted lotus crown cap & delicate kalasha finial spire with 3 stacked brass spheres
        float spireX = abs(p.x);
        float spire = max(spireX - (0.0024f * (1.0f - sat((p.y - 0.258f) / 0.052f)) + 0.0007f),
                          max(0.256f - p.y, p.y - 0.312f));
        float b1 = length(float2(p.x, p.y - 0.268f)) - 0.0062f;
        float b2 = length(float2(p.x, p.y - 0.281f)) - 0.0045f;
        float b3 = length(float2(p.x, p.y - 0.292f)) - 0.0031f;
        d = min(d, min(min(spire, b1), min(b2, b3)));

        // Twin flanking octagonal chattris with airy carved pillar cutouts
        for (int side = -1; side <= 1; side += 2) {
            float2 cp = p - float2(float(side) * 0.080f, 0.116f);
            float pavilion = sdBox2(cp - float2(0.0f, 0.015f), float2(0.020f, 0.015f));
            float slitL = sdBox2(cp - float2(-0.008f, 0.013f), float2(0.004f, 0.010f));
            float slitR = sdBox2(cp - float2(0.008f, 0.013f), float2(0.004f, 0.010f));
            pavilion = max(pavilion, -min(slitL, slitR));
            d = min(d, pavilion);
            float cd = sdOnionDome(cp - float2(0.0f, 0.039f), 0.021f, 0.85f);
            d = min(d, cd);
            d = min(d, max(abs(cp.x) - 0.0011f, max(0.056f - cp.y, cp.y - 0.072f)));
        }

        // Four slender tapering minarets with 3 projecting balconies and chattri crowns
        float mxOuter = 0.285f + mirrorSpread;
        float mxInner = 0.212f + mirrorSpread * 0.55f;
        float mXs[4] = { -mxOuter, mxOuter, -mxInner, mxInner };
        float mHs[4] = { 0.198f, 0.198f, 0.150f, 0.150f };
        for (int i = 0; i < 4; ++i) {
            float2 mp = p - float2(mXs[i], 0.022f);
            float mh = mHs[i];
            float baseW = i < 2 ? 0.0110f : 0.0076f;
            float topW = i < 2 ? 0.0052f : 0.0038f;
            float u = sat(mp.y / mh);
            float halfW = mix(baseW, topW, u);
            float shaft = max(abs(mp.x) - halfW, max(-mp.y, mp.y - mh));
            for (int b = 1; b <= 3; ++b) {
                float by = mh * (float(b) * 0.27f);
                shaft = min(shaft, sdBox2(mp - float2(0.0f, by), float2(halfW + 0.0038f, 0.0022f)));
            }
            shaft = min(shaft, sdOnionDome(mp - float2(0.0f, mh + 0.006f), topW * 1.45f, 0.8f));
            shaft = min(shaft, max(abs(mp.x) - 0.0011f, max(mh - mp.y, mp.y - (mh + 0.022f))));
            d = min(d, shaft);
        }

        // Lush grounded Mughal garden canopy silhouettes framing the plinth flush at y = 0
        for (int side = -1; side <= 1; side += 2) {
            for (int k = 0; k < 4; ++k) {
                float fk = float(k);
                float gx = float(side) * (0.342f + fk * 0.032f);
                float ry = (0.032f - fk * 0.0045f) * (k == 1 ? 1.12f : 1.0f);
                float rx = ry * 0.62f;
                float2 gp = (p - float2(gx, ry * 0.68f)) / float2(rx, ry);
                float bush = (length(gp) - 1.0f) * min(rx, ry);
                float baseLock = max(bush, -p.y);
                d = smin(d, baseLock, 0.004f);
            }
        }
        return d;
    }

    inline float tajIwanMask(float2 p) {
        float2 ap = p - float2(0.0f, 0.026f);
        float archW = 0.028f * (1.0f - pow(sat((ap.y - 0.040f) / 0.056f), 1.65f));
        float main = (abs(ap.x) < archW && ap.y > 0.0f && ap.y < 0.098f) ? 1.0f : 0.0f;
        // Twin side arched niches
        float sides = 0.0f;
        for (int s = -1; s <= 1; s += 2) {
            for (int row = 0; row < 2; ++row) {
                float2 sp = p - float2(float(s) * 0.079f, 0.028f + float(row) * 0.036f);
                float sw = 0.015f * (1.0f - pow(sat((sp.y - 0.012f) / 0.016f), 1.6f));
                if (abs(sp.x) < sw && sp.y > 0.0f && sp.y < 0.028f) sides = 1.0f;
            }
        }
        return max(main, sides);
    }

    inline float4 evalMehtabStratum1(
        float2 uv, float aspect, float vf, float hy, float cx, float sunX, float spread, float pxW,
        float2 lightDir, float3 base, float3 slate, float3 saffron, float3 marbleLit, float3 marbleShadow)
    {
        float3 col = float3(0.0f);
        float alpha = 0.0f;
        if (uv.y >= hy) {
            float2 mp = float2((uv.x - cx) * aspect * 0.92f, (uv.y - hy) * 1.02f);
            float d = sdTaj(mp, spread);
            float cov = aaMask(d, pxW * 0.92f);
            if (cov > 0.0f) {
                float eps = 0.0025f;
                float gx = sdTaj(mp + float2(eps, 0.0f), spread) - d;
                float rim = sat(0.5f + gx * lightDir.x * 185.0f);
                // Smooth spherical normal over the central onion dome removes the ogee X-seam.
                float domeZone = smoothstep(0.145f, 0.172f, mp.y) * smoothstep(0.268f, 0.242f, mp.y)
                    * smoothstep(0.088f, 0.052f, abs(mp.x));
                float sphereRim = sat(0.5f + clamp(mp.x / 0.068f, -1.0f, 1.0f) * lightDir.x * 0.62f);
                rim = mix(rim, sphereRim, domeZone);
                float iwan = tajIwanMask(mp);
                float3 marble = mix(marbleShadow, marbleLit * 0.62f, rim * 0.78f + 0.14f);
                marble = mix(marble, mix(base * 0.7f, saffron * 0.16f, 0.35f), iwan * 0.68f);
                // Warm sunrise specular kiss on sun-facing dome curvature
                float domeRim = exp(-abs(d) * 520.0f) * mix(sat(gx * lightDir.x * 260.0f + 0.3f), sphereRim, domeZone);
                marble += mix(saffron, float3(1.0f, 0.92f, 0.80f), 0.45f) * domeRim * 0.58f;
                // Shade flanking garden canopy as dark twilight cypress foliage instead of white marble.
                float gardenMask = smoothstep(0.318f, 0.332f, abs(mp.x)) * smoothstep(0.068f, 0.042f, mp.y);
                float3 foliage = mix(base * 0.42f, float3(0.08f, 0.14f, 0.13f), 0.55f + 0.25f * rim);
                marble = mix(marble, foliage, gardenMask);
                // Exponential golden-rose morning mist softening the plinth into the Yamuna
                float mist = exp(-(uv.y - hy) * 14.0f) * 0.48f;
                marble = mix(marble, mix(slate, saffron, 0.32f), mist);
                col = marble;
                alpha = cov * (1.0f - mist * 0.28f);
            }
            if (d > 0.0f && d < 0.032f) {
                float halo = exp(-d * 95.0f) * exp(-pow((uv.x - sunX) * 2.0f, 2.0f)) * 0.26f;
                col += mix(saffron, float3(1.0f, 0.86f, 0.70f), 0.3f) * halo;
                alpha = max(alpha, halo * 0.85f);
            }
        } else {
            float depth = sat((hy - uv.y) / max(hy, 0.01f));
            float persp = 1.0f / (depth + 0.095f);
            float rip1 = sin(persp * 24.0f + fbm(float2(uv.x * 13.0f, persp * 2.6f + vf), 3) * 4.5f);
            float rip2 = sin(persp * 54.0f - uv.x * 20.0f + vf * 1.7f) * 0.45f;
            float wave = (rip1 + rip2) * 0.0085f * (0.28f + depth * 0.95f);

            float2 rmp = float2((uv.x - cx + wave * 1.4f) * aspect * 0.92f, (hy - uv.y) * 1.05f);
            float rd = sdTaj(rmp, spread);
            float refCov = aaMask(rd, pxW * (1.4f + depth * 4.5f));
            float fresnel = pow(1.0f - depth, 1.45f);
            float3 water = mix(base * 0.72f, mix(slate, saffron * 0.38f, fresnel * 0.42f), fresnel);
            if (refCov > 0.0f) {
                float3 refTone = mix(marbleShadow * 0.78f, mix(saffron, marbleLit, 0.35f) * 0.56f, 0.34f + 0.40f * fresnel);
                water = mix(water, refTone, refCov * (0.58f - depth * 0.26f));
            }
            water += mix(saffron, float3(1.0f, 0.88f, 0.68f), 0.3f) * sat(rip1 * 0.5f + 0.18f) * 0.075f
                * exp(-pow((uv.x - sunX) * 2.1f, 2.0f)) * (0.35f + 0.65f * fresnel);
            water *= (1.0f - 0.18f * sat(-rip1));
            col = water;
            alpha = 1.0f;
        }
        return float4(col, alpha);
    }

    kernel void world_taj(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float hy = 0.44f + (hash21(float2(vf, 2.1f)) - 0.5f) * 0.03f;
        float cx = 0.50f + (hash21(float2(vf, 7.9f)) - 0.5f) * 0.10f;
        float sunX = clamp(0.50f + 0.28f * u.lightDir.x, 0.18f, 0.82f);
        float spread = (hash21(float2(vf, 12.3f)) - 0.5f) * 0.02f;

        float3 base = u.baseColor.rgb;
        float3 slate = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 saffron = u.accentColor.rgb;
        float3 marbleLit = mix(float3(0.96f, 0.91f, 0.85f), saffron, 0.28f);
        float3 marbleShadow = mix(slate, float3(0.24f, 0.30f, 0.42f), 0.48f);
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);

        if (u.stratum == 0u) {
            float distH = abs(uv.y - hy);
            float upper = step(hy, uv.y);
            float gradT = sat(distH / (upper > 0.5f ? (1.0f - hy) : hy));
            float3 col = mix(mix(slate * 1.2f, saffron * 0.55f, 0.30f), base, pow(gradT, 0.68f));
            float glowX = exp(-pow((uv.x - sunX) * 1.4f, 2.0f));
            col += mix(saffron, float3(0.95f, 0.58f, 0.48f), 0.28f)
                * exp(-distH * (upper > 0.5f ? 4.8f : 6.0f)) * (0.20f + 0.34f * glowX);
            float cloud = fbm(float2(uv.x * aspect * 1.85f + vf * 2.3f, (uv.y - hy) * 11.5f), 5);
            col += mix(saffron, float3(0.92f, 0.78f, 0.82f), 0.40f) * smoothstep(0.53f, 0.84f, cloud)
                * exp(-abs(uv.y - (hy + 0.14f)) * 7.8f) * 0.105f * upper;
            col += starField(uv, aspect, vf + 5.0f, 36.0f, smoothstep(0.66f, 0.98f, uv.y) * 0.52f);
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.005f);
            return;
        }

        if (u.stratum == 1u) {
            uint nS = u.aaSamples >= 4u ? 4u : 1u;
            float3 premul = float3(0.0f);
            float alphaSum = 0.0f;
            for (uint s = 0u; s < nS; ++s) {
                float2 suv = getUV(gid, outSize, u.fullSize, u.yRange, rgssOffset(s, nS));
                float4 samp = evalMehtabStratum1(
                    suv, aspect, vf, hy, cx, sunX, spread, pxW, u.lightDir, base, slate, saffron, marbleLit, marbleShadow);
                premul += samp.rgb * samp.a;
                alphaSum += samp.a;
            }
            float a = alphaSum / float(nS);
            float3 rgb = a > 1e-4f ? (premul / alphaSum) : float3(0.0f);
            writePixel(out, gid, guardLuminance(rgb, false), a, u.seed ^ 47u, 0.004f);
            return;
        }

        float mistY = exp(-pow((uv.y - hy) * 13.0f, 2.0f));
        float mistN = fbm(float2(uv.x * aspect * 2.4f + vf * 1.9f, uv.y * 7.5f), 5);
        float mAlpha = mistY * smoothstep(0.30f, 0.80f, mistN) * 0.28f;
        float3 col = mix(slate, saffron, 0.30f) * 1.25f;
        float alpha = mAlpha;
        if (uv.y < hy) {
            float depth = sat((hy - uv.y) / max(hy, 0.01f));
            float speck = pow(sat(vnoise(float2(uv.x * aspect * 220.0f + vf * 5.0f, uv.y * 420.0f))), 18.0f);
            float sunMask = exp(-pow((uv.x - sunX) * 2.5f, 2.0f)) * (1.0f - depth * 0.40f);
            float gl = speck * sunMask * 1.15f;
            col = mix(col, mix(saffron, float3(1.0f, 0.93f, 0.76f), 0.60f), sat(gl * 3.0f));
            alpha = max(alpha, gl * 0.72f);
        }
        writePixel(out, gid, guardLuminance(col, false), alpha, u.seed ^ 89u, 0.003f);
    }

    // =========================================================================
    // 3. KHADI — Macro-photographic hand-spun indigo cotton loom weave
    // =========================================================================

    kernel void world_khadi(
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
        float3 indigo = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 yarnTint = u.accentColor.rgb;

        if (u.stratum == 0u) {
            // Deep hand-dyed indigo vat wash with gentle studio falloff
            float dye = fbm(float2(uv.x * aspect * 3.2f + vf * 2.7f, uv.y * 3.2f), 5);
            float2 lPos = float2(0.5f + 0.34f * u.lightDir.x, 0.5f + 0.34f * u.lightDir.y);
            float key = exp(-dot((uv - lPos) * float2(1.0f, 1.1f), (uv - lPos) * float2(1.0f, 1.1f)) * 1.4f);
            float3 col = mix(base, indigo, 0.45f + 0.45f * key) * (0.85f + 0.30f * dye);
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.0045f);
            return;
        }

        if (u.stratum == 1u) {
            // True physical-pixel woven loom shader (subtle 7 px warp/weft pitch, 3D cylindrical yarn normals & twist)
            float pitchPx = mix(6.5f, 9.5f, float(u.variant % 4u) / 3.0f);
            float2 tc = float2(uv.x * u.fullSize.x, uv.y * u.fullSize.y) / pitchPx;
            float2 cell = floor(tc);
            float2 f = fract(tc) - 0.5f;  // [-0.5, 0.5]

            // Organic hand-spun slub thickness along warp & weft yarns
            float warpSlub = 0.34f + 0.075f * sin(tc.y * 0.42f + hash21(float2(cell.x, vf)) * 6.283f);
            float weftSlub = 0.34f + 0.075f * sin(tc.x * 0.42f + hash21(float2(vf, cell.y)) * 6.283f);

            bool warpOver = (int(cell.x) + int(cell.y) + int(u.variant)) % 2 == 0;
            float uAxis = warpOver ? (f.x / max(warpSlub, 0.1f)) : (f.y / max(weftSlub, 0.1f));
            float sAxis = warpOver ? f.y : f.x;
            float dist = abs(uAxis);
            float edge = sat(1.0f - (dist - 0.78f) * 3.8f);
            if (edge <= 0.001f) {
                writePixel(out, gid, base * 0.4f, 0.52f, u.seed, 0.003f);
                return;
            }
            float z = sqrt(max(0.0f, 1.0f - min(uAxis * uAxis, 1.0f)));
            // 3D yarn crown curvature along crossing axis + woven ambient occlusion at tuck
            float crown = cos(sAxis * 3.14159f * 0.85f);
            float ao = 0.52f + 0.48f * sat(crown);
            // Fine twisted multi-ply cotton fibril grooves
            float twist = 0.5f + 0.5f * sin((warpOver ? tc.y : tc.x) * 18.0f + uAxis * 5.2f);
            float3 n = warpOver ? normalize(float3(uAxis * 0.85f, -sAxis * 0.35f, z))
                                : normalize(float3(-sAxis * 0.35f, uAxis * 0.85f, z));
            float3 L = normalize(float3(u.lightDir.x, u.lightDir.y, 0.72f));
            float ndl = sat(dot(n, L));
            float yarnVar = 0.80f + 0.35f * hash21(warpOver ? float2(cell.x, vf + 1.0f) : float2(vf + 2.0f, cell.y));
            float3 yarnCol = mix(indigo, yarnTint, (0.07f + 0.16f * ndl + 0.04f * twist) * yarnVar) * ao;
            writePixel(out, gid, guardLuminance(yarnCol, false), edge * 0.62f, u.seed ^ 19u, 0.003f);
            return;
        }

        // Near: raking studio key-light sheen + quiet gallery corner vignette
        float2 lPos = float2(0.5f + 0.44f * u.lightDir.x, 0.5f + 0.42f * u.lightDir.y);
        float sheen = exp(-dot((uv - lPos) * float2(1.05f, 1.15f), (uv - lPos) * float2(1.05f, 1.15f)) * 1.95f);
        float vig = smoothstep(0.28f, 0.82f, length((uv - 0.5f) * float2(1.15f, 1.0f)));
        float3 col = mix(base * 0.25f, yarnTint * 0.72f, sheen / max(sheen + vig * 0.55f, 1e-4f));
        float alpha = sat(sheen * u.accentAlpha * 0.68f + vig * 0.26f);
        writePixel(out, gid, col, alpha, u.seed ^ 61u, 0.002f);
    }

    // =========================================================================
    // 4. KOLAR — Cleaved black hornblende slate & 24K specular gold ore veins
    // =========================================================================

    inline float kolarHeight(float2 p, float dip) {
        float2 q = float2(p.x * 0.9f + p.y * dip, p.y * 1.4f - p.x * dip * 0.65f);
        float2 warp = float2(fbm(q * 1.15f + 3.1f, 4), fbm(q * 1.15f + float2(5.2f, 1.3f), 4));
        float h = ridgedFbm(q * 2.1f + warp * 0.72f, 6);
        float micro = fbm(q * 14.0f, 3) * 0.09f;
        return h * 0.85f + micro;
    }

    inline float kolarVeinSDF(float2 q, float vf, float scale) {
        // Gradient-normalized Euclidean distance to the zero contour keeps gold veins razor-sharp with zero puddles.
        float2 w = float2(fbm(q * 1.12f + vf * 1.7f, 4), fbm(q * 1.12f + vf * 2.9f + 4.1f, 4));
        float2 p = q * scale + w * 0.92f;
        float f0 = fbm(p, 5) - 0.5f;
        float eps = 0.012f;
        float fx = fbm(p + float2(eps, 0.0f), 5) - 0.5f;
        float fy = fbm(p + float2(0.0f, eps), 5) - 0.5f;
        float g = max(length(float2(fx - f0, fy - f0)) / eps, 0.14f);
        return abs(f0) / g;
    }

    inline float kolarVeinMask(float2 p, float dip, float vf) {
        float2 q = float2(p.x * 1.1f + p.y * dip * 1.2f, p.y * 2.0f - p.x * dip * 0.78f);
        float d1 = kolarVeinSDF(q, vf, 1.75f);
        float w1 = 0.0065f + 0.0125f * pow(sat(vnoise(q * 3.1f + vf)), 2.2f);
        float primary = smoothstep(w1, w1 * 0.18f, d1);
        float d2 = kolarVeinSDF(q + float2(5.7f, 2.3f), vf + 3.1f, 3.65f);
        float w2 = 0.0048f + 0.0055f * vnoise(q * 6.2f + 1.4f);
        float branch = smoothstep(w2, w2 * 0.16f, d2) * smoothstep(0.18f, 0.015f, d1) * 0.82f;
        return sat(max(primary, branch));
    }

    kernel void world_kolar(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float dip = (u.variant % 2u == 0u ? 1.0f : -1.0f) * (0.42f + float(u.variant % 3u) * 0.08f);
        float2 p = float2(uv.x * aspect, uv.y) + float2(vf * 2.31f, vf * 1.19f);

        float3 base = u.baseColor.rgb;
        float3 slate = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 gold = u.accentColor.rgb;
        float3 L = normalize(float3(u.lightDir.x, u.lightDir.y, 0.65f));

        if (u.stratum == 0u) {
            // Sheared 3D normal-mapped black hornblende slate
            float eps = 0.0025f;
            float h0 = kolarHeight(p, dip);
            float hx = kolarHeight(p + float2(eps, 0.0f), dip);
            float hy = kolarHeight(p + float2(0.0f, eps), dip);
            float3 N = normalize(float3((h0 - hx) * 14.0f, (h0 - hy) * 14.0f, 1.0f));
            float ndl = sat(dot(N, L));
            float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
            float spec = pow(sat(dot(N, H)), 18.0f);
            float3 rock = mix(base * 0.72f, slate * 1.15f, h0 * 0.65f + ndl * 0.45f) + float3(0.14f, 0.16f, 0.20f) * spec * 0.25f;
            writePixel(out, gid, guardLuminance(rock, false), 1.0f, u.seed, 0.0045f);
            return;
        }

        if (u.stratum == 1u) {
            // Recessed quartz-gold ore veins seated inside dark rock fissures
            float vm = kolarVeinMask(p, dip, vf);
            float halo = kolarVeinMask(p * 0.996f, dip, vf);
            float fissure = smoothstep(0.05f, 0.45f, max(vm, halo)) * (1.0f - vm);
            float eps = 0.002f;
            float gx = kolarVeinMask(p + float2(eps, 0.0f), dip, vf) - vm;
            float gy = kolarVeinMask(p + float2(0.0f, eps), dip, vf) - vm;
            float3 N = normalize(float3(-gx * 22.0f, -gy * 22.0f, 1.0f));
            float lit = 0.45f + 0.55f * sat(dot(N, L));
            float3 goldBody = mix(gold * 0.55f, mix(gold, float3(1.0f, 0.92f, 0.68f), 0.32f), lit);
            float3 col = mix(float3(0.01f, 0.01f, 0.012f), goldBody, vm);
            float alpha = sat(max(fissure * 0.55f, vm * 0.88f));
            writePixel(out, gid, guardLuminance(col, false), alpha, u.seed ^ 37u, 0.003f);
            return;
        }

        // Near (inverse parallax): crisp GGX micro-crystalline 24K gold glints
        float vm = kolarVeinMask(p, dip, vf);
        float micro = pow(sat(vnoise(p * 95.0f + vf * 7.0f)), 9.0f);
        float gl = vm * (0.35f + 0.65f * micro) * sat(dot(normalize(float3(u.lightDir, 0.5f)), float3(0.0f, 0.0f, 1.0f)));
        float3 glint = mix(gold, float3(1.0f, 0.95f, 0.80f), 0.60f);
        writePixel(out, gid, glint, sat(gl * 0.72f), u.seed ^ 93u, 0.002f);
    }

    // =========================================================================
    // 5. KINTSUGI — Glossy Kyoto urushi ceramic shards & convex maki-e gold
    // =========================================================================

    inline float4 kintsugiVoronoi(float2 uv, float aspect, float vf) {
        float2 p = float2(uv.x * aspect, uv.y) * (2.6f + float(vf) * 0.08f) + float2(vf * 1.9f, vf * 0.7f);
        float2 warp = float2(fbm(p * 1.4f + 2.1f, 4), fbm(p * 1.4f + float2(6.4f, 3.2f), 4)) - 0.5f;
        return voronoiEdge(p + warp * 0.42f, 0.88f);
    }

    kernel void world_kintsugi(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float4 v = kintsugiVoronoi(uv, aspect, vf);
        float edge = v.x;
        float3 base = u.baseColor.rgb;
        float3 urushi = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 gold = u.accentColor.rgb;
        float3 L = normalize(float3(u.lightDir.x, u.lightDir.y, 0.78f));

        if (u.stratum == 0u) {
            // Glossy urushi lacquer ceramic shards — each shard tilted subtly for realistic light catch!
            float2 shardTilt = (v.zw - 0.5f) * 0.28f;
            float micro = (fbm(float2(uv.x * aspect, uv.y) * 28.0f, 3) - 0.5f) * 0.03f;
            float3 N = normalize(float3(shardTilt.x + micro, shardTilt.y + micro, 1.0f));
            float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
            float sheen = pow(sat(dot(N, H)), 14.0f) * 0.45f;
            float diff = sat(dot(N, L));
            float bowl = exp(-dot(uv - float2(0.5f, 0.5f), uv - float2(0.5f, 0.5f)) * 1.4f);
            float3 col = mix(base * 0.78f, urushi * 1.25f, (diff * 0.45f + sheen + bowl * 0.35f) * 0.85f);
            // Subtle bevel darkening right along fracture lips
            float lip = smoothstep(0.0f, 0.035f, edge);
            col *= (0.58f + 0.42f * lip);
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.0045f);
            return;
        }

        if (u.stratum == 1u) {
            // Raised 3D convex maki-e gold lacquer bead filling fracture seams
            float seamW = 0.0115f + 0.0045f * fbm(float2(uv.x * aspect, uv.y) * 7.5f + vf, 3);
            float seamCov = sat(1.0f - (edge - seamW * 0.65f) / max(seamW * 0.55f, 0.002f));
            float beadT = sat(edge / max(seamW, 0.002f));
            float domeZ = sqrt(max(0.0f, 1.0f - beadT * beadT));
            float eps = 0.0015f;
            float4 vx = kintsugiVoronoi(uv + float2(eps, 0.0f), aspect, vf);
            float4 vy = kintsugiVoronoi(uv + float2(0.0f, eps), aspect, vf);
            float2 gEdge = normalize(float2(vx.x - edge, vy.x - edge) + 1e-5f);
            float3 N = normalize(float3(gEdge.x * beadT * 0.85f, gEdge.y * beadT * 0.85f, domeZ));
            float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
            float spec = pow(sat(dot(N, H)), 24.0f);
            float3 goldCol = mix(gold * 0.58f, gold * 1.12f, sat(dot(N, L))) + float3(1.0f, 0.94f, 0.78f) * spec * 0.65f;
            // Soft drop shadow hugging the bevel outside the seam
            float sh = smoothstep(seamW * 1.9f, seamW * 0.6f, edge) * (1.0f - seamCov) * 0.45f;
            float3 col = mix(float3(0.0f), goldCol, seamCov);
            writePixel(out, gid, guardLuminance(col, false), sat(max(seamCov * 0.94f, sh)), u.seed ^ 43u, 0.003f);
            return;
        }

        // Near (inverse parallax): delicate dusted kinpun powdered-gold highlights along joints
        float dustMask = smoothstep(0.022f, 0.002f, edge);
        float powder = pow(sat(vnoise(float2(uv.x * aspect, uv.y) * 140.0f + vf * 5.0f)), 7.0f);
        float gl = dustMask * (0.28f + 0.72f * powder);
        writePixel(out, gid, mix(gold, float3(1.0f, 0.96f, 0.84f), 0.55f), sat(gl * 0.55f), u.seed ^ 97u, 0.002f);
    }

    // =========================================================================
    // 6. BOREALIS — Volumetric 3D polar aurora curtains over Arctic fjord
    // =========================================================================

    inline float3 auroraCurtains(float2 uv, float aspect, float vf, float3 emerald, float3 teal, float baseH, float heightH, float freq) {
        float3 acc = float3(0.0f);
        float x = uv.x * aspect;
        // Two continuous undulating geomagnetic curtains with silky top fade (zero cutoff edge).
        for (int c = 0; c < 2; ++c) {
            float fc = float(c);
            float ph = vf * (1.7f + fc * 0.9f) + fc * 2.35f;
            float sway = (fbm(float2(x * 0.95f + ph, fc * 3.1f + 1.2f), 4) - 0.5f) * 0.14f;
            float yBase = baseH + fc * 0.10f
                + sin(x * (freq * (1.0f + fc * 0.38f)) + ph) * (0.088f - fc * 0.015f)
                + cos(x * (freq * 0.55f) - ph * 0.6f) * 0.042f
                + sway;
            float dy = uv.y - yBase;
            float curtainH = heightH * (c == 0 ? 1.22f : 0.98f);
            float topFade = smoothstep(curtainH * 1.48f, curtainH * 0.38f, dy);
            if (dy > -0.025f && topFade > 0.001f) {
                float alt = sat(dy / curtainH);
                // Luminous lower ionization boundary decaying silkily upward along field lines.
                float env = smoothstep(-0.022f, 0.028f, dy) * exp(-max(dy, 0.0f) * (3.8f + fc * 1.1f)) * topFade;
                float rayWarp = (fbm(float2(x * 2.1f + ph, dy * 0.35f), 3) - 0.5f) * 0.85f;
                float streaks = fbm(float2(x * (11.5f + fc * 3.5f) + rayWarp, dy * 0.60f + ph), 4);
                float fineRays = fbm(float2(x * 28.0f + rayWarp * 1.4f, dy * 0.45f + fc * 5.0f), 3);
                float rays = smoothstep(0.24f, 0.78f, streaks) * (0.62f + 0.55f * fineRays);
                // Lower 557.7 nm emerald edge -> cyan-teal mid -> soft 630 nm violet-indigo crown.
                float3 bandCol = mix(emerald, teal, smoothstep(0.08f, 0.48f, alt));
                bandCol = mix(bandCol, float3(0.32f, 0.16f, 0.48f), smoothstep(0.46f, 0.95f, alt) * 0.68f);
                // Soft luminous bottom hem without hard neon tube edges.
                float hem = exp(-abs(dy - 0.020f) * 26.0f) * 0.42f * topFade;
                float gain = c == 0 ? 1.05f : 0.45f;
                acc += bandCol * (env * (0.42f + 1.05f * rays) + hem * (0.40f + 0.60f * streaks)) * gain;
            }
        }
        return acc;
    }

    kernel void world_borealis(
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
        float3 indigo = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 emerald = u.accentColor.rgb;
        float3 teal = mix(emerald, u.toneColor.rgb, 0.48f);
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);

        if (u.stratum == 0u) {
            float3 col = mix(indigo, base, pow(sat(uv.y), 0.78f));
            col += teal * exp(-pow((uv.y - 0.56f) * 2.8f, 2.0f)) * 0.08f;
            col += starField(uv, aspect, vf + 11.0f, 44.0f, smoothstep(0.24f, 0.72f, uv.y) * 0.58f);
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.005f);
            return;
        }

        if (u.stratum == 1u) {
            // Volumetric aurora sky curtain + Arctic fjord silhouette reflecting shimmer in still polar water
            float fjordH = 0.16f + 0.095f * ridgedFbm(float2(uv.x * aspect * 1.45f + vf * 3.1f, 0.5f), 5);
            float waterH = 0.125f;
            float3 aur = auroraCurtains(uv, aspect, vf, emerald, teal, 0.36f, 0.24f, 1.65f);
            float aurL = max(aur.r, max(aur.g, aur.b));

            float3 col = aur;
            float alpha = sat(aurL * 2.6f);

            if (uv.y <= fjordH) {
                float mCov = aaMask(uv.y - fjordH, pxW * 1.3f);
                float3 mCol = mix(base * 0.65f, indigo * 0.72f, sat((uv.y - waterH) / 0.12f));
                col = mix(col, mCol, mCov);
                alpha = max(alpha, mCov);
            }
            if (uv.y <= waterH) {
                float2 mir = float2(uv.x + sin(uv.y * 190.0f + vf) * 0.004f, waterH + (waterH - uv.y) * 2.6f);
                float3 refA = auroraCurtains(mir, aspect, vf, emerald, teal, 0.36f, 0.24f, 1.65f) * 0.55f;
                float wCov = aaMask(uv.y - waterH, pxW * 1.2f);
                col = mix(col, base * 0.78f + refA, wCov);
                alpha = max(alpha, wCov);
            }
            writePixel(out, gid, guardLuminance(col, false), alpha, u.seed ^ 53u, 0.004f);
            return;
        }

        // Near foreground aurora ribbon veil for deep stereoscopic motion
        float3 aurN = auroraCurtains(uv, aspect, vf + 4.2f, emerald, teal, 0.28f, 0.20f, 1.15f) * 0.72f;
        float lum = max(aurN.r, max(aurN.g, aurN.b));
        writePixel(out, gid, guardLuminance(aurN, false), sat(lum * 2.4f), u.seed ^ 91u, 0.003f);
    }

    // =========================================================================
    // 7. HORIZON — Raymarched 3D elevation terrain & anti-aliased isoline mesh
    // =========================================================================

    #define horizonHeight(p, vf) ((ridgedFbm((p) * 0.22f + float2((vf) * 3.1f, (vf) * 1.4f), 5) * 2.2f - 0.15f) * smoothstep(0.65f, 5.2f, abs((p).x)))

    kernel void world_horizon(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float hy = 0.56f + (hash21(float2(vf, 3.3f)) - 0.5f) * 0.04f;
        float vx = 0.50f + 0.18f * u.lightDir.x;

        float3 base = u.baseColor.rgb;
        float3 fogSlate = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 cyan = u.accentColor.rgb;
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);

        if (u.stratum == 0u) {
            float dist = abs(uv.y - hy);
            float3 col = mix(fogSlate, base, pow(sat(dist / 0.52f), 0.72f));
            float sunGlow = exp(-pow((uv.x - vx) * 1.9f, 2.0f)) * exp(-dist * 7.8f);
            col += cyan * sunGlow * 0.22f;
            // Thin razor horizon datum hairline
            float datum = exp(-dist / max(pxW * 0.75f, 1e-4f));
            col += cyan * datum * 0.24f;
            // Subtle celestial azimuth arc in upper sky
            float2 ac = float2((uv.x - vx) * aspect, uv.y - hy);
            float ar = length(ac);
            float arc = exp(-abs(ar - 0.34f) / max(pxW * 0.8f, 1e-4f)) * step(hy, uv.y);
            col += cyan * arc * 0.075f;
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.005f);
            return;
        }

        if (u.stratum == 1u) {
            if (uv.y >= hy + 0.01f) {
                writePixel(out, gid, float3(0.0f), 0.0f, u.seed, 0.0f);
                return;
            }
            // Perspective ray intersection onto 3D sculpted terrain heightfield
            float2 ndc = float2((uv.x - vx) * aspect, uv.y - hy);
            float3 ro = float3(0.0f, 3.0f, -12.0f);
            float3 rd = normalize(float3(ndc.x * 1.5f, ndc.y * 1.45f - 0.08f, 1.0f));
            if (rd.y >= -0.003f) {
                writePixel(out, gid, float3(0.0f), 0.0f, u.seed, 0.0f);
                return;
            }
            float t = 0.8f;
            float tPrev = 0.8f;
            bool hit = false;
            for (int i = 0; i < 48; ++i) {
                float3 pos = ro + rd * t;
                float h = horizonHeight(pos.xz, vf);
                float diff = pos.y - h;
                if (diff < 0.025f) {
                    hit = true;
                    // Binary refinement snaps ray cleanly onto the surface to remove terrace stepping.
                    float lo = tPrev, hi = t;
                    for (int b = 0; b < 3; ++b) {
                        float mid = 0.5f * (lo + hi);
                        float3 mp = ro + rd * mid;
                        if (mp.y - horizonHeight(mp.xz, vf) > 0.0f) lo = mid; else hi = mid;
                    }
                    t = 0.5f * (lo + hi);
                    break;
                }
                tPrev = t;
                t += max(0.14f, diff * 0.52f);
                if (t > 44.0f) break;
            }
            if (!hit) {
                writePixel(out, gid, float3(0.0f), 0.0f, u.seed, 0.0f);
                return;
            }
            float3 pos = ro + rd * t;
            float h = horizonHeight(pos.xz, vf);
            float fog = exp(-t * 0.068f);
            // Distance-scaled anti-aliased grid & contour hairlines
            float gx = abs(fract(pos.x * 0.72f + 0.5f) - 0.5f);
            float gz = abs(fract(pos.z * 0.72f + 0.5f) - 0.5f);
            float fw = 0.013f + t * 0.0040f;
            float grid = max(smoothstep(fw, fw * 0.16f, gx), smoothstep(fw, fw * 0.16f, gz));
            float cfw = 0.022f + t * 0.0020f;
            float contour = smoothstep(cfw, cfw * 0.22f, abs(fract(h * 3.2f + 0.5f) - 0.5f));
            float3 surf = mix(base * 0.85f, fogSlate * 1.15f, sat(h * 0.55f));
            surf += cyan * (grid * 0.24f + contour * 0.34f * sat(h * 0.9f)) * fog;
            writePixel(out, gid, guardLuminance(surf, false), sat(fog * 1.15f), u.seed ^ 67u, 0.003f);
            return;
        }

        // Near: crisp 1:1 Retina spatial fiducial crosshairs in foreground margin
        float3 col = float3(0.0f);
        float alpha = 0.0f;
        float tick = 0.009f;
        for (int ix = 1; ix <= 4; ++ix) {
            for (int iy = 1; iy <= 2; ++iy) {
                float px = float(ix) * 0.20f + (hash21(float2(float(ix), vf)) - 0.5f) * 0.02f;
                float py = 0.10f + float(iy - 1) * 0.18f;
                float2 dp = float2((uv.x - px) * aspect, uv.y - py);
                float hBar = aaMask(max(abs(dp.y) - pxW * 0.6f, abs(dp.x) - tick), pxW * 0.55f);
                float vBar = aaMask(max(abs(dp.x) - pxW * 0.6f, abs(dp.y) - tick), pxW * 0.55f);
                float m = max(hBar, vBar) * 0.34f;
                alpha = max(alpha, m);
                col = mix(col, cyan, sat(m * 2.0f));
            }
        }
        writePixel(out, gid, col, alpha, u.seed ^ 103u, 0.001f);
    }

    // =========================================================================
    // 8. SPITI — Eroded Himalayan snow arêtes beneath Bortle-1 Milky Way
    // =========================================================================

    kernel void world_spiti(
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
        float3 airglow = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 ice = u.accentColor.rgb;
        float sunDir = u.lightDir.x >= 0.0f ? 1.0f : -1.0f;
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);

        if (u.stratum == 0u) {
            // Bortle-1 high-altitude sky + rotated diagonal Milky Way core & dust rift + Airy stars
            float3 col = mix(airglow, base, pow(sat(uv.y), 0.72f));
            float ang = 0.36f + (hash21(float2(vf, 6.2f)) - 0.5f) * 0.18f;
            float ca = cos(ang), sa = sin(ang);
            float2 dmw = float2((uv.x - 0.5f) * aspect, uv.y - 0.62f);
            float2 mw = float2(ca * dmw.x - sa * dmw.y, sa * dmw.x + ca * dmw.y);
            float band = exp(-pow(mw.y * 4.2f, 2.0f));
            float cloud = fbmEroded(mw * float2(2.4f, 4.0f) + vf * 1.9f, 6);
            float dustRift = smoothstep(0.38f, 0.72f, fbm(mw * float2(3.6f, 8.8f) + float2(7.1f, vf), 5));
            float mwGlow = band * smoothstep(0.28f, 0.80f, cloud) * (1.0f - dustRift * 0.72f);
            col += mix(ice, float3(0.95f, 0.90f, 0.85f), sat(cloud * 0.65f)) * mwGlow * 0.24f;
            // High-density crisp starfield peaking inside the Milky Way band
            float starGain = 0.52f + band * 0.68f;
            col += starField(uv, aspect, vf + 17.0f, 52.0f, smoothstep(0.18f, 0.56f, uv.y) * starGain);
            writePixel(out, gid, guardLuminance(col, false), 1.0f, u.seed, 0.005f);
            return;
        }

        if (u.stratum == 1u) {
            // Eroded Himalayan peaks with true 2D normal-mapped rock faces & snow-corniced couloirs
            float3 col = float3(0.0f);
            float alpha = 0.0f;
            for (int layer = 0; layer < 2; ++layer) {
                float lf = float(layer);
                float scaleX = layer == 0 ? 1.95f : 2.55f;
                float baseH = layer == 0 ? 0.16f : 0.09f;
                float amp = layer == 0 ? 0.30f : 0.22f;
                float px = uv.x * aspect * scaleX + vf * (2.1f + lf * 1.7f) + lf * 5.3f;
                float h0 = baseH + amp * ridgedFbm(float2(px, 0.35f + lf * 2.1f), 6);
                float cov = aaMask(uv.y - h0, pxW * 1.15f);
                if (cov > 0.0f) {
                    float depth = sat((h0 - uv.y) / max(h0, 0.05f));
                    // Pure 2D faceted alpine rock relief (no 1D ridge-slope vertical striping).
                    float2 mp = float2(px * 2.1f, uv.y * 5.2f - px * 0.32f + lf * 2.1f);
                    float me = 0.016f;
                    float m0 = fbm(mp, 5) * 0.65f + ridgedFbm(mp * 0.85f + 1.3f, 4) * 0.35f;
                    float mx = fbm(mp + float2(me, 0.0f), 5) * 0.65f + ridgedFbm((mp + float2(me, 0.0f)) * 0.85f + 1.3f, 4) * 0.35f;
                    float my = fbm(mp + float2(0.0f, me), 5) * 0.65f + ridgedFbm((mp + float2(0.0f, me)) * 0.85f + 1.3f, 4) * 0.35f;
                    float3 mN = normalize(float3((m0 - mx) / me * 0.28f, (m0 - my) / me * 0.28f, 1.0f));
                    float3 mL = normalize(float3(sunDir * 0.85f, 0.52f, 0.55f));
                    float litFace = smoothstep(0.16f, 0.84f, sat(dot(mN, mL)));
                    float snowLine = smoothstep(0.32f, 0.02f, depth) * (0.40f + 0.60f * m0);
                    float3 rockShadow = mix(base * 0.58f, airglow * 0.62f, 0.36f);
                    float3 rockLit = mix(airglow, ice * 0.72f, 0.30f + 0.50f * snowLine);
                    float3 peak = mix(rockShadow, rockLit, litFace);
                    // Crisp moonlit ridge snow cornice strictly hugging the silhouette edge
                    float rim = exp(-abs(uv.y - h0) * 420.0f) * (0.42f + 0.58f * litFace);
                    peak += ice * rim * 0.48f;
                    // Valley haze between back and front ranges
                    peak = mix(peak, airglow * 0.88f, exp(-depth * 7.5f) * (layer == 0 ? 0.28f : 0.10f));
                    col = mix(col, peak, cov);
                    alpha = max(alpha, cov);
                }
            }
            writePixel(out, gid, guardLuminance(col, false), alpha, u.seed ^ 59u, 0.004f);
            return;
        }

        // Near foreground dark shale ridge & cold Spiti valley mist
        float mist = exp(-pow((uv.y - 0.17f) * 14.0f, 2.0f)) * fbm(float2(uv.x * aspect * 2.8f + vf, uv.y * 9.0f), 4) * 0.26f;
        float fgH = 0.055f + 0.115f * ridgedFbm(float2(uv.x * aspect * 2.1f + vf * 3.7f, 4.1f), 5);
        float fgCov = aaMask(uv.y - fgH, pxW * 1.2f);
        float3 col = mix(airglow * 1.1f * mist, base * 0.45f, fgCov);
        writePixel(out, gid, guardLuminance(col, false), sat(max(mist, fgCov)), u.seed ^ 107u, 0.003f);
    }

    // =========================================================================
    // 9. CITADEL — Monument Valley / Tadao Ando raymarched concrete sanctuary
    // =========================================================================

    inline float citadelMap(float3 p, float vf) {
        float s = p.y + 1.0f;  // flat courtyard & sunken reflecting pool basin
        float seedShift = fmod(vf, 8.0f) * 0.30f;
        // Broad stepped plinth terrace
        s = min(s, sdBox3(p - float3(0.0f, -0.60f, 0.0f), float3(3.8f, 0.40f, 3.0f)));
        // Carved sunken reflecting pool basin inside front courtyard
        float poolCut = sdBox3(p - float3(0.35f, -0.22f, 1.35f), float3(1.55f, 0.25f, 0.85f));
        s = max(s, -poolCut);

        // Central monolithic sanctuary tower with tall vaulted portal doorway
        float3 tc = float3(-0.65f + seedShift * 0.18f, 0.95f, -0.45f);
        float main = sdBox3(p - tc, float3(1.18f, 1.95f, 1.18f));
        float archBox = sdBox3(p - (tc + float3(0.0f, -0.95f, 0.95f)), float3(0.46f, 0.65f, 0.55f));
        float archTop = length(float2(p.x - tc.x, p.y - (tc.y - 0.30f))) - 0.46f;
        archTop = max(archTop, abs(p.z - (tc.z + 0.95f)) - 0.55f);
        main = max(main, -min(archBox, archTop));
        s = min(s, main);

        // Ascending grand staircase rising toward the inner sanctuary portal
        for (int st = 0; st < 5; ++st) {
            float fs = float(st);
            float stepY = -0.18f + fs * 0.09f;
            float stepZ = 0.82f - fs * 0.12f;
            s = min(s, sdBox3(p - float3(tc.x, stepY, stepZ), float3(0.55f, 0.06f, 0.14f)));
        }

        // Rhythmic round-arched colonnade wing on the right
        float3 wc = float3(1.75f, 0.48f, -0.75f + seedShift * 0.20f);
        float wing = sdBox3(p - wc, float3(0.95f, 1.48f, 1.05f));
        for (int a = -1; a <= 1; ++a) {
            float ax = wc.x + float(a) * 0.52f;
            float colHole = sdBox3(p - float3(ax, wc.y - 0.55f, wc.z + 0.90f), float3(0.16f, 0.48f, 0.45f));
            float colArc = max(length(float2(p.x - ax, p.y - (wc.y - 0.08f))) - 0.16f, abs(p.z - (wc.z + 0.90f)) - 0.45f);
            wing = max(wing, -min(colHole, colArc));
        }
        s = min(s, wing);

        // Cantilevered sky-bridge linking sanctuary tower & colonnade
        s = min(s, sdBox3(p - float3(0.55f, 0.72f, -0.60f), float3(1.22f, 0.20f, 0.46f)));
        // Low sculptural parapet wall & flanking plinth monolith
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

        // Warm golden inner-sanctuary glow spilling out of the vaulted portal arch onto the staircase & pool
        float seedShift = fmod(vf, 8.0f) * 0.30f;
        float3 portalPos = float3(-0.65f + seedShift * 0.18f, 0.05f, 0.45f);
        float pDist = length(pos - portalPos);
        float warmLantern = exp(-pDist * pDist * 0.95f) * 0.92f;
        float3 lanternCol = float3(0.96f, 0.62f, 0.28f);

        float formJoint = smoothstep(0.036f, 0.0f, abs(fract(pos.y * 2.2f) - 0.5f)) * 0.09f;
        float grainTex = (fbm(pos.xz * 7.0f + pos.y * 4.5f, 3) - 0.5f) * 0.065f;
        // Cool slate twilight shadow contrast against crisp sunlit concrete edges
        float3 coolShadow = mix(base * 0.62f, float3(0.06f, 0.08f, 0.14f), 0.55f);
        float3 mat = mix(coolShadow, concreteLit * 1.15f, (ndl * sh * 0.78f + 0.12f) * ao + grainTex);
        mat += lanternCol * warmLantern * (0.45f + 0.55f * ao);

        // Subtle mirror reflection shimmer inside the sunken courtyard pool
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

    // =========================================================================
    // 10. CAUSTIC — Refractive optical glass dispersion caustics (6 bands)
    // =========================================================================

    inline float causticIntensity(float2 p, float phase, float shift) {
        float2 q = p + float2(shift * 0.14f, -shift * 0.11f);
        for (int i = 1; i <= 4; ++i) {
            float fi = float(i);
            float2 next = q + float2(
                cos(fi * 1.15f * q.y + phase + sin(q.x * 1.35f)),
                sin(fi * 1.12f * q.x - phase + cos(q.y * 1.25f))) * (0.44f / fi);
            q = next;
        }
        float v = abs(sin(q.x * 1.8f + phase) * cos(q.y * 1.8f - phase));
        // Inverse-focus curve creates razor optical glass caustic filaments instead of thick noodles.
        return pow(sat(0.014f / (v + 0.012f)), 1.95f);
    }

    kernel void world_caustic(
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
        float3 chamber = mix(base, u.toneColor.rgb, u.toneAlpha);
        float phase = vf * 1.37f + u.lightDir.x * 0.65f;

        if (u.stratum == 0u) {
            float2 lPos = float2(0.5f + 0.30f * u.lightDir.x, 0.5f + 0.30f * u.lightDir.y);
            float g = exp(-dot((uv - lPos) * float2(1.0f, 1.2f), (uv - lPos) * float2(1.0f, 1.2f)) * 1.9f);
            writePixel(out, gid, guardLuminance(mix(base, chamber, g * 0.85f), false), 1.0f, u.seed, 0.005f);
            return;
        }

        // 6-band chromatic dispersion spectral caustic ribbons
        float scale = u.stratum == 1u ? 1.85f : 2.35f;
        float2 p = float2((uv.x - 0.5f) * aspect, uv.y - 0.5f) * scale + float2(vf * 0.7f, vf * 0.4f);
        float3 bands[6] = {
            float3(0.10f, 0.34f, 0.96f),
            float3(0.06f, 0.72f, 0.98f),
            float3(0.12f, 0.90f, 0.66f),
            float3(0.98f, 0.78f, 0.24f),
            mix(u.accentColor.rgb, float3(0.98f, 0.44f, 0.34f), 0.45f),
            float3(0.84f, 0.26f, 0.68f),
        };
        float3 acc = float3(0.0f);
        for (int b = 0; b < 6; ++b) {
            float disp = (float(b) - 2.5f) * (u.stratum == 1u ? 0.075f : 0.125f);
            acc += bands[b] * causticIntensity(p, phase + (u.stratum == 2u ? 2.1f : 0.0f), disp);
        }
        acc *= (u.stratum == 1u ? 0.22f : 0.145f);
        float alpha = sat(max(acc.r, max(acc.g, acc.b)) * 3.1f);
        writePixel(out, gid, guardLuminance(acc, false), alpha, u.seed ^ (u.stratum * 37u), 0.003f);
    }

    // =========================================================================
    // 11. MATCHA (Light) — Kyoto celadon karesansui raked Zen waves & kozo paper
    // =========================================================================

    inline float matchaSand(float2 p, float vf, thread float2 &stoneD) {
        float2 s1 = float2(-0.38f + fmod(vf, 4.0f) * 0.08f, -0.08f);
        float2 s2 = float2(0.42f - fmod(vf, 3.0f) * 0.07f, 0.16f);
        float d1 = length((p - s1) * float2(0.88f, 1.15f)) - 0.105f;
        float d2 = length((p - s2) * float2(1.12f, 0.90f)) - 0.072f;
        stoneD = float2(d1, d2);
        float dMin = smin(d1, d2, 0.22f);
        // Concentric raked sand waves wrap smoothly from stone islands into parallel garden lines
        float ripplePhase = mix(p.y * 56.0f + sin(p.x * 4.5f + vf) * 1.4f, dMin * 82.0f, exp(-max(0.0f, dMin) * 2.4f));
        return sin(ripplePhase);
    }

    kernel void world_matcha(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float2 p = float2((uv.x - 0.5f) * aspect, uv.y - 0.5f);
        float3 base = u.baseColor.rgb;
        float3 cream = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 sage = u.accentColor.rgb;
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);

        if (u.stratum == 0u) {
            float2 lPos = float2(0.5f + 0.34f * u.lightDir.x, 0.5f + 0.34f * u.lightDir.y);
            float glow = exp(-dot(uv - lPos, uv - lPos) * 1.25f);
            float3 col = mix(base, cream, glow * 0.92f);
            writePixel(out, gid, guardLuminance(col, true), 1.0f, u.seed, 0.0025f);
            return;
        }

        if (u.stratum == 1u) {
            // 3D raked sand relief lit by soft oblique morning light + two mossy river stones
            float eps = 0.002f;
            float2 sd0, sdx, sdy;
            float h0 = matchaSand(p, vf, sd0);
            float hx = matchaSand(p + float2(eps, 0.0f), vf, sdx);
            float hy = matchaSand(p + float2(0.0f, eps), vf, sdy);
            float2 grad = float2(hx - h0, hy - h0) / eps;
            float lit = dot(normalize(float3(-grad * 0.022f, 1.0f)), normalize(float3(u.lightDir, 0.58f)));
            float relief = sat(lit * 0.5f + 0.5f);
            float fiber = (fbm(float2(uv.x * aspect * 65.0f, uv.y * 18.0f + vf), 3) - 0.5f) * 0.028f;
            float3 col = mix(mix(base * 0.88f, sage, 0.42f), float3(0.99f, 1.0f, 0.985f), relief * 0.78f + fiber);
            float alpha = 0.62f;

            // Grounded contact shadow & smooth sculpted river stones inside concentric islands
            float2 s1 = float2(-0.38f + fmod(vf, 4.0f) * 0.08f, -0.08f);
            float2 s2 = float2(0.42f - fmod(vf, 3.0f) * 0.07f, 0.16f);
            float2 shOff = -u.lightDir * 0.022f;
            float sh1 = smoothstep(0.055f, -0.015f, length((p - (s1 + shOff)) * float2(0.88f, 1.15f)) - 0.105f);
            float sh2 = smoothstep(0.045f, -0.015f, length((p - (s2 + shOff)) * float2(1.12f, 0.90f)) - 0.072f);
            float ao = max(sh1, sh2) * 0.34f;
            col = mix(col, mix(sage * 0.45f, float3(0.18f, 0.22f, 0.19f), 0.5f), ao);
            alpha = max(alpha, ao * 1.4f);

            float minStone = min(sd0.x, sd0.y);
            float stoneCov = aaMask(minStone, pxW * 1.2f);
            float3 finalCol = guardLuminance(col, true);
            if (stoneCov > 0.0f) {
                bool isFirst = sd0.x <= sd0.y;
                float2 sc = isFirst ? s1 : s2;
                float2 scale = isFirst ? float2(0.88f, 1.15f) : float2(1.12f, 0.90f);
                float sr = isFirst ? 0.105f : 0.072f;
                float2 lp = (p - sc) * scale / sr;
                float z = sqrt(max(0.0f, 1.0f - min(dot(lp, lp), 1.0f)));
                float grain = (fbm(p * 36.0f + vf, 4) - 0.5f) * 0.16f;
                float3 sN = normalize(float3(lp.x * 0.88f + grain, lp.y * 0.88f + grain, z));
                float3 sL = normalize(float3(u.lightDir, 0.62f));
                float ndl = sat(dot(sN, sL));
                float rim = pow(1.0f - z, 2.2f) * ndl * 0.22f;
                float moss = smoothstep(0.38f, 0.70f, fbm(p * 20.0f + vf * 2.1f, 3)) * smoothstep(0.68f, 0.12f, ndl);
                // Keep small decorative basalt river stones naturally shaded without global luminance lift.
                float3 rockBase = mix(float3(0.24f, 0.27f, 0.25f), float3(0.62f, 0.64f, 0.60f), ndl * 0.85f + 0.10f) + rim;
                float3 rockCol = mix(rockBase, mix(sage, float3(0.34f, 0.46f, 0.30f), 0.55f), moss * 0.72f);
                finalCol = mix(finalCol, sat3(rockCol), stoneCov);
                alpha = max(alpha, stoneCov * 0.96f);
            }
            writePixel(out, gid, finalCol, alpha, u.seed ^ 29u, 0.002f);
            return;
        }

        // Near: quiet diagonal shoji daylight shadow across corner
        float diag = dot(uv - 0.5f, -u.lightDir);
        float wash = smoothstep(-0.35f, 0.65f, diag) * 0.14f;
        writePixel(out, gid, sage, wash, u.seed ^ 83u, 0.002f);
    }

    // =========================================================================
    // 12. LIMESTONE (Light) — Sculpted Roman travertine fluid contour terraces
    // =========================================================================

    inline float travertineField(float2 p, float vf) {
        float2 q = p * float2(1.05f, 1.45f) + float2(vf * 1.9f, vf * 0.8f);
        float warp = fbm(q * 1.6f, 4) * 0.65f;
        return fbm(q + float2(warp, warp * 0.55f), 5) * 7.5f;
    }

    kernel void world_limestone(
        texture2d<float, access::write> out [[texture(0)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float vf = float(u.variant);
        float2 p = float2((uv.x - 0.5f) * aspect, uv.y - 0.5f);
        float3 base = u.baseColor.rgb;
        float3 ivory = mix(base, u.toneColor.rgb, u.toneAlpha);
        float3 stone = u.accentColor.rgb;

        if (u.stratum == 0u) {
            float2 lPos = float2(0.5f + 0.36f * u.lightDir.x, 0.5f + 0.36f * u.lightDir.y);
            float glow = exp(-dot(uv - lPos, uv - lPos) * 1.2f);
            writePixel(out, gid, guardLuminance(mix(base, ivory, glow * 0.94f), true), 1.0f, u.seed, 0.0025f);
            return;
        }

        if (u.stratum == 1u) {
            float f = travertineField(p, vf);
            float stepIdx = floor(f);
            float frac = fract(f);
            // Sharp sunlit upper arris + carved terrace lip shadow
            float stepShade = smoothstep(0.0f, 0.22f, frac);
            float lipShadow = smoothstep(0.18f, 0.0f, frac) * 0.38f;
            float arris = exp(-pow((frac - 0.035f) * 34.0f, 2.0f));
            float pore = smoothstep(0.76f, 0.94f, vnoise(float2(uv.x * aspect * 95.0f, uv.y * 340.0f + vf))) * 0.08f;
            float slabTint = 0.28f + 0.58f * fract(stepIdx * 0.37f);
            float3 col = mix(mix(base * 0.86f, stone, 0.48f * slabTint), ivory * 1.04f, stepShade * 0.78f + arris * 0.42f);
            col = mix(col, stone * 0.68f, sat(lipShadow + pore));
            writePixel(out, gid, guardLuminance(col, true), 0.66f, u.seed ^ 41u, 0.002f);
            return;
        }

        // Near: warm angled museum skylight wash
        float beam = exp(-pow(dot(p, normalize(float2(-u.lightDir.y, u.lightDir.x))) * 2.2f, 2.0f)) * 0.12f;
        writePixel(out, gid, ivory, beam, u.seed ^ 97u, 0.0015f);
    }

    // =========================================================================
    // HYBRID 4K CINEMA PLATE KERNEL (MetalFX 3840x2160 + Bicubic Catmull-Rom + FidelityFX CAS)
    // =========================================================================

    inline float4 catmullWeights(float f) {
        float f2 = f * f;
        float f3 = f2 * f;
        return float4(
            -0.5f * f + f2 - 0.5f * f3,
            1.0f - 2.5f * f2 + 1.5f * f3,
            0.5f * f + 2.0f * f2 - 1.5f * f3,
            -0.5f * f2 + 0.5f * f3);
    }

    inline float3 samplePlateBicubic(texture2d<float, access::sample> tex, float2 uv, float2 size) {
        constexpr sampler near(coord::pixel, address::clamp_to_edge, filter::nearest);
        float2 coord = clamp(uv, 0.0f, 1.0f) * size - 0.5f;
        float2 base = floor(coord);
        float2 f = coord - base;
        float4 wx = catmullWeights(f.x);
        float4 wy = catmullWeights(f.y);
        float3 acc = float3(0.0f);
        for (int j = -1; j <= 2; ++j) {
            float y = base.y + float(j) + 0.5f;
            float3 row = float3(0.0f);
            for (int i = -1; i <= 2; ++i) {
                float x = base.x + float(i) + 0.5f;
                row += tex.sample(near, float2(x, y)).rgb * wx[i + 1];
            }
            acc += row * wy[j + 1];
        }
        return sat3(acc);
    }

    inline float2 mapPlateUV(float2 uv, float2 fullSize, float2 plateSize, uint variant) {
        float fullAspect = fullSize.x / max(fullSize.y, 1.0f);
        float plateAspect = plateSize.x / max(plateSize.y, 1.0f);
        float2 scale = float2(1.0f);
        if (fullAspect > plateAspect) {
            scale.y = plateAspect / fullAspect;
        } else {
            scale.x = fullAspect / plateAspect;
        }
        // Subtle 6% overscan window gives 8 deterministic framings with zero edge clipping.
        scale *= 0.94f;
        float2 p = (uv - 0.5f) * scale + 0.5f;
        float panX = (float(variant & 3u) - 1.5f) * 0.016f;
        float panY = (float((variant >> 1u) & 3u) - 1.5f) * 0.014f;
        p += float2(panX, panY);
        if ((variant & 1u) != 0u) p.x = 1.0f - p.x;
        // Metal textures have y = 0 at top; uv.y = 1 is top.
        return clamp(float2(p.x, 1.0f - p.y), 0.0f, 1.0f);
    }

    inline float3 samplePlateCAS(texture2d<float, access::sample> tex, float2 puv, float2 size, float sharpness) {
        float3 c = samplePlateBicubic(tex, puv, size);
        float2 step = 1.0f / max(size, float2(1.0f));
        constexpr sampler lin(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 n = tex.sample(lin, puv + float2(0.0f, -step.y)).rgb;
        float3 s = tex.sample(lin, puv + float2(0.0f, step.y)).rgb;
        float3 w = tex.sample(lin, puv + float2(-step.x, 0.0f)).rgb;
        float3 e = tex.sample(lin, puv + float2(step.x, 0.0f)).rgb;
        float3 mn = min(min(min(n, s), min(w, e)), c);
        float3 mx = max(max(max(n, s), max(w, e)), c);
        float3 amp = sat3(min(mn, 2.0f - mx) / max(mx, float3(1e-4f)));
        float3 wt = -sqrt(amp) * mix(0.04f, 0.20f, sat(sharpness));
        float3 out = (c + (n + s + w + e) * wt) / max(1.0f + 4.0f * wt, float3(1e-4f));
        return sat3(out);
    }

    kernel void world_cinema_plate(
        texture2d<float, access::write> out [[texture(0)]],
        texture2d<float, access::sample> plate [[texture(1)]],
        constant WorldUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]])
    {
        uint2 outSize = uint2(out.get_width(), out.get_height());
        if (gid.x >= outSize.x || gid.y >= outSize.y) return;

        float2 uv = getUV(gid, outSize, u.fullSize, u.yRange, float2(0.0f));
        float aspect = u.fullSize.x / max(u.fullSize.y, 1.0f);
        float2 puv = mapPlateUV(uv, u.fullSize, u.plateSize, u.variant);
        float vf = float(u.variant);
        float pxW = 1.0f / max(u.fullSize.y, 1.0f);
        bool lightTheme = (u.isLight & 1u) != 0u;
        bool native4K = (u.isLight & 2u) != 0u;

        constexpr sampler lin(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 plateSample = plate.sample(lin, puv).rgb;
        float plateLum = dot(plateSample, float3(0.2126f, 0.7152f, 0.0722f));

        if (u.stratum == 0u) {
            // Native 4K plates already carry razor-sharp pixel detail: apply ultra-light CAS (~0.06) to avoid
            // double-sharpening halos while MetalFX-upscaled plates use balanced CAS (~0.12).
            float3 col = samplePlateCAS(plate, puv, u.plateSize, native4K ? 0.12f : 0.48f);

            // Subtle deterministic color mood shift for variants 0..7 without distorting plate realism.
            float mood = (float(u.variant) / 7.0f - 0.5f) * 0.06f;
            col = sat3(col * float3(1.0f + mood, 1.0f + mood * 0.25f, 1.0f - mood));

            // Normal-estimated directional relighting driven by live Light angle slider.
            float2 step = 2.0f / max(u.plateSize, float2(1.0f));
            float lx = dot(plate.sample(lin, puv + float2(step.x, 0.0f)).rgb - plate.sample(lin, puv - float2(step.x, 0.0f)).rgb,
                           float3(0.2126f, 0.7152f, 0.0722f));
            float ly = dot(plate.sample(lin, puv - float2(0.0f, step.y)).rgb - plate.sample(lin, puv + float2(0.0f, step.y)).rgb,
                           float3(0.2126f, 0.7152f, 0.0722f));
            float3 N = normalize(float3(-lx * 3.8f, -ly * 3.8f, 1.0f));
            float3 L = normalize(float3(u.lightDir.x, u.lightDir.y, 0.85f));
            float relight = clamp(dot(N, L) - 0.65f, -0.18f, 0.20f);
            float keyWash = dot(uv - 0.5f, u.lightDir) * (lightTheme ? 0.055f : 0.095f);
            col = sat3(col * (1.0f + relight * (lightTheme ? 0.22f : 0.42f) + keyWash));

            // Apply luminance-preserving split-toning only when user customizes colours away from defaults.
            float delta = length(u.baseColor.rgb - u.defaultBase.rgb)
                + length(u.toneColor.rgb - u.defaultTone.rgb)
                + length(u.accentColor.rgb - u.defaultAccent.rgb);
            if (delta > 0.018f) {
                float lum = dot(col, float3(0.2126f, 0.7152f, 0.0722f));
                float3 customGrade = mix(u.baseColor.rgb, u.toneColor.rgb, smoothstep(0.0f, 0.65f, lum));
                customGrade = mix(customGrade, u.accentColor.rgb, smoothstep(0.55f, 1.0f, lum) * 0.65f);
                float strength = sat(delta * 0.45f) * 0.42f;
                col = sat3(mix(col, customGrade * (0.45f + 0.95f * lum), strength));
            }

            // Very light anti-banding IGN micro-dither (preserves natural plate texture).
            writePixel(out, gid, col, 1.0f, u.seed, 0.0022f);
            return;
        }

        // Translucent 1:1 Retina atmospheric and specular strata (zero opaque subject ghosting!).
        // worldIdx: 0=thar, 1=taj, 2=khadi, 3=kolar, 4=kintsugi, 5=borealis, 6=horizon, 7=spiti, 8=citadel, 9=caustic, 10=matcha, 11=limestone
        if (u.stratum == 1u) {
            float3 col = float3(0.0f);
            float alpha = 0.0f;
            if (u.worldIdx == 0u || u.worldIdx == 1u || u.worldIdx == 7u) {
                // Thar / Taj / Spiti: gossamer drifting atmospheric mist or dusk haze near horizon.
                float bandY = u.worldIdx == 1u ? 0.22f : (u.worldIdx == 0u ? 0.34f : 0.26f);
                float mist = exp(-pow((uv.y - bandY) * 6.5f, 2.0f))
                    * smoothstep(0.32f, 0.85f, fbm(float2(uv.x * aspect * 2.2f + vf * 1.9f, uv.y * 5.0f), 4));
                col = mix(u.toneColor.rgb, u.accentColor.rgb, 0.34f);
                alpha = mist * 0.14f;
            } else if (u.worldIdx == 5u) {
                // Borealis: subtle translucent upper emerald-cyan geomagnetic veil.
                float veil = exp(-pow((uv.y - 0.56f) * 4.2f, 2.0f))
                    * smoothstep(0.38f, 0.88f, fbm(float2(uv.x * aspect * 5.5f + vf, uv.y * 1.2f), 4));
                col = mix(u.accentColor.rgb, float3(0.36f, 0.72f, 0.92f), 0.35f);
                alpha = veil * 0.10f;
            } else if (u.worldIdx == 6u) {
                // Horizon: razor horizon datum hairline and celestial arc.
                float hy = 0.50f;
                float datum = exp(-abs(uv.y - hy) / max(pxW * 0.9f, 1e-4f));
                float r = length(float2((uv.x - 0.5f) * aspect, uv.y - hy));
                float arc = exp(-abs(r - 0.32f) / max(pxW * 0.9f, 1e-4f)) * step(hy, uv.y);
                col = u.accentColor.rgb;
                alpha = sat(datum * 0.18f + arc * 0.06f);
            } else if (u.worldIdx == 3u || u.worldIdx == 2u || u.worldIdx == 4u) {
                // Kolar / Khadi / Kintsugi: soft raking studio key sheen aligned with Light angle.
                float2 lp = float2(0.5f + 0.42f * u.lightDir.x, 0.5f + 0.42f * u.lightDir.y);
                float sheen = exp(-dot(uv - lp, uv - lp) * 2.2f);
                col = u.accentColor.rgb * 0.75f;
                alpha = sheen * (u.worldIdx == 2u ? 0.08f : 0.07f);
            } else if (u.worldIdx == 9u) {
                // Caustic: soft secondary optical shimmer drifting with pointer parallax.
                float wisp = exp(-pow(uv.y - 0.5f + sin(uv.x * 4.2f + vf) * 0.14f, 2.0f) * 32.0f);
                col = mix(float3(0.28f, 0.68f, 0.96f), u.accentColor.rgb, uv.x);
                alpha = wisp * 0.08f;
            } else {
                // Matcha / Limestone: quiet diagonal morning shoji / museum skylight wash.
                float diag = dot(uv - 0.5f, -u.lightDir);
                col = u.toneColor.rgb;
                alpha = smoothstep(-0.35f, 0.65f, diag) * 0.08f;
            }
            writePixel(out, gid, col, alpha, u.seed ^ 41u, 0.0015f);
            return;
        }

        // Stratum 2 (near foreground micro-glints, pinpoint stars, fiducials, vignette).
        float3 col = float3(0.0f);
        float alpha = 0.0f;
        if (u.worldIdx == 1u || u.worldIdx == 5u || u.worldIdx == 7u) {
            // Subtle crisp 1:1 Retina pinpoint stars strictly in dark sky regions.
            float skyGate = smoothstep(0.18f, 0.04f, plateLum) * smoothstep(0.32f, 0.68f, uv.y);
            float3 st = starField(uv, aspect, vf + 13.0f, 38.0f, skyGate * 0.42f);
            col = st;
            alpha = sat(max(st.r, max(st.g, st.b)) * 1.4f);
        } else if (u.worldIdx == 0u) {
            // Thar: clean twilight edge vignette (real dune plate carries natural sand grain without synthetic dots).
            float vig = smoothstep(0.36f, 0.90f, length((uv - 0.5f) * float2(1.10f, 1.0f)));
            col = u.baseColor.rgb * 0.45f;
            alpha = vig * 0.18f;
        } else if (u.worldIdx == 3u || u.worldIdx == 4u) {
            // Kolar & Kintsugi (inverseParallax): 24K micro-crystalline glints strictly on bright gold veins/seams!
            float goldMask = smoothstep(0.08f, 0.22f, plateSample.r - plateSample.b) * smoothstep(0.18f, 0.45f, plateLum);
            float micro = pow(sat(vnoise(float2(uv.x * aspect * 110.0f + vf * 5.0f, uv.y * 110.0f))), 11.0f);
            col = mix(u.accentColor.rgb, float3(1.0f, 0.96f, 0.82f), 0.60f);
            alpha = sat(goldMask * micro * 0.78f);
        } else if (u.worldIdx == 2u) {
            // Khadi: subtle gallery vignette framing the macro indigo weave.
            float vig = smoothstep(0.32f, 0.86f, length((uv - 0.5f) * float2(1.15f, 1.0f)));
            col = u.baseColor.rgb * 0.4f;
            alpha = vig * 0.22f;
        } else if (u.worldIdx == 6u) {
            // Horizon: razor 1:1 Retina survey fiducial crosshairs in foreground margin.
            float tick = 0.008f;
            for (int ix = 1; ix <= 4; ++ix) {
                float px = float(ix) * 0.20f;
                float py = 0.12f;
                float2 dp = float2((uv.x - px) * aspect, uv.y - py);
                float hBar = aaMask(max(abs(dp.y) - pxW * 0.55f, abs(dp.x) - tick), pxW * 0.5f);
                float vBar = aaMask(max(abs(dp.x) - pxW * 0.55f, abs(dp.y) - tick), pxW * 0.5f);
                alpha = max(alpha, max(hBar, vBar) * 0.30f);
            }
            col = u.accentColor.rgb;
        } else if (u.worldIdx == 9u) {
            // Caustic (inverseParallax): delicate prism sparkle on bright caustic intersections.
            float bright = smoothstep(0.28f, 0.72f, plateLum);
            float gl = pow(sat(vnoise(float2(uv.x * aspect * 95.0f + vf, uv.y * 95.0f))), 10.0f);
            col = mix(float3(0.85f, 0.94f, 1.0f), u.accentColor.rgb, 0.35f);
            alpha = bright * gl * 0.48f;
        } else {
            // Matcha / Limestone: subtle diagonal edge daylight feather.
            float vig = smoothstep(0.38f, 0.88f, length(uv - 0.5f));
            col = u.toneColor.rgb;
            alpha = vig * 0.06f;
        }
        writePixel(out, gid, col, alpha, u.seed ^ 97u, 0.0012f);
    }
    """#

// MARK: - CanvasView Background, Grid, Dither & Pour Integration

private var spreads: [CALayer] = []
private var inkLook = ("", false, false)
private weak var bgHookOwner: CanvasView?
private var bgPointerMonitor: Any?
private var worldPlanesReady: (key: String, planes: [Backgrounds.ParallaxPlane])?
private struct DitherHostEntry {
    weak var bg: CALayer?
    let host: CAReplicatorLayer
    let row: CAReplicatorLayer
    let cell: CALayer
}
private var ditherHosts: [ObjectIdentifier: DitherHostEntry] = [:]
private var lastGridScale: CGFloat = 0
private var gridGen = 0

extension CanvasView {
    /// Built once in init. Under the world: base colour, gradients, multi-plane Retina world or texture, Glass dim,
    /// full-Retina anti-banding dither, grid, and vignette.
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
        installDitherLayer()
        Backgrounds.registerPrimaryParallaxHost(backdrop)
        gridHost.addSublayer(gridRows)
        dim.backgroundColor = NSColor.black.cgColor
        vignette.type = .radial
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.21, y: 1.21)
        vignette.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor(white: 0, alpha: 0.45).cgColor]
        vignette.locations = [0, 0.35, 1]
        layer?.insertSublayer(bg, at: 0)
        Backgrounds.syncParallaxSettings()
        installBackgroundHooks()
    }

    private func installDitherLayer() {
        ditherHosts = ditherHosts.filter { $0.value.bg != nil }
        let id = ObjectIdentifier(bg)
        guard ditherHosts[id] == nil else { return }
        let still = Chrome.still("position", "bounds", "contents", "opacity", "hidden", "transform")
        let rows = CAReplicatorLayer()
        let row = CAReplicatorLayer()
        let cell = CALayer()
        for l in [rows, row, cell] {
            l.anchorPoint = .zero
            l.actions = still
        }
        rows.frame = bounds
        rows.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        rows.addSublayer(row)
        row.addSublayer(cell)
        bg.insertSublayer(rows, below: gridHost)
        ditherHosts[id] = DitherHostEntry(bg: bg, host: rows, row: row, cell: cell)
    }

    private func updateDitherLayer(for th: Theme, backing: CGFloat) {
        guard let entry = ditherHosts[ObjectIdentifier(bg)] else { return }
        let want = th.name != "Void" && th.name != "Halftone" && !th.multiPlane
        entry.host.isHidden = !want
        guard want, bounds.width > 0, bounds.height > 0, let img = Backgrounds.ditherTile() else { return }
        let ptSide = CGFloat(img.width) / max(backing, 1)
        entry.cell.bounds = CGRect(origin: .zero, size: CGSize(width: ptSide, height: ptSide))
        entry.cell.contents = img
        entry.cell.contentsScale = backing
        entry.cell.magnificationFilter = .nearest
        entry.row.instanceCount = Int((bounds.width / ptSide).rounded(.up)) + 1
        entry.row.instanceTransform = CATransform3DMakeTranslation(ptSide, 0, 0)
        entry.host.instanceCount = Int((bounds.height / ptSide).rounded(.up)) + 1
        entry.host.instanceTransform = CATransform3DMakeTranslation(0, ptSide, 0)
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
                if !calm, self.inside == nil, self.modal == nil,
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
        var th = chosen.name == "Glass" && solidMaterials ? Theme.named("Graphite") : chosen
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let variant = s.bgVariantIndex
        let lightAngle = s.bgLightAngle(for: th)

        if th.bitmap {
            let at = th.name == "Halftone" ? s.halftoneAt : .zero
            let cell = s.halftoneCell
            let size = bounds.size
            let key: String
            if th.texture != nil {
                key = "\(th.name) \(tint)"
            } else if th.multiPlane {
                let bleed = Backgrounds.parallaxBleed(for: bounds)
                let envSize = CGSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
                key =
                    "\(th.name) \(tint) v\(variant) a\(Int(lightAngle.rounded())) "
                    + "\(Int(envSize.width))x\(Int(envSize.height))@\(Int(backing))x"
            } else {
                let vTag = variant == 0 ? "" : " v\(variant)"
                key =
                    "\(th.name) \(tint)\(vTag) \(Int(size.width))x\(Int(size.height))"
                    + (th.name == "Halftone" ? " \(cell) @\(Int(backing))x \(at.x),\(at.y)" : " @\(Int(backing))x")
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
                let bleed = Backgrounds.parallaxBleed(for: bounds)
                let renderSize =
                    t.multiPlane
                    ? CGSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
                    : size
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
                        let img = Backgrounds.backdrop(
                            t, size: size, shoot: shoot, at: at, cell: cell,
                            scale: backing, variant: variant, lightAngle: lightAngle)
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
            f.minificationFilter = .trilinear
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
        layer?.backgroundColor = th.base.cgColor
        glow.isHidden = false
        glow.locations = nil
        vignette.isHidden = !s.bool(.depth) || calm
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
            backdrop.minificationFilter = .trilinear
            if !th.multiPlane {
                worldPlanesReady = nil
                if !th.bitmap {
                    picture = nil
                    picKey = nil
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.pour) {
                    if !Settings.shared.theme.multiPlane { Backgrounds.clearActiveWorld() }
                }
            }
        }

        putTexture(th)
        updateDitherLayer(for: th, backing: backing)
        dim.isHidden = th.name != "Glass"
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
        cell.minificationFilter = .trilinear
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
            old.sublayers?.forEach { $0.contents = nil }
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
        guard Settings.shared.bool(.ripple), !calm, !gridRows.isHidden, let cell = gridPictures[gridStep],
            let c = Backgrounds.context(Int(2 * R.radius * k), Int(2 * R.radius * k))
        else { return }
        c.scaleBy(x: k, y: k)
        c.translateBy(x: R.radius - p.x, y: R.radius - p.y)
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
            l.rasterizationScale = k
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
    func endRipple() {
        guard let h = rippleHost else { return }
        rippleHost = nil
        h.removeFromSuperlayer()
        h.sublayers?.forEach { $0.contents = nil }
        h.sublayers = nil
        gridHost.mask = nil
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

    // Crisp Retina grid: baked at `backing` scale with `contentsScale = backing` and trilinear filtering.
    func layoutGrid() {
        guard bounds.width > 0, !gridRows.isHidden else { return }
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
                } else {
                    gridStep = i
                    let g = gridLook
                    gridPictures[i] = CanvasView.renderGridTile(
                        step: i, style: g.style, color: g.color, minor: g.minor, major: g.major, backing: backing)
                    gridCell.contents = gridPictures[i]
                    gridCell.contentsScale = backing
                    gridCell.magnificationFilter = .linear
                    gridCell.minificationFilter = .trilinear
                }
            } else {
                gridStep = i
                gridCell.contents = gridPictures[i]
                gridCell.contentsScale = backing
                gridCell.magnificationFilter = .linear
                gridCell.minificationFilter = .trilinear
            }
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

    func layoutDepth() {
        let u = Float(min(max(log(cam.scale / 0.2) / log(5), 0), 1))
        if !vignette.isHidden, abs(vignette.opacity - (1 - u)) > 0.004 { vignette.opacity = 1 - u }
        if !wideGlow.isHidden, abs(glow.opacity - u) > 0.004 { glow.opacity = u }
        if !dim.isHidden, abs(dim.opacity - (0.2 + 0.3 * u)) > 0.004 { dim.opacity = 0.2 + 0.3 * u }

        if backdrop.sublayers?.isEmpty == false {
            let depthOn = Backgrounds.cachedDepthEnabled && !calm
            let inMotion = fly != nil || steering != nil
            let rawPtr = (!inMotion && window != nil && bounds.width > 1) ? viewPoint(seenAt) : nil
            let ptr =
                rawPtr.map {
                    CGPoint(
                        x: min(max($0.x / max(bounds.width, 1), 0), 1),
                        y: min(max($0.y / max(bounds.height, 1), 0), 1))
                } ?? CGPoint(x: 0.5, y: 0.5)
            let strength = depthOn ? Backgrounds.cachedParallaxStrength : 0
            Backgrounds.applyParallax(
                in: backdrop, cameraOffset: cam.offset, scale: cam.scale,
                pointer: ptr, intensity: strength, calm: !depthOn, snapToPixels: !inMotion)
        }
    }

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
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        updateDitherLayer(for: Settings.shared.theme, backing: backing)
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
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        gridPictures = [:]
        lastGridScale = 0
        gridP = -1
        layoutGrid()
        if Settings.shared.theme.bitmap, !systemAsleep, !lidClosed(), !stageIDs.contains(CGMainDisplayID()) {
            applyTheme(animated: false)
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if Settings.shared.theme.bitmap, !systemAsleep, !lidClosed(), !stageIDs.contains(CGMainDisplayID()) {
            applyTheme(animated: false)
        }
    }

    func glassAgain() {
        guard Settings.shared.theme.name == "Glass", !solidMaterials else { return }
        guard fly == nil, steering == nil, drag == nil else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.glassAgain() }
        }
        wallStale = true
        picKey = nil
        picWanted = nil
        applyTheme()
    }
}

#if HOOKS
    func worldsCheck() {
        // 1. All 24 canonical themes, backward-compatible renamed aliases, categories, and light classification.
        assert(Theme.all.count == 24, "24 studio themes: got \(Theme.all.count)")
        let expectedNames = [
            "Graphite", "Blueprint", "Dusk", "Ember", "Tide", "Dawn",
            "Topo", "Wave", "Halftone", "Glass", "Void", "Paper",
            "Thar", "Taj", "Khadi", "Kolar", "Kintsugi", "Borealis",
            "Horizon", "Spiti", "Citadel", "Caustic", "Matcha", "Limestone",
        ]
        assert(Theme.all.map(\.name) == expectedNames, "all 24 worlds present in canonical order")
        for (legacy, modern) in [
            ("drafting", "Blueprint"), ("aurora", "Dusk"),
            ("yamuna", "Taj"), ("mehtab", "Taj"), ("taj mahal", "Taj"),
            ("gridline", "Horizon"), ("monolith", "Citadel"), ("prism", "Caustic"),
        ] {
            assert(Theme.find(legacy)?.name == modern, "legacy id \(legacy) resolves to \(modern)")
        }
        for cat in ThemeCategory.allCases {
            assert(!cat.displayName.isEmpty, "ThemeCategory.\(cat) has displayName")
            assert(Theme.all.contains { $0.category == cat }, "ThemeCategory.\(cat) is populated")
        }
        assert(
            Theme.all.filter(\.light).allSatisfy { $0.category == .light }
                && Theme.all.filter { $0.category == .light }.allSatisfy(\.light),
            "every light theme is categorized under .light and vice versa")

        // 2. Custom tint WCAG AA >= 4.5:1 enforcement across every colourable theme.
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

        // 3. Native-Retina 4K plane resolution (NO 1360p cap!), cropped strata, determinism, and variants.
        Backgrounds.clearCache()
        assert(Backgrounds.cachedBytes == 0, "clearCache empties all world and swatch caches")

        let hiRes = Backgrounds.planes(.named("Taj"), size: CGSize(width: 1728, height: 1117), variant: 0, scale: 2)
        assert(
            hiRes.count == 3 && hiRes[0].image.width >= 3456 && hiRes[0].image.height >= 2234,
            "Taj renders native 4K Retina planes without 1360px cap (got \(hiRes.first.map { "\($0.image.width)x\($0.image.height)" } ?? "nil"))"
        )
        // Unaligned row-stride regression (937 * 4 = 3748 vs CGContext 64-byte aligned 3776).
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
        for th in Theme.all where th.multiPlane {
            let p = Backgrounds.planes(th, size: sampleSize, variant: 0)
            assert(p.count == 3, "\(th.name) renders 3 parallax strata")
            assert(p[0].depth < p[1].depth && p[1].depth < p[2].depth, "\(th.name) strata ordered far -> mid -> near")
        }

        let thar = Theme.named("Thar")
        if let a0 = Backgrounds.backdrop(thar, size: sampleSize, variant: 0)?.dataProvider?.data as Data?,
            let b0 = Backgrounds.backdrop(thar, size: sampleSize, variant: 0)?.dataProvider?.data as Data?,
            let v3 = Backgrounds.backdrop(thar, size: sampleSize, variant: 3)?.dataProvider?.data as Data?
        {
            assert(a0 == b0, "variant 0 is bit-for-bit deterministic")
            assert(a0 != v3, "variants 0 and 3 produce distinct dune compositions")
        } else {
            assertionFailure("Thar backdrop images were not generated")
        }

        let citadel = Theme.named("Citadel")
        if let l45 = Backgrounds.backdrop(citadel, size: sampleSize, variant: 1, lightAngle: 45)?.dataProvider?.data
            as Data?,
            let l225 = Backgrounds.backdrop(citadel, size: sampleSize, variant: 1, lightAngle: 225)?.dataProvider?.data
                as Data?
        {
            assert(l45 != l225, "Citadel raymarched shadows respond to lightAngle")
        } else {
            assertionFailure("Citadel backdrop images were not generated")
        }

        // All 24 themes render crisp 2x swatches without populating activeWorld or invoking 4K MetalFX upscaling.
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

        // Regression checks for Themes, Energy, and SolidStageWindow invariants.
        assert(Gradient.parse("#112233,#445566,#778899,nan") == nil, "Gradient.parse rejects NaN angle")
        assert(Gradient.parse("#112233,#445566,#778899,inf") == nil, "Gradient.parse rejects infinite angle")
        assert(Gradient.parse("#112233,#445566,#778899,-45")?.angle == 315, "Gradient.parse wraps negative angle")
        let nanDelta = EnergyTracker.delta(prev: EnergySnapshot(), cur: EnergySnapshot(), dt: .nan)
        assert(nanDelta.cpuPct == 0 && nanDelta.wakeupsPerSec == 0, "EnergyTracker.delta guards non-finite dt")
        let lidWin = SolidStageWindow(level: .init(rawValue: 2), color: .black)
        assert(
            lidWin.isOpaque && lidWin.ignoresMouseEvents && !lidWin.hasShadow
                && lidWin.contentView?.wantsUpdateLayer == true && lidWin.contentView?.layer?.contents == nil,
            "SolidStageWindow uses zero-bitmap opaque CALayer backing")
        lidWin.backgroundColor = .white
        assert(lidWin.contentView?.layer?.backgroundColor != nil, "SolidStageWindow forwards backgroundColor to layer")
        lidWin.close()
        Backgrounds.markActiveWorldVolatile()

        // 4. Retina-parallel parallax invariants: m34 == 0 (zero oblique tilt blur), monotonic shift, inverse glint, calm identity.
        let host = CALayer()
        host.bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let kolarPlanes = Backgrounds.planes(.named("Kolar"), size: sampleSize, variant: 0)
        assert(kolarPlanes[2].inverseParallax, "Kolar specular glint stratum uses inverseParallax")
        Backgrounds.attachParallaxPlanes(
            kolarPlanes, in: host, bounds: host.bounds, backingScale: 2, parallaxStrength: 1.0)
        assert(host.sublayers?.count == 3, "attachParallaxPlanes installs 3 plane sublayers")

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
        assert(
            abs(subs[1].transform.m41) > abs(subs[0].transform.m41),
            "mid plane shifts further than far plane")
        assert(
            subs[2].transform.m41 * subs[1].transform.m41 < 0,
            "inverseParallax specular stratum moves opposite mid plane")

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
