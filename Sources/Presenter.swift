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
    private var next: (IOSurface, CGPoint)?, busy = false, onScreen = false
    private let desc: MTLTextureDescriptor = {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        return d
    }()
    /// A picture of this layer has been on your screen. Until then the layer is clear.
    var live: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onScreen
    }

    init?(_ size: CGSize, _ space: CGColorSpace?) {
        guard let d = Presenter.device, Presenter.queue != nil else { return nil }
        layer.device = d
        layer.isOpaque = false
        layer.framebufferOnly = false
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = size
        layer.maximumDrawableCount = 2  // Not 3: the same 120 of 120 pictures while scrolling, 167 MB for 194.
        if let space { layer.colorspace = space }
        layer.minificationFilter = .trilinear
        layer.actions = Chrome.still("contents", "bounds", "position", "hidden")
    }
    /// Main thread. The part of the picture that starts at `o` (pixels from the top left), of the layer's
    /// drawable size. The wait for a free drawable is on its own queue; a picture that still waits there gives
    /// way to the newer one.
    func show(_ s: IOSurface, from o: CGPoint) {
        s.incrementUseCount()  // the stream must not draw into it while it waits or is copied
        lock.lock()
        let old = next
        let go = !busy
        next = (s, o)
        busy = true
        lock.unlock()
        old?.0.decrementUseCount()
        if go { work.async { self.draw() } }
    }
    private func draw() {
        let d = layer.nextDrawable()
        lock.lock()
        let n = next
        next = nil
        busy = false
        lock.unlock()  // the newest one, taken after the wait
        guard let (s, o) = n else { return }
        if desc.width != s.width || desc.height != s.height {
            desc.width = s.width
            desc.height = s.height
        }
        guard let d, let from = Presenter.device?.makeTexture(descriptor: desc, iosurface: s, plane: 0),
            let b = Presenter.queue?.makeCommandBuffer(), let e = b.makeBlitCommandEncoder()
        else { return s.decrementUseCount() }
        let x = min(max(0, Int(o.x)), s.width - 1)
        let y = min(max(0, Int(o.y)), s.height - 1)
        e.copy(
            from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x, y: y, z: 0),
            sourceSize: MTLSize(
                width: min(d.texture.width, s.width - x), height: min(d.texture.height, s.height - y), depth: 1),
            to: d.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        e.endEncoding()
        b.addCompletedHandler { _ in s.decrementUseCount() }
        d.addPresentedHandler { [weak self] d in
            if let self, d.presentedTime > 0 {
                self.lock.lock()
                self.onScreen = true
                self.lock.unlock()
            }
        }
        b.present(d)
        b.commit()
    }
}

extension CanvasView {
    /// True: the picture goes straight to your screen, and the layer's contents follow once a second (report)
    /// and when this ends: the switcher and a closing tile read them. False: the caller sets the contents
    /// (another tile, a small one, a size change, the first pictures, no Metal). Only while the page moves: it
    /// starts at the second picture within 50 ms and ends after 3 s with fewer than 10 pictures each (report).
    /// Its 2 drawables are 27 MB each, and a still page needs none.
    func direct(_ t: Tile, _ s: IOSurface, crop: CGRect, rect: CGRect) -> Bool {
        guard t === focus, lastMove <= CACurrentMediaTime(), t.sizing == nil, t.morphHold == nil, t.paused == nil,
            !t.closing,
            t.lod.fps >= stageHz, crop.width > 0, crop.height > 0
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
        directLast = (s, rect)
        presenter!.show(s, from: crop.origin)
        return presenter!.live
    }
    /// keep: the last picture becomes the layer's contents, so nothing changes on your screen. Not when the
    /// caller sets a newer one.
    func endDirect(keep: Bool = true) {
        guard directTile != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if keep { keepDirect() }
        presenter?.layer.removeFromSuperlayer()
        presenter = nil
        directTile = nil
        directLast = nil
        CATransaction.commit()
    }
    /// Once a second.
    func restDirect() {
        directStill = directN < 10 ? directStill + 1 : 0
        directN = 0
        if directStill >= 3 {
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
