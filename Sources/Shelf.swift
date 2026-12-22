// The shelf: the one line at the foot of the canvas. Bottom left stands what you do (the toolbar, then the clock on
// its line), bottom right what tells you something: the widgets. A widget is a glass view of 36 points at rest that
// grows up and to the left while the pointer is on it, its own parts in the places they had. It sets its own size
// and calls layoutShelf; its place is the shelf's.
import AppKit

enum Shelf { static let edge: CGFloat = 16, gap: CGFloat = 8, rest: CGFloat = 36 }

extension CanvasView {
    /// Clearance from the right screen edge when macOS Dock sits on the right side (0 otherwise).
    func rightDockClearance() -> CGFloat {
        guard let screen = window?.screen else { return 0 }
        return max(0, screen.frame.maxX - screen.visibleFrame.maxX)
    }
    /// Top padding for top-anchored pills (stays cleanly below edge; Focus Mode uses menu-bar clearance separately).
    func topSafeInset() -> CGFloat { Shelf.edge }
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
        let c = timeClock.layer
        if c.opacity > 0, Settings.shared.string(.toolbarPlace) == "Left", c.frame.maxX + 24 > x { layoutClock() }
    }
    /// How high the bottom-right shelf is with what is open now, for what stands over it.
    var shelfTop: CGFloat {
        guard let pb = playBar, pb.want == 1 else { return 0 }
        return Shelf.edge + PlayBar.parts(1, 0, rows: pb.rowsHigh).glass.height
    }
}
