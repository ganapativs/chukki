// The shelf: the one line at the foot of the canvas. Bottom left stands what you do (the toolbar, then the clock on
// its line), bottom right what tells you something: the widgets. A widget is a glass view of 36 points at rest that
// grows up and to the left while the pointer is on it, its own parts in the places they had. It sets its own size
// and calls layoutShelf; its place is the shelf's.
import AppKit

enum Shelf {
    static let edge: CGFloat = 16, gap: CGFloat = 8, rest: CGFloat = 36
}

extension CanvasView {
    /// Clearance from the right screen edge when macOS Dock sits on the right side (0 otherwise).
    func rightDockClearance() -> CGFloat {
        guard let screen = window?.screen, let win = window else { return 0 }
        return max(0, win.frame.maxX - screen.visibleFrame.maxX)
    }
    /// Clearance from the left screen edge when macOS Dock sits on the left side (0 otherwise).
    func leftDockClearance() -> CGFloat {
        guard let screen = window?.screen, let win = window else { return 0 }
        return max(0, screen.visibleFrame.minX - win.frame.minX)
    }
    /// Top padding for top-corner pills: clears any revealed full-screen titlebar/menu-bar strip.
    func topSafeInset() -> CGFloat { Shelf.edge + fullScreenMenuReveal }
    /// Top padding for top-centered pills: clears both the camera notch and any revealed full-screen titlebar strip.
    func centeredTopSafeInset() -> CGFloat { Shelf.edge + max(notchOverlap, fullScreenMenuReveal) }
    /// Bottom-right widget shelf: PlayBar owns bottom-right exclusively; Minimap is opt-in at Top-Right.
    var widgets: [NSView] { [playBar].compactMap { $0 }.filter { !$0.isHidden } }
    /// Places PlayBar flush in the bottom-right corner, well clear of the centered macOS Dock.
    func layoutShelf() {
        var x = bounds.maxX - Shelf.edge - rightDockClearance()
        for v in widgets {
            x -= v.frame.width
            let at = CGPoint(x: x, y: Shelf.edge)
            if v.frame.origin != at { v.setFrameOrigin(at) }
            x -= Shelf.gap
        }
        let place = HotSettings.shared.toolbarPlace
        let c = timeClock.layer
        if place == "Left", c.frame.maxX + 24 > x || c.opacity > 0 { layoutClock() }
        layoutFilterLensBar()
        layoutToastAndCoach()
        layoutFirstRunHint()
        layoutCaptureOverlays()
    }
    /// How high the bottom-right shelf is with what is open now, for what stands over it.
    var shelfTop: CGFloat {
        guard let pb = playBar, pb.want == 1 else { return 0 }
        return Shelf.edge + PlayBar.parts(1, 0, rows: pb.rowsHigh).glass.height
    }
}
