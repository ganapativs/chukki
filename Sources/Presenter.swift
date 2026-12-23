// Presenter: the pictures of the window you work in go from the capture to your screen through a Metal layer, with
// no Core Animation commit. As a layer's contents, committed in time, the window server showed only 3 of 4 of them
// (Chrome 118, canvas 118, display 95 a second). The Metal path costs one frame: 31 ms from the stage to your
// screen, 22 ms as contents. displaySyncEnabled = false took that frame back and lost pictures again (104 to 116 of
// 120).
import AppKit
import IOSurface
import Metal

final class Presenter {
    static let device = MTLCreateSystemDefaultDevice(), queue = device?.makeCommandQueue()
    let layer = CAMetalLayer()
    private let work = DispatchQueue(label: "chukki.present", qos: .userInteractive), lock = NSLock()
    private var next: (IOSurface, CGPoint)?, busy = false, onScreen = false, stopped = false
    private let desc: MTLTextureDescriptor = {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        return d
    }()
    deinit {
        lock.lock()
        let leftover = next
        next = nil
        stopped = true
        lock.unlock()
        leftover?.0.decrementUseCount()
    }
    /// A picture of this layer has been on your screen. Until then the layer is clear.
    var live: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onScreen
    }

    init?(_ size: CGSize, _ space: CGColorSpace?) {
        guard let d = Presenter.device, Presenter.queue != nil,
            size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
            size.width <= 16384, size.height <= 16384
        else { return nil }
        layer.device = d
        layer.isOpaque = false
        layer.framebufferOnly = false
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = size
        layer.maximumDrawableCount = 2  // Not 3: the same 120 of 120 pictures while scrolling, 167 MB for 194.
        layer.allowsNextDrawableTimeout = true
        if let space { layer.colorspace = space }
        layer.staysSharpWhenSmaller()
        layer.actions = Chrome.still("contents", "bounds", "position", "hidden")
    }
    /// Main thread. Stops pending draws, releases any queued IOSurface use count, detaches the layer immediately,
    /// and drains `work` before shrinking/severing `CAMetalLayer` so `nextDrawable()` never races `layer.device = nil`
    /// while freeing its 2x27 MB drawable IOSurface pool back to WindowServer.
    func teardown() {
        lock.lock()
        stopped = true
        onScreen = false
        let leftover = next
        next = nil
        lock.unlock()
        leftover?.0.decrementUseCount()
        layer.removeFromSuperlayer()
        layer.contents = nil
        let deadLayer = layer
        work.async {
            DispatchQueue.main.async {
                deadLayer.drawableSize = CGSize(width: 1, height: 1)
                deadLayer.device = nil
            }
        }
    }
    /// Main thread. The part of the picture that starts at `o` (pixels from the top left), of the layer's
    /// drawable size. The wait for a free drawable is on its own queue; a picture that still waits there gives
    /// way to the newer one.
    func show(_ s: IOSurface, from o: CGPoint) {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        s.incrementUseCount()  // the stream must not draw into it while it waits or is copied
        let old = next
        let go = !busy
        next = (s, o)
        busy = true
        lock.unlock()
        old?.0.decrementUseCount()
        if go { work.async { [weak self] in self?.draw() } }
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
            guard let (s, o) = n else { return }
            guard !isStopped, s.width > 0, s.height > 0, s.bytesPerRow >= s.width * 4,
                s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241
            else { return s.decrementUseCount() }
            if desc.width != s.width || desc.height != s.height {
                desc.width = s.width
                desc.height = s.height
            }
            guard let d, d.texture.width > 0, d.texture.height > 0,
                let from = Presenter.device?.makeTexture(descriptor: desc, iosurface: s, plane: 0),
                let b = Presenter.queue?.makeCommandBuffer(), let e = b.makeBlitCommandEncoder()
            else { return s.decrementUseCount() }
            let x = min(max(0, Int(o.x.isFinite ? o.x : 0)), s.width - 1)
            let y = min(max(0, Int(o.y.isFinite ? o.y : 0)), s.height - 1)
            let copyW = min(d.texture.width, s.width - x)
            let copyH = min(d.texture.height, s.height - y)
            guard copyW > 0, copyH > 0 else {
                e.endEncoding()
                return s.decrementUseCount()
            }
            e.copy(
                from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x, y: y, z: 0),
                sourceSize: MTLSize(width: copyW, height: copyH, depth: 1),
                to: d.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            e.endEncoding()
            b.addCompletedHandler { cb in
                s.decrementUseCount()
                if cb.status == .error, let err = cb.error {
                    log("presenter: Metal blit error: \(err.localizedDescription)")
                }
            }
            d.addPresentedHandler { [weak self] d in
                if let self, d.presentedTime > 0 {
                    self.lock.lock()
                    if !self.stopped { self.onScreen = true }
                    self.lock.unlock()
                }
            }
            b.present(d)
            b.commit()
        }
    }
}

