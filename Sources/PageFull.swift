// A page's full screen (YouTube's f) on the hidden display, seen in focus on your screen. Chrome's window gets a
// Space of its own on the hidden display, as on any display. The canvas never changes its own full screen for it:
// both at once stopped the window server.
import AppKit

extension CanvasView {
    /// The window you work in, at its place, one at a time; every other one is asked out as before. keepFull:
    /// the test's own (do=full keep). With one Space for all displays Chrome's would black out yours.
    func keepsPage(_ t: Tile) -> Bool {
        !keepFull && t.id != nativeTestID && focus === t && t.staged && resizing == nil && outs.isEmpty
            && (page == nil || page?.id == t.id) && !Tile.quitting && NSScreen.screensHaveSeparateSpaces
            && stageRect(t) != nil
    }

    /// Chrome says the window is in full screen. Its tile holds its last picture until the window fills the
    /// display. The view goes to it now: at rest anywhere else focus would end (updateLOD) and ask the page
    /// out.
    func pageStart(_ t: Tile) {
        // Chrome says each step of its way in and out, and the window list says it every 2 s: one hold only
        guard page == nil, let d = stageRect(t) else { return }
        t.hold(nil)
        let mine = !fills(t)
        if mine {
            if full != nil { endFull() }
            full = (t.id, t.want ?? t.size)
        }
        page = (t.id, t.want ?? t.size, mine)
        DisplayGate.markChanged()
        t.want = nil
        t.region = d
        log("full screen: window \(t.id) stays, on a hidden display of \(Int(d.width))x\(Int(d.height))")
        coverPage()
        glide(to: tileView(t))
        if stageParts > 1 {
            narrowStage(t)  // then pageLook
        } else {
            pageLook(t)
        }
    }
    /// Every 50 ms until the window fills the display, at most 3 s: the tile takes that size and the new pictures.
    func pageLook(_ t: Tile, _ n: Int = 0) {
        guard !Tile.quitting, page?.id == t.id, tiles[t.id] === t, let ax = t.ax, let to = stageRect(t) else { return }
        let at = CACurrentMediaTime()
        axQueue.async { [weak self, weak t] in
            let there = axFrame(ax).map { near($0, to) } ?? false
            DispatchQueue.main.async {
                // you left it meanwhile: askPageOut has it
                guard let self, let t, !Tile.quitting, self.page?.id == t.id, self.tiles[t.id] === t, self.fills(t)
                else { return }
                guard there || n >= 60 else {
                    return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak t] in
                        guard let self, let t else { return }
                        self.pageLook(t, n + 1)
                    }
                }
                log(
                    "full screen: window \(t.id) \(there ? "fills the hidden display" : "did NOT fill it") after \(n) looks, \(Int((CACurrentMediaTime() - at) * 1000)) ms for the last"
                )
                t.hold(0)
                self.takeSize(t, to.size)
                if self.focus === t { self.glide(to: self.tileView(t)) }
                self.fadeBars()
                self.wake()
                self.pagePlays(t, until: CACurrentMediaTime() + 1.5)
            }
        }
    }
    /// The way in is a change of the window's size, of the view and of the picture, one after the other, and the first
    /// time the hidden display changes too: 3 s of old and stretched pictures. Black lies over it all, as before a film.
    private func coverPage() {
        guard pageCover == nil else { return }
        let c = PageCover(frame: bounds)
        pageCover = c
        addSubview(c)
        c.fade(to: 1, Tokens.pageCover)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak c] in c?.wait() }
    }
    func uncoverPage() {
        guard let c = pageCover else { return }
        pageCover = nil
        c.fade(to: 0, Tokens.pageShown) { c.removeFromSuperview() }
    }
    /// The cover goes when the page moves at its full size: 4 new pictures of its part of the hidden display, seen at 50
    /// ms steps, with the view at rest. A paused video sends none: 1.5 s at most.
    private func pagePlays(_ t: Tile, _ seen: Int = 0, _ last: UInt64 = 0, until end: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak t] in
            guard let self, let t, self.page?.id == t.id, self.pageCover != nil else { return }
            Tile.lock.lock()
            let at = t.pictureStageTime
            Tile.lock.unlock()
            let calm = t.shown != nil && t.shown == self.stageRect(t) && t.sizing == nil && self.fly == nil
            let n = !calm ? 0 : at != last ? seen + 1 : seen
            if n >= 4 || CACurrentMediaTime() > end {
                log("full screen: window \(t.id) shown\(n >= 4 ? "" : ", with no new picture yet")")
                return self.uncoverPage()
            }
            self.pagePlays(t, n, at, until: end)
        }
    }
    /// Focus ended (the view left the window, another window): the page goes out of full screen too. pageEnd
    /// follows on Chrome's word.
    func askPageOut(_ t: Tile) {
        log("full screen: window \(t.id) asked out, focus is over")
        uncoverPage()
        t.hold(nil)
        pagesOut(quick: true) { [weak self, weak t] ok in
            guard let self, let t, self.page?.id == t.id else { return }
            // Chrome keeps it there: its live picture, not a frozen one. The window list asks again
            // (refresh)
            if ok { self.pageEnd(t) } else { t.hold(0) }
        }
    }
    /// A window in a page's full screen, or on its way in or out. The window you work in is asked directly:
    /// after f, Chrome's notice is not here yet. Within 2 s of a wait that ended well (pagesOut) only Chrome's
    /// own "yes" counts: a window that never reaches its place stays held, and a quit would wait again and
    /// again.
    var pageUp: Bool {
        let waited = CACurrentMediaTime() - outAt < 2
        return tiles.values.contains { t in
            let on = held(t) && !picturesKept || page?.id == t.id
            guard on || focus === t, let ax = t.ax, t.app != nil else { return false }
            if on, !waited { return true }
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(ax, "AXFullScreen" as CFString, &v)
            // no answer in time: Chrome may be on its way in
            return v as? Bool == true || e == .cannotComplete && !waited
        }
    }
    /// Every Chrome window out of full screen, then `done(true)` 0.7 s later, when its Space has ended;
    /// `done(false)` after 6 s with Chrome still in it. All of this app's own changes of full screen and the
    /// end of the hidden display wait for this: at the same time as Chrome's they stopped the window server.
    /// Only Chrome's own "no" counts as out. Asked again every 0.5 s, since macOS drops an ask while the window
    /// is on its way in. One change of a display or of the canvas's full screen at a time: the next one that
    /// waits comes 1.5 s later, after a new look at the pages. quick: it changes neither.
    func pagesOut(quick: Bool = false, _ done: @escaping (Bool) -> Void) {
        outs.append((quick, done))
        guard outs.count == 1 else { return }  // one wait for all who ask
        var t0 = CACurrentMediaTime()
        func end(_ ok: Bool) {
            if ok { outAt = CACurrentMediaTime() }
            let slow = outs.filter { !$0.quick }
            let now = ok ? outs.filter(\.quick) + slow.prefix(1) : outs
            outs = ok ? Array(slow.dropFirst()) : []
            let more = !outs.isEmpty  // before the calls: one of them may ask again
            now.forEach { $0.done(ok) }
            if more {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard self != nil else { return }
                    t0 = CACurrentMediaTime()
                    look(0)
                }
            }
        }
        func look(_ n: Int) {
            let ax = tiles.values.filter { held($0) || page?.id == $0.id || focus === $0 }.compactMap(\.ax)
            axQueue.async { [weak self] in
                let said = ax.map(axFull)
                let left = zip(ax, said).filter { $1 != false }.map(\.0)
                if n % 5 == 0 {
                    left.forEach { AXUIElementSetAttributeValue($0, "AXFullScreen" as CFString, kCFBooleanFalse) }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    let s = CACurrentMediaTime() - t0
                    if left.isEmpty {
                        log("full screen: every page is out after \(Int(s * 1000)) ms")
                        return DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { end(true) }
                    }
                    // a Chrome that hangs and never said a word of full screen does not keep
                    // you from quitting
                    if s > 6 {
                        let hung =
                            !said.contains(true)
                            && !self.tiles.values.contains { self.held($0) || self.page?.id == $0.id }
                        log("full screen: \(left.count) window \(hung ? "gave no answer in" : "STILL in it after") 6 s")
                        return end(hung)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { look(n + 1) }
                }
            }
        }
        look(0)
    }
    /// Something says the page's window is not in full screen: Chrome is asked now, and only its "no" ends it.
    /// An older answer (the window list) or a lost one ended it just after it began.
    func pageCheck(_ t: Tile) {
        guard let ax = t.ax else { return }
        axQueue.async { [weak self, weak t] in
            if axFull(ax) == false {
                DispatchQueue.main.async {
                    guard let self, let t, !Tile.quitting, self.tiles[t.id] === t else { return }
                    self.pageEnd(t)
                }
            }
        }
    }
    /// Chrome's window is out of full screen (Escape, f, the page's button, askPageOut): back to its place, its
    /// size and the view it had. The hold ends when it is there (reached).
    func pageEnd(_ t: Tile) {
        guard let p = page, p.id == t.id else { return }
        // read before its size changes. You went to all windows meanwhile (Option-Tab): the view stays with
        // you
        let there = focus === t && (fly?.to ?? cam).near(tileView(t))
        page = nil
        pageOutAt = CACurrentMediaTime()
        setLive()  // the wide display again, a minute from now
        DisplayGate.markChanged()
        t.hold(nil)
        log("full screen: window \(t.id) is out, back to its place")
        if p.mine, fills(t) {
            full = nil
            dwellAt = 0
            hideBars()
            hideHead()
        }
        t.region = place(t)
        takeSize(t, p.was)
        // as jump: a locked view comes back
        if there { glide(to: full == nil ? viewHome ?? tileView(t) : tileView(t)) }
        t.staged = false
        stageIt(t)
        fadeBars()
        wake()
    }
}

