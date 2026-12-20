// A small panel over every desktop that gives a line of text to a drag, as the screenshot picture at the bottom of
// the screen gives its file. dragsource <x> <y>: its middle, from the top left. Prints where each drag ended.
import AppKit

final class Box: NSView, NSDraggingSource {
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        print("ended \(operation.rawValue) at \(Int(p.x)),\(Int(p.y))")
        fflush(stdout)
    }
    override func mouseDragged(with e: NSEvent) {
        let i = NSDraggingItem(pasteboardWriter: "from another app" as NSString)
        i.setDraggingFrame(bounds, contents: NSImage(systemSymbolName: "photo", accessibilityDescription: nil))
        beginDraggingSession(with: [i], event: e, source: self)
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let a = CommandLine.arguments.compactMap(Double.init)
let h = NSScreen.screens[0].frame.height
let p = NSPanel(
    contentRect: NSRect(x: a[0] - 60, y: h - a[1] - 40, width: 120, height: 80),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
p.level = .statusBar
p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
p.hidesOnDeactivate = false
p.backgroundColor = .systemTeal
p.contentView = Box()
p.orderFrontRegardless()
Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in exit(0) }  // never left behind
app.run()
