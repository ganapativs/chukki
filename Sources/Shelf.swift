// The shelf: the one line at the foot of the canvas. Bottom left stands what you do (the toolbar, then the clock on
// its line), bottom right what tells you something: the widgets. A widget is a glass view of 36 points at rest that
// grows up and to the left while the pointer is on it, its own parts in the places they had. It sets its own size
// and calls layoutShelf; its place is the shelf's.
import AppKit

enum Shelf { static let edge: CGFloat = 16, gap: CGFloat = 8, rest: CGFloat = 36 }

extension CanvasView {
    /// From the corner to the left. A new widget: one more in this list.
    var widgets: [NSView] { [map, playBar].compactMap { $0 }.filter { !$0.isHidden } }
    /// One that grows moves those at its left along, in the same frame.
    func layoutShelf() {
        var x = bounds.maxX - Shelf.edge
        for v in widgets {
            x -= v.frame.width
            let at = CGPoint(x: x, y: Shelf.edge)
            if v.frame.origin != at { v.setFrameOrigin(at) }
            x -= Shelf.gap
        }
        let c = timeClock.layer
        if c.opacity > 0, c.frame.maxX + 24 > x { layoutClock() }  // a small window: it gives way
    }
    /// How high the shelf is with what is open now, for what stands over it.
    var shelfTop: CGFloat {
        max(
            mapFrame(mapWant).maxY,
            playBar?.want == 1 ? Shelf.edge + PlayBar.parts(1, 0, rows: playBar!.rowsHigh).glass.height : 0)
    }
}
