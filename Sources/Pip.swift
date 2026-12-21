// Pip: a page's own small window (Google Meet's, Chrome's picture in picture) stays in sight on the full-screen
// canvas. Where macOS shows that window over the canvas itself, nothing here runs (pipsHome). Else it would lie on
// the desktop behind the canvas. It waits on the hidden display, its picture floats in a corner as the mini
// player's does (MiniPlayer.swift: drag, flick, size), and a click on the picture is a click in the real window.
// Nothing here knows what is in it, so any site's works, and any browser's that has such windows. ponytail: one at
// a time, and it takes the mini player's corner while it is there.
import AppKit
import ScreenCaptureKit

/// The place where it waits: not the one you work in, at its side away from that one, so no menu and no pointer
/// there meets it. All from the top left.
func pipSpot(_ size: CGSize, places: [CGRect], busy: Int?) -> CGPoint? {
    guard let i = places.indices.last(where: { $0 != busy }) ?? places.indices.last else { return nil }
    let r = places[i]
    let left = busy.map { places.indices.contains($0) && places[$0].minX > r.minX } ?? false
    return CGPoint(x: left ? r.minX + 20 : r.maxX - size.width - 20, y: r.maxY - size.height - 20)
}

/// The window a click at p goes to.
private func pipTop(_ p: CGPoint) -> CGWindowID? {
    ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []).first {
        (0..<Int(CGWindowLevelForKey(.cursorWindow))).contains($0[kCGWindowLayer as String] as? Int ?? -1)
            && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 && wsFrame($0)?.contains(p) == true
    }?[kCGWindowNumber as String] as? CGWindowID
}

extension CanvasView {
    /// Each look at the windows (refresh), main thread: the small windows that show nowhere while you look at
    /// the canvas.
    func pipLook(_ found: [(w: SCWindow, e: AXUIElement)]) {
        if let p = pip, !found.contains(where: { $0.w.windowID == p.id }) {
            p.stop()
            pip = nil
            pipAt = nil
            settled = false
            wake()
            log("pip: window \(p.id) is gone from the canvas")
        }
        guard let f = found.max(by: { $0.w.windowID < $1.w.windowID }), !places.isEmpty else { return }
        if let p = pip, p.id == f.w.windowID {
            if p.size != f.w.frame.size {
                p.size = f.w.frame.size
                settled = false
                wake()
            }
            return
        }
        pip?.stop()
        let t = Tile(id: f.w.windowID, window: f.w, size: f.w.frame.size, origin: .zero)
        t.ax = f.e
        pip = t
        pipAt = nil
        parkPip()
        if let pid = f.w.owningApplication?.processID, let o = watchers[pid] {
            let me = Unmanaged.passUnretained(self).toOpaque()
            axQueue.async { AXObserverAddNotification(o, f.e, kAXUIElementDestroyedNotification as CFString, me) }
        }  // its picture goes the moment it closes
        settled = false
        wake()
        log("pip: window \(t.id) \(Int(t.size.width))x\(Int(t.size.height)) shown on the canvas")
    }
    /// At rest (updateMini): out of the place you work in.
    func parkPip() {
        guard let t = pip, let e = t.ax,
            let p = pipSpot(t.size, places: places, busy: (inside ?? focus).map { $0.slot % places.count }), p != pipAt
        else { return }
        pipAt = p
        // their pictures leave it out (Tile.others)
        for x in tiles.values where places[x.slot % places.count].contains(p) { x.newcomer = true }
        streamsCheckDue = true
        axQueue.async { axSet(e, at: p) }
    }
    /// A click at (u, v) of its picture, v from the top: the pointer goes to that point of the real window,
    /// clicks, and is back at once.
    func pipClick(_ u: CGFloat, _ v: CGFloat) {
        guard let t = pip, let e = t.ax, !pipBusy, let back = CGEvent(source: nil)?.location else { return }
        pipBusy = true
        axQueue.async {
            let f = axFrame(e)
            DispatchQueue.main.async {
                let p = f.map { CGPoint(x: $0.minX + u * $0.width, y: $0.minY + v * $0.height) }
                guard let p, self.stageBounds.contains(p), pipTop(p) == t.id else {
                    self.pipBusy = false
                    return log("pip: no click, window \(t.id) is not on top at its place")
                }
                func post(_ k: CGEventType) {
                    CGEvent(mouseEventSource: nil, mouseType: k, mouseCursorPosition: p, mouseButton: .left)?.post(
                        tap: .cghidEventTap)
                }
                warp(p)
                post(.mouseMoved)
                post(.leftMouseDown)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    post(.leftMouseUp)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                        warp(back)
                        seenAt = back
                        self.pipBusy = false
                        log("pip: a click went into window \(t.id)")
                    }
                }
            }
        }
    }
}