/// Black over the whole canvas on a page's way into full screen (coverPage), with a spinner when it takes longer.
final class PageCover: NSView {
    private let spinner = NSProgressIndicator(), label = NSTextField(labelWithString: Copy.Toast.pageGrows)
    private let both = NSStackView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = .black
        alphaValue = 0
        spinner.style = .spinning
        spinner.isIndeterminate = true
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        both.orientation = .vertical
        both.spacing = 12
        both.setViews([spinner, label], in: .center)
        both.alphaValue = 0
        both.translatesAutoresizingMaskIntoConstraints = false
        addSubview(both)
        NSLayoutConstraint.activate([
            both.centerXAnchor.constraint(equalTo: centerXAnchor),
            both.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    func fade(to a: CGFloat, _ seconds: Double, then: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = seconds
            animator().alphaValue = a
        } completionHandler: {
            then?()
        }
    }
    /// It takes longer than a blink: say so.
    func wait() {
        guard superview != nil else { return }
        spinner.startAnimation(nil)
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.pageShown
            both.animator().alphaValue = 1
        }
    }
}

/// The canvas's window. Every way in or out of its full screen comes through here (the green button, the View menu,
/// Settings, the launch, the quit): never while a page of Chrome's is in full screen, nor within 2.6 s of another
/// display change (DisplayGate). Only a quit does not wait for that: its timer counts from the ask (leaveTimeout).
class CanvasWindow: NSWindow {
    var toggledAt = 0.0  // when the last change really began: the quit's timer counts from here
    private var turn = false  // this call is the wait's own (pagesOut), not a new one
    private var waiting = false  // for DisplayGate: more presses in the wait are the same one
    override func toggleFullScreen(_ sender: Any?) {
        guard let v = contentView as? CanvasView, v.pageUp || !turn && v.outs.contains(where: { !$0.quick }) else {
            guard DisplayGate.isQuiet() || (NSApp.delegate as? AppDelegate)?.leaving == true else {
                return toggleWhenQuiet(sender)
            }
            return toggleNow(sender)
        }
        log("full screen: the canvas waits its turn")
        v.pagesOut { [weak self, weak v] ok in
            guard let self, let v else { return }
            let leaving = (NSApp.delegate as? AppDelegate)?.leaving == true
            if ok {
                self.turn = true
                self.toggleFullScreen(sender)
                self.turn = false
            } else if leaving {
                // Avoid re-entering pagesOut in an infinite loop when a page refuses to exit full screen on quit.
                self.toggleNow(sender)
            } else {
                v.showToast(Copy.Toast.pageStays)
            }
        }
    }
    private func toggleWhenQuiet(_ sender: Any?) {
        guard !waiting else { return }
        waiting = true
        let full = styleMask.contains(.fullScreen)
        log("full screen: waits \(Int(DisplayGate.remaining() * 1000)) ms for the last display change")
        DisplayGate.whenQuiet { [weak self] in
            guard let self else { return }
            self.waiting = false
            let app = NSApp.delegate as? AppDelegate
            // a quit began, or the launch or Settings made the same change in the wait
            guard app?.leaving != true, app?.gone != true, self.styleMask.contains(.fullScreen) == full else { return }
            self.toggleFullScreen(sender)
        }
    }
    func toggleNow(_ sender: Any?) {
        let now = CACurrentMediaTime()
        toggledAt = now
        DisplayGate.markChanged(at: now)
        super.toggleFullScreen(sender)
    }
}
