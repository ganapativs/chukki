// Presenter: the pictures of the window you work in go from the capture to your screen through a Metal layer, with
// no Core Animation commit. As a layer's contents, committed in time, the window server showed only 3 of 4 of them
// (Chrome 118, canvas 118, display 95 a second). A 3-vertex fullscreen-triangle render pass with framebufferOnly = true
// and isOpaque = true enables Apple Silicon lossless framebuffer compression (DCC) and direct-to-display scanout.
import AppKit
import CoreMedia
import IOSurface
import Metal
import simd

final class Presenter {
    private struct CropUniforms {
        var origin: SIMD2<Float>
        var size: SIMD2<Float>
        var pixelOrigin: SIMD2<UInt32>
        var exact: UInt32
        var pad: UInt32 = 0
    }

    private static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;
        struct VOut {
            float4 pos [[position]];
            float2 uv;
        };
        struct CropUniforms {
            float2 origin;
            float2 size;
            uint2 pixelOrigin;
            uint exact;
            uint pad;
        };
        vertex VOut presenter_vs(uint vid [[vertex_id]], constant CropUniforms &u [[buffer(0)]]) {
            float2 p = float2((vid == 1) ? 2.0 : 0.0, (vid == 2) ? 2.0 : 0.0);
            VOut o;
            o.pos = float4(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0);
            o.uv = u.origin + p * u.size;
            return o;
        }
        fragment half4 presenter_fs(
            VOut in [[stage_in]], texture2d<half> tex [[texture(0)]], constant CropUniforms &u [[buffer(0)]]) {
            if (u.exact != 0) {
                uint2 coord = min(uint2(in.pos.xy) + u.pixelOrigin, uint2(tex.get_width() - 1, tex.get_height() - 1));
                return half4(tex.read(coord).rgb, 1.0h);
            }
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            return half4(tex.sample(s, in.uv).rgb, 1.0h);
        }
        """

    static let device = MTLCreateSystemDefaultDevice(), queue = device?.makeCommandQueue()
    private static let pipeline: MTLRenderPipelineState? = {
        guard let device,
            let lib = try? device.makeLibrary(source: shaderSource, options: nil),
            let vs = lib.makeFunction(name: "presenter_vs"),
            let fs = lib.makeFunction(name: "presenter_fs")
        else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: desc)
    }()

    /// Precompiles the Metal pipeline off the main thread at startup so the first focus entry never stalls a tick.
    static func warmPipeline() {
        guard device != nil else { return }
        DispatchQueue.global(qos: .utility).async { _ = pipeline }
    }

    /// Fixed-capacity LRU cache of zero-copy IOSurface MTLTexture wrappers (work queue only), sized to the
    /// active 120 Hz SCStream pool (8 surfaces) for ~100% hit rate while dropping retired-dimension pools
    /// immediately on resize or LOD change so old surfaces never pin phys_footprint.
    struct TexLRU {
        private var entries: [(id: IOSurfaceID, tex: MTLTexture)] = []
        private var cachedSize: (w: Int, h: Int) = (0, 0)
        static let capacity = 8
        var count: Int { entries.count }

        mutating func get(id: IOSurfaceID, width: Int, height: Int, surfaceRef: IOSurfaceRef) -> MTLTexture? {
            if cachedSize.w != width || cachedSize.h != height {
                entries.removeAll(keepingCapacity: false)
                cachedSize = (width, height)
                return nil
            }
            for i in entries.indices where entries[i].id == id {
                let hit = entries[i].tex
                if hit.width == width, hit.height == height, hit.pixelFormat == .bgra8Unorm,
                    let backing = hit.iosurface, CFEqual(backing, surfaceRef)
                {
                    if i != 0 {
                        let item = entries.remove(at: i)
                        entries.insert(item, at: 0)
                    }
                    return hit
                } else {
                    entries.remove(at: i)
                    return nil
                }
            }
            return nil
        }

        mutating func insert(id: IOSurfaceID, tex: MTLTexture) {
            if cachedSize.w != tex.width || cachedSize.h != tex.height {
                entries.removeAll(keepingCapacity: false)
                cachedSize = (tex.width, tex.height)
            }
            entries.removeAll { $0.id == id }
            entries.insert((id, tex), at: 0)
            if entries.count > Self.capacity {
                entries.removeLast(entries.count - Self.capacity)
            }
        }

        mutating func removeAll() {
            entries.removeAll(keepingCapacity: false)
            cachedSize = (0, 0)
        }
    }

    let layer = CAMetalLayer()
    private let work = DispatchQueue(label: "chukki.present", qos: .userInteractive), lock = NSLock()
    private var next: (IOSurface, CGRect, CMSampleBuffer?)?, busy = false, onScreen = false, stopped = false
    private var inFlight = 0, workDrained = false, tornDownOnMain = false
    private var texCache = TexLRU()
    private let desc: MTLTextureDescriptor = {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        return d
    }()
    // Reused on `work` serial queue so 120 Hz Metal presentation allocates zero MTLRenderPassDescriptors per frame.
    private let renderPass: MTLRenderPassDescriptor = {
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].loadAction = .dontCare
        p.colorAttachments[0].storeAction = .store
        return p
    }()
    deinit {
        lock.lock()
        let leftover = next
        next = nil
        stopped = true
        lock.unlock()
        leftover?.0.decrementUseCount()
        texCache.removeAll()
    }
    /// A picture of this layer has been on your screen. Until then the layer is clear.
    var live: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onScreen
    }

    /// Uses 3 drawables only during active AC ProMotion scroll; battery and non-scrolling paths use 2 to save ~27 MB.
    static func preferredDrawableCount(onBattery: Bool, activeScroll: Bool) -> Int {
        activeScroll && !onBattery ? 3 : 2
    }

    init?(_ size: CGSize, _ space: CGColorSpace?, maxDrawables: Int = 2) {
        guard let d = Presenter.device, Presenter.queue != nil, Presenter.pipeline != nil,
            size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
            size.width <= 16384, size.height <= 16384
        else { return nil }
        layer.device = d
        // Stay transparent until the first drawable has presented on screen so an empty Metal layer never flashes
        // over `t.layer.contents`; flips to `isOpaque = true` once `onScreen` becomes true for DCC/direct scanout.
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = size
        layer.maximumDrawableCount = max(2, min(3, maxDrawables))
        layer.allowsNextDrawableTimeout = true
        if let space { layer.colorspace = space }
        // Presenter targets the focused tile at on-screen resolution, so linear avoids per-frame GPU mipmap passes;
        // keep the -0.75 bias ready in case direct() switches to trilinear while zoomed below 60%.
        layer.minificationFilter = .linear
        layer.minificationFilterBias = -0.75
        layer.actions = Chrome.still("contents", "bounds", "position", "hidden", "opaque")
    }

    /// Adjusts CAMetalLayer drawable count when switching between active AC ProMotion scroll (3) and steady/battery (2).
    func setDrawableCount(_ count: Int) {
        let clamped = max(2, min(3, count))
        if layer.maximumDrawableCount != clamped { layer.maximumDrawableCount = clamped }
    }

    /// Target Metal drawable size in physical pixels. Keeps exact 1:1 `cropSize` for focused desktop tiles down to
    /// 85% scale so near-1:1 focus never suffers a double bilinear resample, while capping genuinely zoomed-out tiles
    /// or oversized full-screen video to on-screen pixel bounds with aspect ratio preserved.
    static func drawableTarget(cropSize: CGSize, shownPixels: CGSize, isPageFull: Bool) -> CGSize {
        guard cropSize.width > 0, cropSize.height > 0, shownPixels.width >= 1, shownPixels.height >= 1 else {
            return cropSize
        }
        let k = min(1, min(shownPixels.width / cropSize.width, shownPixels.height / cropSize.height))
        let threshold: CGFloat = isPageFull ? 0.99 : 0.85
        guard k < threshold else { return cropSize }
        return CGSize(
            width: max(1, (cropSize.width * k).rounded()),
            height: max(1, (cropSize.height * k).rounded()))
    }

    /// Matches Tile.pickFilter: linear at >= 60% avoids GPU mipmap passes in focus while trilinear (-0.75 bias)
    /// keeps heavily zoomed-out Metal layers free of shimmer.
    static func filterForScale(shownWidth: CGFloat, drawableWidth: CGFloat) -> CALayerContentsFilter {
        drawableWidth > 0 && shownWidth >= 0.6 * drawableWidth ? .linear : .trilinear
    }
    /// Main thread. Stops pending draws, releases any queued IOSurface use count, detaches the layer immediately,
    /// and waits for both `work` and any in-flight GPU command buffers to finish before shrinking `drawableSize` and
    /// clearing `layer.device` so Metal never tries to present a drawable after `device = nil`.
    func teardown() {
        lock.lock()
        stopped = true
        onScreen = false
        let leftover = next
        next = nil
        lock.unlock()
        leftover?.0.decrementUseCount()
        // Never mutate `layer.contents` on a CAMetalLayer (CoreAnimation logs an API error on every write).
        layer.removeFromSuperlayer()
        work.async { [self] in
            texCache.removeAll()
            lock.lock()
            workDrained = true
            let shouldRelease = inFlight == 0 && !tornDownOnMain
            if shouldRelease { tornDownOnMain = true }
            lock.unlock()
            if shouldRelease { finishLayerTeardownOnMain() }
        }
    }
    private func finishLayerTeardownOnMain() {
        let deadLayer = layer
        DispatchQueue.main.async {
            deadLayer.drawableSize = CGSize(width: 1, height: 1)
            deadLayer.device = nil
        }
    }
    /// Any thread (main or `.userInteractive` capture queue). Renders `crop` (pixels from top-left) into the
    /// layer's drawable. The wait for a free drawable runs on `work`; a waiting picture gives way to a newer one.
    func show(_ s: IOSurface, from crop: CGRect, sampleBuffer: CMSampleBuffer? = nil) {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        s.incrementUseCount()  // the stream must not draw into it while it waits or is sampled
        let old = next
        let go = !busy
        next = (s, crop, sampleBuffer)
        busy = true
        lock.unlock()
        old?.0.decrementUseCount()
        if go { work.async { [weak self] in self?.draw() } }
    }
    private func texture(for s: IOSurface) -> MTLTexture? {
        let sid = IOSurfaceGetID(s)
        let ref = unsafeBitCast(s, to: IOSurfaceRef.self)
        if let hit = texCache.get(id: sid, width: s.width, height: s.height, surfaceRef: ref) {
            return hit
        }
        if desc.width != s.width || desc.height != s.height {
            desc.width = s.width
            desc.height = s.height
        }
        guard let tex = Presenter.device?.makeTexture(descriptor: desc, iosurface: s, plane: 0) else { return nil }
        texCache.insert(id: sid, tex: tex)
        return tex
    }
    private func draw() {
        autoreleasepool {
            lock.lock()
            let earlyStop = stopped
            if earlyStop {
                let n = next
                next = nil
                busy = false
                lock.unlock()
                n?.0.decrementUseCount()
                return
            }
            lock.unlock()
            let d = layer.nextDrawable()
            lock.lock()
            let isStopped = stopped
            let n = next
            next = nil
            busy = false
            lock.unlock()  // the newest one, taken after the wait
            guard let (s, crop, sb) = n else { return }
            guard !isStopped, s.width > 0, s.height > 0, s.bytesPerRow >= s.width * 4,
                s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241
            else { return s.decrementUseCount() }
            guard let d, d.texture.width > 0, d.texture.height > 0,
                let pipeline = Presenter.pipeline,
                let from = texture(for: s),
                let b = Presenter.queue?.makeCommandBuffer()
            else { return s.decrementUseCount() }
            let sw = CGFloat(s.width)
            let sh = CGFloat(s.height)
            let cx = min(max(0, crop.origin.x.isFinite ? crop.origin.x : 0), sw - 1)
            let cy = min(max(0, crop.origin.y.isFinite ? crop.origin.y : 0), sh - 1)
            let cw = min(max(1, crop.width.isFinite ? crop.width : sw), sw - cx)
            let ch = min(max(1, crop.height.isFinite ? crop.height : sh), sh - cy)
            renderPass.colorAttachments[0].texture = d.texture
            defer { renderPass.colorAttachments[0].texture = nil }
            guard let e = b.makeRenderCommandEncoder(descriptor: renderPass) else { return s.decrementUseCount() }
            let isExact =
                d.texture.width == Int(cw.rounded()) && d.texture.height == Int(ch.rounded())
                && abs(cx - cx.rounded()) < 1e-3 && abs(cy - cy.rounded()) < 1e-3
                && abs(cw - cw.rounded()) < 1e-3 && abs(ch - ch.rounded()) < 1e-3
            var uniforms = CropUniforms(
                origin: SIMD2<Float>(Float(cx / sw), Float(cy / sh)),
                size: SIMD2<Float>(Float(cw / sw), Float(ch / sh)),
                pixelOrigin: SIMD2<UInt32>(UInt32(cx.rounded()), UInt32(cy.rounded())),
                exact: isExact ? 1 : 0)
            e.setRenderPipelineState(pipeline)
            e.setVertexBytes(&uniforms, length: MemoryLayout<CropUniforms>.stride, index: 0)
            e.setFragmentBytes(&uniforms, length: MemoryLayout<CropUniforms>.stride, index: 0)
            e.setFragmentTexture(from, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
            lock.lock()
            if stopped {
                lock.unlock()
                return s.decrementUseCount()
            }
            inFlight += 1
            lock.unlock()
            b.addCompletedHandler { [self, sb] cb in
                _ = sb
                s.decrementUseCount()
                if cb.status == .error, let err = cb.error {
                    log("presenter: Metal render error: \(err.localizedDescription)")
                }
                lock.lock()
                inFlight -= 1
                let shouldRelease = stopped && workDrained && inFlight == 0 && !tornDownOnMain
                if shouldRelease { tornDownOnMain = true }
                lock.unlock()
                if shouldRelease { finishLayerTeardownOnMain() }
            }
            // Skip allocating 120 presented-handler closures/s once onScreen is established and Debug Mode is off.
            if !live || Perf.on {
                d.addPresentedHandler { [weak self] d in
                    if Perf.on, d.presentedTime > 0 { Perf.shared.shown(at: d.presentedTime, via: "metal") }
                    if let self, d.presentedTime > 0 {
                        self.lock.lock()
                        let becameLive = !self.stopped && !self.onScreen
                        if becameLive { self.onScreen = true }
                        self.lock.unlock()
                        if becameLive {
                            DispatchQueue.main.async { [weak self] in
                                guard let self, self.live else { return }
                                CATransaction.begin()
                                CATransaction.setDisableActions(true)
                                self.layer.isOpaque = true
                                CATransaction.commit()
                            }
                        }
                    }
                }
            }
            b.present(d)
            b.commit()
        }
    }
}

/// A 1x1 opaque black speck at origin (0, 0), marked as 1.2 times white. An XDR screen that shows something above
/// white fades its brightness for 2 to 3 seconds when that leaves the screen or comes back. A canvas with nothing
/// above white made that fade at each swipe in and out, and the window server dropped 3 to 4 times the frames in it
/// (measured). Using an opaque 1x1 layer eliminates alpha blending, async coalesced drawing avoids blocking
/// WindowServer notifications with `CATransaction.flush()`, and hiding during `solid(true)` Focus Direct scanout
/// reclaims ~15% WindowServer CPU while keeping XDR Space-swipe stability.
final class SteadyLight {
    static let level: CGFloat = 1.2
    let layer = CAMetalLayer()
    var wanted = false
    var screenID: CGDirectDisplayID = 0
    var activeSince: Double = 0
    private(set) var presented = false
    private var drawScheduled = false
    /// now: the level the screen has as the canvas comes into sight; maxPotential: the display's EDR headroom
    /// ceiling (<= 1.01 on SDR monitors); selfHolding: true when our own `SteadyLight.layer` is already presented and
    /// visible on screen, in which case `now <= level + 0.02` is self-reported and must not self-latch EDR.
    static func holds(
        now: CGFloat, lowPower: Bool, maxPotential: CGFloat = 2.0, selfHolding: Bool = false,
        onBattery: Bool = false
    ) -> Bool {
        guard !lowPower && !onBattery && maxPotential > 1.01 else { return false }
        if selfHolding { return now > level + 0.02 }
        return now > 1.01
    }
    init?() {
        guard #available(macOS 26.0, *), let device = Presenter.device, Presenter.queue != nil else { return nil }
        layer.device = device
        layer.isOpaque = true
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.preferredDynamicRange = .high
        layer.contentsHeadroom = Self.level
        layer.drawableSize = CGSize(width: 1, height: 1)
        layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        layer.zPosition = 9999
        layer.opacity = 1
        layer.actions = Chrome.still("hidden", "contents")
    }
    #if HOOKS
        func markPresentedForTest(screenID: CGDirectDisplayID = 0, activeSince: Double = 0) {
            presented = true
            self.screenID = screenID
            self.activeSince = activeSince
        }
    #endif
    /// Schedules one coalesced Metal clear-to-black draw asynchronously on main without synchronous
    /// `CATransaction.flush()`, so display/occlusion notifications never stall WindowServer.
    func draw() {
        guard !drawScheduled else { return }
        drawScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.drawScheduled = false
            guard self.wanted, !self.layer.isHidden, self.layer.superlayer != nil else { return }
            guard let d = self.layer.nextDrawable(), let b = Presenter.queue?.makeCommandBuffer() else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = d.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            b.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            b.present(d)
            b.commit()
            self.presented = true
        }
    }
}

extension CanvasView {
    private static var lastReportedPressure = false

    /// Pure rule: `SteadyLight` stays hidden only when not wanted or out of sight (never toggling off/on across
    /// transient Focus Mode `directTile` scroll sessions, which would trigger 2-3 s XDR brightness ramps and
    /// 120 Hz screen-change storms).
    static func shouldHideSteadyLight(wanted: Bool, outOfSight: Bool) -> Bool {
        !wanted || outOfSight
    }

    /// Reconciles `SteadyLight.layer.isHidden` against `wanted` and visibility without toggling during scrolling.
    func syncSteadyLightForDirectScanout() {
        guard let l = light else { return }
        let shouldHide = Self.shouldHideSteadyLight(wanted: l.wanted, outOfSight: outOfSight)
        if l.layer.isHidden != shouldHide {
            l.layer.isHidden = shouldHide
            if !shouldHide, !slidingIn {
                l.activeSince = CACurrentMediaTime()
                if !l.presented { l.draw() }
            }
        }
    }

    /// The canvas comes into sight. `now`: the screen's level.
    func steadyLight(
        now: CGFloat, lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        onBattery unplugged: Bool = onBattery()
    ) {
        if Self.shouldUnlidForSlide(
            slidingIn: slidingIn, hasLids: !lids.isEmpty, now: CACurrentMediaTime(), leftSpaceAt: leftSpaceAt)
        {
            unlidVisibleForSlide()
            settled = false
        }
        let screen = window?.screen
        let curScreenID = screen?.displayID ?? 0
        let maxPotential = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 2.0
        let tNow = CACurrentMediaTime()
        // Only treat the headroom as self-held when the window moved to a different display while our layer stayed
        // visible; on the same display, `1.20x` headroom is our own steady hold and must not self-disable at +0.55 s.
        let selfHolding =
            light != nil && light?.presented == true && light?.layer.isHidden == false
            && curScreenID != light?.screenID
        lastSteadyLightBattery = unplugged
        let on = SteadyLight.holds(
            now: now, lowPower: lowPower, maxPotential: maxPotential, selfHolding: selfHolding,
            onBattery: unplugged)
        let wantHidden = !on
        if lastSteadyLight == on, !on || (light != nil && light?.wanted == on && light?.layer.isHidden == wantHidden) {
            return
        }
        lastSteadyLight = on
        if on, light == nil, let l = SteadyLight() {
            light = l
            layer?.addSublayer(l.layer)
        }
        if let l = light {
            let wasHidden = l.layer.isHidden
            l.wanted = on
            l.screenID = curScreenID
            l.layer.isHidden = wantHidden
            if !wantHidden, !outOfSight, !slidingIn {
                if wasHidden || l.activeSince == 0 { l.activeSince = tNow }
                if !l.presented { l.draw() }
            }
        }
        log(String(format: "light: the screen is at %.2f times white, %@", now, on ? "held" : "not held"))
    }

    private func accumulateDirectStats(frames: Int, lastAt: Double, lagSum: Double, lagN: Int, lagMax: Double) {
        if lastAt > directAt { directAt = lastAt }
        directN += frames
        if frames > 0 {
            pacedTicks += frames
            self.lagSum += lagSum
            self.lagN += lagN
            self.lagMax = max(self.lagMax, lagMax)
        }
    }

    /// Pulls accumulated direct background fast-path frame counts and lag telemetry back to main without pinning
    /// a stale copy of the surface in `directLast` while `directFeed` already owns the pin.
    func syncDirectFromTile(_ t: Tile) {
        guard let stats = t.takeDirectStats() else { return }
        accumulateDirectStats(
            frames: stats.frames, lastAt: stats.lastAt, lagSum: stats.lagSum, lagN: stats.lagN, lagMax: stats.lagMax)
    }

    /// Returns the tile's newest presented surface and contentsRect, reading `Tile`'s direct Metal fast-path
    /// directly when armed so readers never observe a stale frame or pin an extra buffer in `directLast`.
    func latestSurface(for t: Tile) -> (Any?, CGRect) {
        if directTile === t {
            if let stats = t.takeDirectStats() {
                accumulateDirectStats(
                    frames: stats.frames, lastAt: stats.lastAt, lagSum: stats.lagSum, lagN: stats.lagN,
                    lagMax: stats.lagMax)
                if let s = stats.surface { return (s, stats.rect) }
            }
            return (directLast?.0 ?? t.layer.contents, directLast?.1 ?? t.layer.contentsRect)
        }
        return (t.layer.contents, t.layer.contentsRect)
    }

    /// Pure eligibility gate for triple-buffered Metal presentation: forbids activating or recreating a Metal layer
    /// during active camera flights, pans, or drags so shrinking overview flights never churn `CAMetalLayer` at 120 Hz.
    static func mayUseDirect(
        focused: Bool, flying: Bool, steering: Bool, dragging: Bool, lastMove: Double, now: Double
    ) -> Bool {
        focused && !flying && !steering && !dragging && lastMove <= now
    }

    /// True: the picture goes straight to your screen via Metal, and `t.layer.contents` is only copied on
    /// `endDirect()` (not every 1 s underneath the opaque Metal layer). Once live and steady, arms the direct
    /// background fast-path so `Tile`'s `.userInteractive` capture queue feeds `Presenter.show` without hopping
    /// through `Tile.paced`, the main thread, or the 4 ms `frameTimer`.
    func direct(
        _ t: Tile, _ s: IOSurface, crop: CGRect, rect: CGRect, sampleBuffer: CMSampleBuffer? = nil
    ) -> Bool {
        let now = CACurrentMediaTime()
        guard
            Self.mayUseDirect(
                focused: t === focus, flying: fly != nil, steering: steering != nil, dragging: drag != nil,
                lastMove: lastMove, now: now),
            t.sizing == nil, t.morphHold == nil, t.paused == nil,
            !t.closing, modal == nil, pageCover == nil, t.lod.fps >= effectiveMaxHz, crop.width.isFinite,
            crop.height.isFinite, crop.width > 0, crop.height > 0, crop.width <= 16384, crop.height <= 16384
        else {
            if directTile === t { endDirect(keep: false) }
            return false
        }
        if Tile.onDirectStats == nil {
            Tile.onDirectStats = { [weak self] id in
                guard let self, let dt = self.directTile, dt.id == id else { return }
                self.syncDirectFromTile(dt)
            }
        }
        // Keep non-interactive 24/30/60 fps video on zero-copy CALayer.contents (dt < 15 ms), while admitting
        // Chrome scrolling across occasional 16-33 ms paint/momentum frames (dt < 35 ms) into Metal.
        let scrolling = Tile.recentScroll(within: 0.5, now: now)
        let liveVideo = Self.shouldPromoteVideoToMetal(
            videoAt: t.videoAt, hasAudio: t.media == .audio, fps: t.rate, scrolling: scrolling)
        let activeMotion = scrolling || liveVideo
        let drawables = Presenter.preferredDrawableCount(
            onBattery: lastBatteryOn ?? onBattery(), activeScroll: scrolling)
        directRun = Self.directStep(
            run: directRun, dt: now - directAt, scrolling: scrolling, holdPause: activeMotion)
        let moves = Self.runs(directRun, activeMotion: activeMotion)
        directAt = now
        directN += 1
        // Keep exact 1:1 capture pixels for focused tiles so Presenter never double-resamples Retina text, while
        // still capping genuinely zoomed-out tiles (< 85%) and oversized full-screen video to on-screen pixel bounds.
        var targetSize = crop.size
        var shownWidthPx: CGFloat = crop.width
        if let screen = window?.screen ?? NSScreen.main {
            let scale = max(window?.backingScaleFactor ?? screen.backingScaleFactor, 1)
            let isPageFull = page?.id == t.id
            let shown = isPageFull ? bounds.size : cam.toView(t.layer.frame).size
            let shownPixels = CGSize(width: (shown.width * scale).rounded(), height: (shown.height * scale).rounded())
            shownWidthPx = shownPixels.width
            targetSize = Presenter.drawableTarget(
                cropSize: crop.size, shownPixels: shownPixels, isPageFull: isPageFull)
        }
        if directTile !== t || presenter?.layer.drawableSize != targetSize {
            endDirect()
            guard moves else { return false }
            guard
                let p = Presenter(
                    targetSize,
                    IOSurfaceCopyValue(unsafeBitCast(s, to: IOSurfaceRef.self), kIOSurfaceColorSpace).flatMap {
                        CGColorSpace(propertyListPlist: $0)
                    },
                    maxDrawables: drawables)
            else { return false }
            p.layer.minificationFilter = Presenter.filterForScale(
                shownWidth: shownWidthPx, drawableWidth: targetSize.width)
            p.layer.frame = t.layer.bounds
            t.layer.insertSublayer(p.layer, at: 0)
            presenter = p
            directTile = t  // frameTile keeps its size
            directFrom = now
            directN = 1
            if !awake.isHidden { awake.isHidden = true }
            syncSteadyLightForDirectScanout()
        }
        guard let p = presenter else { return false }
        p.setDrawableCount(drawables)
        let wantFilter = Presenter.filterForScale(shownWidth: shownWidthPx, drawableWidth: targetSize.width)
        if p.layer.minificationFilter != wantFilter { p.layer.minificationFilter = wantFilter }
        directLast = (s, rect, sampleBuffer)
        p.show(s, from: crop, sampleBuffer: sampleBuffer)
        let isLive = p.live
        if isLive {
            // Metal now owns presentation (opaque CAMetalLayer covers t.layer.contents) and onExposeBeforeFreeze
            // calls endDirect(keep: true) before snapshotting, so release t.layer's stale pre-Metal sample buffer.
            t.releaseDisplayedSampleBuffer()
        }
        let fullCrop =
            crop.origin.x == 0 && crop.origin.y == 0
            && Int(crop.width) == s.width && Int(crop.height) == s.height
        let steady =
            isLive && fullCrop && t.reach == nil && t.shapes.isEmpty && spillOf !== t && mini?.tile !== t
            && !hasVisibleCutout(for: t.id)
            && t.heldPicture == nil && fly == nil && steering == nil && drag == nil && pageCover == nil
        if steady,
            t.armDirectFeed(
                presenter: p, width: s.width, height: s.height, crop: crop, rect: rect, surface: s,
                sampleBuffer: sampleBuffer, reportMeter: hooks || fpsBox != nil)
        {
            // Release main's duplicate pin now that `directFeed.lastSurface` owns the single fast-path pin.
            directLast = nil
        } else {
            _ = t.clearDirectFeed()
        }
        return isLive
    }
    /// Brief reading pause hold (150 ms) between scroll bursts so short pauses do not reset warmup or churn Metal.
    static let directReadPauseHold: Double = 0.150

    /// Consecutive inter-frame gap rule for entering triple-buffered Metal: non-interactive video requires
    /// gaps < 15 ms (> 66 fps) so 24/30/60 fps video stays on zero-copy CALayer scanout, while active Chrome
    /// scrolling allows gaps < 35 ms. When `holdPause` is true (active scroll/video), brief read pauses up to
    /// 150 ms preserve `run` without incrementing so consecutive scroll bursts enter Metal without restarting.
    static func directStep(run: Int, dt: Double, scrolling: Bool = false, holdPause: Bool = false) -> Int {
        guard dt >= 0 else { return 0 }
        let maxGap = scrolling ? 0.035 : 0.015
        if dt < maxGap { return run + 1 }
        if holdPause, run > 0, dt <= directReadPauseHold { return run }
        return 0
    }
    /// Pictures that followed each other closely: 8 frames during active scroll or live video for fast Metal
    /// entry (~66 ms at 120 Hz), 30 frames otherwise so typing fade-ins (up to 26 frames) stay on CALayer.
    static func runs(_ n: Int, activeMotion: Bool = false) -> Bool {
        n >= (activeMotion ? 8 : 30)
    }
    /// A key in the last second, stamped from direct NSEvent monitors to avoid macOS 27's 0.5 s CGEventSource lag.
    static var typing: Bool { Tile.secondsSinceDirectKeyInput() < 1 }
    /// Under 20 pictures a second nothing moves: fast typing is less, a film is 24. By the time that really went by: the
    /// timer comes up to 0.2 s early, and a film's 19 pictures of 0.8 s ended Metal and made it anew.
    /// While you type under 60: only a scroll is more.
    static func rests(pictures: Int, in seconds: Double, typing: Bool = false) -> Bool {
        Double(pictures) < (typing ? 60 : 20) * seconds
    }
    /// keep: the last picture becomes the layer's contents, so nothing changes on your screen. Not when the
    /// caller sets a newer one.
    func endDirect(keep: Bool = true) {
        guard let t = directTile else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var handedOff = false
        if let final = t.clearDirectFeed(
            handoff: keep
                ? { s, sb, r in
                    t.setDisplayedContents(s, sampleBuffer: sb, rect: r)
                    handedOff = true
                } : nil)
        {
            accumulateDirectStats(
                frames: final.frames, lastAt: final.lastAt, lagSum: final.lagSum, lagN: final.lagN,
                lagMax: final.lagMax)
        }
        if keep && !handedOff { keepDirect() }
        let hadPresenter = presenter != nil
        presenter?.teardown()
        presenter = nil
        directTile = nil
        directLast = nil
        directRun = 0
        directStill = 0
        syncSteadyLightForDirectScanout()
        if keep { syncPageCutouts() }
        CATransaction.commit()
        if hadPresenter { malloc_zone_pressure_relief(nil, 0) }
    }
    /// Only promotes video tiles to fast Metal entry when scrolling or delivering >66 fps; 24/30/60 fps video
    /// stays on zero-copy CALayer.contents.
    static func shouldPromoteVideoToMetal(videoAt: Double, hasAudio: Bool, fps: Int, scrolling: Bool) -> Bool {
        guard !scrolling else { return true }
        return videoAt > 0 && hasAudio && fps > 66
    }

    /// Shorter teardown grace used by `restDirect()` so Metal drawables release promptly after scroll stops,
    /// without altering `CanvasView.directIdleLimit` invariants.
    static func presenterTeardownLimit(isPageFull: Bool, typing: Bool, recentScroll: Bool, onBattery: Bool) -> Int {
        if isPageFull { return 4 }
        if typing { return 1 }
        if recentScroll { return onBattery ? 1 : 2 }
        return 1
    }
    static func directIdleLimit(isPageFull: Bool, typing: Bool, recentScroll: Bool, onBattery: Bool) -> Int {
        if isPageFull { return 8 }
        if typing { return 1 }
        if recentScroll { return onBattery ? 3 : 6 }
        return onBattery ? 2 : 4
    }
    /// Once a second: a new pass when the pressure on the Mac changed, the direct fast-path counters, and tears
    /// down idle Metal drawables without writing `t.layer.contents` every second underneath the opaque Metal layer.
    func restDirect() {
        let wasPressure = Self.lastReportedPressure
        let nowPressure = SystemPressure.isActive()
        if nowPressure != wasPressure {
            Self.lastReportedPressure = nowPressure
            if fly == nil && steering == nil {
                settled = false
                wake()
            }
        }
        guard let t = directTile else {
            directStill = 0
            directN = 0
            return
        }
        syncDirectFromTile(t)
        let now = CACurrentMediaTime()
        let typingNow = page?.id != t.id && Self.typing
        // too short to tell: it began just now, in the middle of a scroll
        if now - directFrom >= 0.5 {
            let inReadPauseHold = !typingNow && now - directAt <= Self.directReadPauseHold
            directStill =
                !inReadPauseHold && Self.rests(pictures: directN, in: now - directFrom, typing: typingNow)
                ? directStill + 1 : 0
            directN = 0
            directFrom = now
        }
        let idleLimit = Self.presenterTeardownLimit(
            isPageFull: page?.id == t.id, typing: typingNow,
            recentScroll: !typingNow && Tile.recentScroll(within: 2.0, now: now),
            onBattery: lastBatteryOn ?? false)
        if directStill >= idleLimit {
            endDirect()
        }
    }
    func keepDirect() {
        if let t = directTile {
            syncDirectFromTile(t)
            if let (s, r, sb) = directLast {
                t.setDisplayedContents(s, sampleBuffer: sb, rect: r)
            }
        }
    }
}