/// A speck that nobody sees (black, 2%), marked as 1.2 times white. An XDR screen that shows something above white, as
/// macOS and many apps do, fades its brightness for 2 to 3 seconds when that leaves the screen or comes back. A canvas
/// with nothing above white made that fade at each swipe in and out, and the window server dropped 3 to 4 times the
/// frames in it (measured). With the speck the level stays as it is.
final class SteadyLight {
    static let level: CGFloat = 1.2
    let layer = CAMetalLayer()
    /// now: the level the screen has as the canvas comes into sight. At plain white nothing fades, and nothing is held.
    static func holds(now: CGFloat, lowPower: Bool) -> Bool { !lowPower && now > 1.01 }
    init?() {
        guard #available(macOS 26.0, *), let device = Presenter.device, Presenter.queue != nil else { return nil }
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.preferredDynamicRange = .high
        layer.contentsHeadroom = Self.level
        layer.drawableSize = CGSize(width: 4, height: 4)
        layer.frame = CGRect(x: 40, y: 40, width: 2, height: 2)
        layer.zPosition = 9999
        layer.opacity = 0.02
        layer.actions = Chrome.still("hidden", "contents")
    }
    /// Once, with the layer in the window: macOS drops the picture of a layer that is in none, and an empty one holds
    /// nothing.
    func draw() {
        CATransaction.flush()
        guard let d = layer.nextDrawable(), let b = Presenter.queue?.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = d.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        b.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        b.present(d)
        b.commit()
    }
}

extension CanvasView {
    /// The canvas comes into sight. `now`: the screen's level.
    func steadyLight(now: CGFloat, lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) {
        let on = SteadyLight.holds(now: now, lowPower: lowPower)
        if on, light == nil, let l = SteadyLight() {
            light = l
            layer?.addSublayer(l.layer)
            l.draw()
        }
        light?.layer.isHidden = !on
        log(String(format: "light: the screen is at %.2f times white, %@", now, on ? "held" : "not held"))
    }
    /// True: the picture goes straight to your screen, and the layer's contents follow once a second (report)
    /// and when this ends: the switcher and a closing tile read them. False: the caller sets the contents
    /// (another tile, a small one, a size change, the first pictures, no Metal). Only while the page moves: it
    /// starts at the second picture within 50 ms and ends after 3 s with fewer than 10 pictures each (report).
    /// Its 2 drawables are 27 MB each, and a still page needs none.
    func direct(_ t: Tile, _ s: IOSurface, crop: CGRect, rect: CGRect) -> Bool {
        guard t === focus, lastMove <= CACurrentMediaTime(), t.sizing == nil, t.morphHold == nil, t.paused == nil,
            !t.closing, t.lod.fps >= stageHz, crop.width.isFinite, crop.height.isFinite,
            crop.width > 0, crop.height > 0, crop.width <= 16384, crop.height <= 16384
        else {
            if directTile === t { endDirect(keep: false) }
            return false
        }
        let now = CACurrentMediaTime()
        let moves = now - directAt < 0.05  // this tile's pictures only
        directAt = now
        directN += 1
        if directTile !== t || presenter?.layer.drawableSize != crop.size {
            endDirect()
            guard moves else { return false }
            guard
                let p = Presenter(
                    crop.size,
                    IOSurfaceCopyValue(unsafeBitCast(s, to: IOSurfaceRef.self), kIOSurfaceColorSpace).flatMap {
                        CGColorSpace(propertyListPlist: $0)
                    })
            else { return false }
            p.layer.frame = t.layer.bounds
            t.layer.insertSublayer(p.layer, at: 0)
            presenter = p
            directTile = t  // frameTile keeps its size
        }
        guard let p = presenter else { return false }
        directLast = (s, rect)
        p.show(s, from: crop.origin)
        return p.live
    }
    /// keep: the last picture becomes the layer's contents, so nothing changes on your screen. Not when the
    /// caller sets a newer one.
    func endDirect(keep: Bool = true) {
        guard directTile != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if keep { keepDirect() }
        presenter?.teardown()
        presenter = nil
        directTile = nil
        directLast = nil
        directStill = 0
        CATransaction.commit()
    }
    /// Once a second: tears down the 2x27 MB CAMetalLayer drawables after 2 quiet seconds at rest.
    func restDirect() {
        guard directTile != nil else {
            directStill = 0
            directN = 0
            return
        }
        directStill = directN < 10 ? directStill + 1 : 0
        directN = 0
        if directStill >= 2 {
            endDirect()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            keepDirect()
            CATransaction.commit()
        }
    }
    func keepDirect() {
        if let t = directTile, let (s, r) = directLast {
            t.layer.contents = s
            t.layer.contentsRect = r
        }
    }
}
