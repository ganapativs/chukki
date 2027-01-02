// A page's full screen (YouTube's f) on the hidden display, seen in focus on your screen. Chrome's window gets a
// Space of its own on the hidden display, as on any display. The canvas never changes its own full screen for it:
// both at once stopped the window server.
import AppKit

/// Saved layout and camera state from before a page entered full screen so exiting restores the exact origin
/// behind the opaque exit curtain across Focus Mode, Overview, Split Focus, Collapsed Stack, and Fanned Stack.
enum PageOrigin {
    case focus(was: CGSize)
    case overview(was: CGSize, cam: Camera, nearFull: Bool)
    case split(pair: SplitPair, was: CGSize, from: Camera, mid: CGPoint, zoom: CGFloat)
    case stack(was: CGSize, cam: Camera, wasFan: Fan?, fittedZoom: (own: CGFloat, fit: CGFloat)?)
}

extension CanvasView {
    /// Computes the centered wide-stage crop rect on a multi-place hidden display (`stageParts > 1`) from a measured
    /// non-black video span width: clamps to `[partWidth, min(stageW, ceil(stageH * 16/9))]` so portrait 9:16/4:3
    /// crops cleanly to 1-place width (`1808x1135`) and landscape 16:9 fits edge-to-edge (`2018x1135`) at ~420 ms.
    static func centeredWideStageCrop(
        stage: CGRect, partWidth: CGFloat, contentSpanWidth: CGFloat?
    ) -> CGRect {
        let minW = min(stage.width, partWidth)
        let maxW = min(stage.width, max(minW, ceil(stage.height * 16.0 / 9.0)))
        let rawW = contentSpanWidth ?? maxW
        let w = min(max(rawW.rounded(.up), minW), maxW)
        let x = (stage.midX - w / 2).rounded()
        return CGRect(x: max(stage.minX, min(x, stage.maxX - w)), y: stage.minY, width: w, height: stage.height)
    }

    /// Samples 3 interior horizontal rows (clear of top title bar and bottom player controls) to measure the symmetric
    /// non-black video span around horizontal center in logical points. Runs off-main in < 0.05 ms.
    static func measureVideoSpan(in surface: IOSurface, cropWidth: CGFloat) -> CGFloat? {
        let w = surface.width
        let h = surface.height
        let bpr = surface.bytesPerRow
        guard w >= 16, h >= 16, cropWidth > 0, surface.bytesPerElement == 4, bpr >= w * 4,
            let base = surface.lockedPixels()
        else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let rows = [h * 28 / 100, h / 2, h * 72 / 100]
        let step = max(1, w / 512)
        var minX = w
        var maxX = -1
        for y in rows {
            let row = base + y * bpr
            var x = 0
            while x < w {
                let o = x * 4
                if row[o + 3] > 16 && (row[o] > 16 || row[o + 1] > 16 || row[o + 2] > 16) {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                }
                x += step
            }
        }
        guard maxX >= minX else { return nil }
        let mid = Double(w) * 0.5
        let halfSpan = max(mid - Double(minX), Double(maxX + 1) - mid)
        return CGFloat((halfSpan * 2.0) / Double(w)) * cropWidth
    }

    /// The window you work in, at its place, one at a time; every other one is asked out as before. keepFull:
    /// the test's own (do=full keep). With one Space for all displays Chrome's would black out yours.
    func keepsPage(_ t: Tile) -> Bool {
        !keepFull && t.id != nativeTestID && focus === t && t.staged && resizing == nil && outs.isEmpty
            && (page == nil || page?.id == t.id) && !Tile.quitting && NSScreen.screensHaveSeparateSpaces
            && stageRect(t) != nil
    }

    /// Chrome says the window is in full screen. Saves exact pre-fullscreen origin BEFORE mutating mode state,
    /// suspends Split/Stack UI cleanly without calling `endSplitPair`/`gather`, opens the opaque cinema black curtain,
    /// and snaps camera & chrome behind it (never calling `glide`).
    func pageStart(_ t: Tile) {
        // Chrome says each step of its way in and out, and the window list says it every 2 s: one hold only
        guard page == nil, let d = stageRect(t) else { return }
        let keepSeen = currentScreenPointerForReanchor(t)
        let startAt = CACurrentMediaTime()
        let preCam = fly?.to ?? steering?.to ?? cam
        let origin: PageOrigin
        let wasSize: CGSize
        let mine: Bool
        if let sp = splitPair, sp.has(t.id) {
            wasSize = t.want ?? t.size
            mine = true
            origin = .split(
                pair: sp, was: wasSize, from: splitState.from, mid: splitState.mid, zoom: splitState.zoom)
        } else if let f = full, f.id == t.id {
            wasSize = t.want ?? t.size
            mine = false
            origin = .focus(was: f.was)
        } else if let f = fan, f.pile.contains(t.id) {
            wasSize = t.want ?? t.size
            mine = true
            origin = .stack(was: wasSize, cam: preCam, wasFan: f, fittedZoom: fitted[t.id])
        } else if pile(t) != nil, split(of: t) == nil {
            wasSize = t.want ?? t.size
            mine = true
            origin = .stack(was: wasSize, cam: preCam, wasFan: nil, fittedZoom: fitted[t.id])
        } else {
            wasSize = t.want ?? t.size
            mine = true
            origin = .overview(was: wasSize, cam: preCam, nearFull: preCam.near(tileView(t)))
        }

        t.hold(nil)
        endRename(commit: true)
        dropHold(t)
        if let f = full, f.id != t.id { endFull(skipNearShade: true) }
        pageOrigin = origin
        pageExiting = nil
        pageWideCrop = nil
        pageExitToOverview = false

        // Suspend Split model state immediately without popping chrome on frame 0; visual hides run inside
        // `snapBehindPageCurtain(t)` once the opaque cinema curtain covers the screen.
        if case .split = origin {
            splitState.gen += 1
            splitPair = nil
        }
        hideHead()

        if mine { full = (t.id, wasSize) }
        page = (t.id, wasSize, mine)
        t.setSkipVideoLook(true)
        playBar?.hear()
        DisplayGate.markChanged()
        t.want = nil
        if stageParts > 1, let wideStage = stageBounds.each.first {
            let initialCrop = Self.centeredWideStageCrop(stage: wideStage, partWidth: d.width, contentSpanWidth: nil)
            pageWideCrop = initialCrop
            t.region = initialCrop
        } else {
            t.region = d
        }
        if let keepSeen { reanchorPointerPreservingSeenAt(t, keep: keepSeen) }
        log("full screen: window \(t.id) stays, on a hidden display of \(Int(d.width))x\(Int(d.height))")

        // Open opaque cinema black curtain first, then snap chrome/tiles/camera atomically behind it (never glide).
        openFilm(t)
        pageGlidePending = t.id
        fly = nil
        steering = nil
        let snapWork = { [weak self, weak t] in
            guard let self, let t, self.pageGlidePending == t.id, self.page?.id == t.id else { return }
            self.pageGlidePending = nil
            self.snapBehindPageCurtain(t)
        }
        if bounds.isEmpty {
            snapWork()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + PageCover.enterBlack, execute: snapWork)
        }

        if stageParts > 1 {
            pageLookWide(t, startAt: startAt)
            narrowStage(t)
        } else {
            pageLook(t, startAt: startAt)
        }
    }

    /// Atomically snaps tile visibility, black backdrop, and camera behind the opaque cinema black curtain.
    private func snapBehindPageCurtain(_ t: Tile) {
        guard page?.id == t.id, tiles[t.id] === t else { return }
        let keepSeen = currentScreenPointerForReanchor(t)
        hideNearShade()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if case .split = pageOrigin { splitSeam?.isHidden = true }
        if case .stack(_, _, let wasFan, _) = pageOrigin, wasFan != nil { shade.isHidden = true }
        for u in tiles.values where u !== t {
            u.layer.isHidden = true
            u.shadow.isHidden = true
            u.strip.isHidden = true
        }
        t.layer.isHidden = false
        t.shadow.isHidden = true
        t.strip.isHidden = true
        t.opener?.isHidden = true
        t.badge?.isHidden = true
        if t.tilt != 0 {
            t.tilt = 0
            t.layer.transform = CATransform3DIdentity
            t.shadow.transform = CATransform3DIdentity
        }
        raise(t)
        solid(true)
        syncFocusTileScanout(t)
        cam = tileView(t)
        fly = nil
        steering = nil
        apply()
        CATransaction.commit()
        if let keepSeen { reanchorPointerPreservingSeenAt(t, keep: keepSeen) }
        fadeBars()
    }

    /// Atomically fits the full-screen tile and camera with zero flight animation.
    private func snapPageCamera(_ t: Tile) {
        guard page?.id == t.id, tiles[t.id] === t else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cam = tileView(t)
        fly = nil
        steering = nil
        apply()
        CATransaction.commit()
    }

    /// On a multi-place stage (`stageParts > 1`), reveals live centered full-screen video at ~420 ms without waiting
    /// 3 s for `narrowStage`. Waits for macOS Space completion + wide-stage AX frame, captures inside the centered
    /// 16:9 window, measures the non-black video span off-main in < 0.05 ms, refines the crop if narrower (e.g.
    /// 9:16 -> 1808x1135), snaps tile & camera behind the curtain, and reveals immediately.
    func pageLookWide(_ t: Tile, startAt: Double, _ n: Int = 0) {
        guard !Tile.quitting, page?.id == t.id, tiles[t.id] === t, stageParts > 1,
            let ax = t.ax, let fullStage = stageBounds.each.first, let part = stageRect(t)
        else { return }
        let at = CACurrentMediaTime()
        axQueue.async { [weak self, weak t] in
            let there = axFrame(ax).map { near($0, fullStage) } ?? false
            DispatchQueue.main.async {
                guard let self, let t, !Tile.quitting, self.page?.id == t.id, self.tiles[t.id] === t,
                    self.stageParts > 1, self.fills(t)
                else { return }
                let now = CACurrentMediaTime()
                let spaceReady = self.pageSpaceChangedAt > startAt || now - startAt >= 0.65
                guard (there && spaceReady) || n >= 80 else {
                    return DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self, weak t] in
                        guard let self, let t else { return }
                        self.pageLookWide(t, startAt: startAt, n + 1)
                    }
                }
                if self.pageGlidePending == t.id {
                    self.pageGlidePending = nil
                    self.snapBehindPageCurtain(t)
                }
                let initialCrop =
                    self.pageWideCrop
                    ?? Self.centeredWideStageCrop(stage: fullStage, partWidth: part.width, contentSpanWidth: nil)
                self.pageWideCrop = initialCrop
                t.region = initialCrop
                log(
                    "full screen: window \(t.id) \(there ? "fills wide stage" : "did NOT fill wide stage") after \(n) looks, \(Int((CACurrentMediaTime() - at) * 1000)) ms"
                )
                t.hold(0)
                self.takeSize(t, initialCrop.size)
                self.snapPageCamera(t)
                if t.lod.fps == 0 || t.lod.res == 0 { self.updateLOD(force: true) }
                self.streamsCheckDue = true
                self.wake()
                let since = max(self.pageSpaceChangedAt, startAt)
                self.waitAndRefineWideCrop(
                    t, fullStage: fullStage, partWidth: part.width, curCrop: initialCrop, startAt: startAt,
                    since: since, until: CACurrentMediaTime() + 0.6)
            }
        }
    }

    private func waitAndRefineWideCrop(
        _ t: Tile, fullStage: CGRect, partWidth: CGFloat, curCrop: CGRect, startAt: Double, since: Double,
        until end: Double
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self, weak t] in
            guard let self, let t, !Tile.quitting, self.page?.id == t.id, self.tiles[t.id] === t,
                self.stageParts > 1, self.pageWideCrop != nil
            else { return }
            Tile.lock.lock()
            let lastPic = t.lastPicture
            Tile.lock.unlock()
            let ready = t.sizing == nil && lastPic > since
            if !ready, CACurrentMediaTime() < end {
                return self.waitAndRefineWideCrop(
                    t, fullStage: fullStage, partWidth: partWidth, curCrop: curCrop, startAt: startAt,
                    since: since, until: end)
            }
            let (surf, _) = self.latestSurface(for: t)
            guard let surface = surf as? IOSurface else {
                self.snapPageCamera(t)
                self.fadeBars()
                self.wake()
                self.uncoverPage()
                return
            }
            surface.incrementUseCount()
            DispatchQueue.global(qos: .userInteractive).async { [weak self, weak t] in
                let spanW = Self.measureVideoSpan(in: surface, cropWidth: curCrop.width)
                surface.decrementUseCount()
                DispatchQueue.main.async {
                    guard let self, let t, !Tile.quitting, self.page?.id == t.id, self.tiles[t.id] === t,
                        self.stageParts > 1
                    else { return }
                    let keepSeen = self.currentScreenPointerForReanchor(t)
                    let refined = Self.centeredWideStageCrop(
                        stage: fullStage, partWidth: partWidth, contentSpanWidth: spanW)
                    if abs(refined.width - curCrop.width) > 2 {
                        self.pageWideCrop = refined
                        t.region = refined
                        self.takeSize(t, refined.size)
                        self.snapPageCamera(t)
                        self.streamsCheckDue = true
                        self.fadeBars()
                        self.wake()
                        self.filmPlays(t, startAt: startAt, targetSize: refined.size, cap: 0.35)
                    } else {
                        self.snapPageCamera(t)
                        self.fadeBars()
                        self.wake()
                        self.uncoverPage()
                    }
                    if let keepSeen {
                        self.reanchorPointerPreservingSeenAt(t, keep: keepSeen)
                    } else if self.inside === t, let r = self.place(t) {
                        hand?.aim(self.handMap(t, r))
                    }
                }
            }
        }
    }

    /// Polls every 25 ms until Chrome fills the 1-place stage (requiring `pageSpaceChangedAt > startAt` on fresh entry,
    /// or AX size match alone after silent `narrowStage`), then snaps tile & camera and lifts any active curtain.
    func pageLook(_ t: Tile, startAt: Double = 0, afterNarrow: Bool = false, _ n: Int = 0) {
        guard !Tile.quitting, page?.id == t.id, tiles[t.id] === t, let ax = t.ax, let to = stageRect(t) else { return }
        let at = CACurrentMediaTime()
        axQueue.async { [weak self, weak t] in
            let there = axFrame(ax).map { near($0, to) } ?? false
            DispatchQueue.main.async {
                // you left it meanwhile: askPageOut has it
                guard let self, let t, !Tile.quitting, self.page?.id == t.id, self.tiles[t.id] === t, self.fills(t)
                else { return }
                let now = CACurrentMediaTime()
                let spaceReady =
                    afterNarrow || startAt <= 0 || self.pageSpaceChangedAt > startAt || now - startAt >= 0.65
                guard (there && spaceReady) || n >= 80 else {
                    return DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self, weak t] in
                        guard let self, let t else { return }
                        self.pageLook(t, startAt: startAt, afterNarrow: afterNarrow, n + 1)
                    }
                }
                if !afterNarrow, self.pageGlidePending == t.id {
                    self.pageGlidePending = nil
                    self.snapBehindPageCurtain(t)
                }
                log(
                    "full screen: window \(t.id) \(there ? "fills the hidden display" : "did NOT fill it") after \(n) looks, \(Int((CACurrentMediaTime() - at) * 1000)) ms for the last"
                )
                let keepSeen = self.currentScreenPointerForReanchor(t)
                t.region = to
                t.hold(0)
                self.takeSize(t, to.size)
                // Only snap camera immediately if `t.sizing == nil`; otherwise `sized(t)` snaps `cam` atomically with
                // `setSize(t)` when the narrowed frame arrives, preventing a temporary +11.6% zoom-crop pop.
                if t.sizing == nil { self.snapPageCamera(t) }
                if let keepSeen {
                    self.reanchorPointerPreservingSeenAt(t, keep: keepSeen)
                } else if self.inside === t {
                    hand?.aim(self.handMap(t, to))
                }
                self.fadeBars()
                self.wake()
                if !afterNarrow { self.filmPlays(t, startAt: startAt, targetSize: to.size) }
            }
        }
    }
    /// Focus ended (the view left the window, another window): the page goes out of full screen too. pageEnd
    /// follows on Chrome's word.
    func askPageOut(_ t: Tile) {
        log("full screen: window \(t.id) asked out, focus is over")
        pageExitToOverview = false
        if focus === t { closeFilm(t) } else { uncoverPage() }
        t.hold(nil)
        pagesOut(quick: true) { [weak self, weak t] ok in
            guard let self, let t, self.page?.id == t.id else { return }
            // Chrome keeps it there: its live picture, not a frozen one. The window list asks again
            // (refresh)
            if ok {
                self.pageEnd(t)
            } else {
                t.hold(0)
                self.uncoverPage()
            }
        }
    }
    /// Exits a page's full screen straight to Overview behind the opaque cinema black curtain so `solid(true)`
    /// never fights `endFull`'s `solid(false)` and the Overview camera is computed after `t.size` is restored.
    func exitPageToOverview(_ t: Tile) {
        guard page?.id == t.id else { return }
        pageExitToOverview = true
        closeFilm(t)
        t.hold(nil)
        pagesOut(quick: true) { [weak self, weak t] ok in
            guard let self, let t, self.page?.id == t.id else {
                self?.pageExitToOverview = false
                return
            }
            if ok {
                self.pageEnd(t)
            } else {
                self.pageExitToOverview = false
                t.hold(0)
                self.uncoverPage()
            }
        }
    }
    /// Pure non-blocking `pageUp` predicate: evaluates tracked page full-screen state plus asynchronously refreshed
    /// AXObserver full-screen cache without issuing synchronous main-thread AX IPC.
    static func isPageUpState(
        waited: Bool,
        trackedPageID: CGWindowID?,
        picturesKept: Bool,
        tiles: [(id: CGWindowID, held: Bool, hasAXAndApp: Bool, isFocus: Bool, cachedAXFull: Bool?)]
    ) -> Bool {
        tiles.contains { t in
            let on = (t.held && !picturesKept) || trackedPageID == t.id
            guard on || t.isFocus, t.hasAXAndApp else { return false }
            // Only an explicit Chrome `false` after a recent `pagesOut` proves a tracked/held page is out;
            // an unanswered/nil AX cache entry never clears a tracked/held page.
            if on { return !waited || t.cachedAXFull != false }
            return t.cachedAXFull == true
        }
    }

    /// True when a full-screen or virtual-display transition must verify with Chrome off-main via `pagesOut`
    /// rather than trusting an unverified/stale cache entry (e.g. a focused browser tile right after pressing `f`).
    static func needsPageOutVerification(
        waited: Bool,
        trackedPageID: CGWindowID?,
        picturesKept: Bool,
        tiles: [(id: CGWindowID, held: Bool, hasAXAndApp: Bool, isFocus: Bool, cachedAXFull: Bool?)]
    ) -> Bool {
        if isPageUpState(waited: waited, trackedPageID: trackedPageID, picturesKept: picturesKept, tiles: tiles) {
            return true
        }
        guard !waited else { return false }
        return tiles.contains { t in
            t.hasAXAndApp && (t.isFocus || (t.held && !picturesKept) || trackedPageID == t.id)
        }
    }

    private func pageUpSnapshot() -> [(
        id: CGWindowID, held: Bool, hasAXAndApp: Bool, isFocus: Bool, cachedAXFull: Bool?
    )] {
        tiles.values.map { t in
            (
                id: t.id,
                held: held(t),
                hasAXAndApp: t.ax != nil && t.app != nil,
                isFocus: focus === t,
                cachedAXFull: axFullScreenCache[t.id]
            )
        }
    }

    /// A window in a page's full screen, or on its way in or out. Strictly non-blocking on the main thread:
    /// uses tracked `page`/`held` state plus `axFullScreenCache` updated off-main by AXObserver/`pagesOut`/`pageCheck`.
    var pageUp: Bool {
        Self.isPageUpState(
            waited: CACurrentMediaTime() - outAt < 2,
            trackedPageID: page?.id,
            picturesKept: picturesKept,
            tiles: pageUpSnapshot())
    }

    /// Conservative check for display/full-screen/quit transitions: requires a live off-main `pagesOut` query
    /// whenever a focused/tracked browser window hasn't been confirmed out within the last 4 s (longer than
    /// `DisplayGate.quietSeconds` + timer jitter so a queued toggle never loops back into a second `pagesOut`).
    var needsPageOutCheck: Bool {
        Self.needsPageOutVerification(
            waited: CACurrentMediaTime() - outAt < 4.0,
            trackedPageID: page?.id,
            picturesKept: picturesKept,
            tiles: pageUpSnapshot())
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
        var wasIn = false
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
            let pairs: [(id: CGWindowID, ax: AXUIElement)] = tiles.values.compactMap { t in
                guard held(t) || page?.id == t.id || focus === t, let ax = t.ax else { return nil }
                return (t.id, ax)
            }
            let ax = pairs.map(\.ax)
            axQueue.async { [weak self] in
                let said = ax.map(axFull)
                let left = zip(ax, said).filter { $1 != false }.map(\.0)
                let updatedCache = zip(pairs.map(\.id), said).compactMap { id, val in val.map { (id, $0) } }
                if n % 5 == 0 {
                    left.forEach { AXUIElementSetAttributeValue($0, "AXFullScreen" as CFString, kCFBooleanFalse) }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    for (id, val) in updatedCache { self.axFullScreenCache[id] = val }
                    let s = CACurrentMediaTime() - t0
                    if said.contains(true) { wasIn = true }
                    if left.isEmpty {
                        // its way out is a change too, also of a window that was no `page`: what waits for this may end a
                        // hidden display next
                        if wasIn { DisplayGate.markChanged() }
                        wasIn = false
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
        let tid = t.id
        axQueue.async { [weak self, weak t] in
            let full = axFull(ax)
            DispatchQueue.main.async {
                guard let self, let t, !Tile.quitting, self.tiles[t.id] === t else { return }
                if let full { self.axFullScreenCache[tid] = full }
                if full == false {
                    self.pageEnd(t)
                } else if full == true, self.page?.id == t.id, self.pageCover?.closing == true {
                    // False-alarm resize while Chrome stayed in full screen: release any early exit hold/cover.
                    t.hold(0)
                    self.uncoverPage()
                }
            }
        }
    }
    /// Chrome's window is out of full screen (Escape, f, the page's button, askPageOut): covers cleanly with the
    /// cinema exit curtain, restores the exact saved `PageOrigin` (Split, Fanned Stack, Collapsed Stack, Overview,
    /// or Focus Mode) atomically behind the curtain, stages the window back at its restored size, and lifts the
    /// curtain once a clean post-Space frame lands. Invokes `onRestored` immediately after `restorePageOrigin`
    /// and `finishCloseFilm` complete so follow-up transitions never race `PageCover.exitBlack`.
    func pageEnd(_ t: Tile, onRestored: (() -> Void)? = nil) {
        guard let p = page, p.id == t.id else {
            onRestored?()
            return
        }
        let keepSeen = currentScreenPointerForReanchor(t)
        let savedOrigin = pageOrigin
        let goingOverview = pageExitToOverview
        pageExitToOverview = false
        let there = goingOverview || (focus === t && (pageGlidePending == t.id || (fly?.to ?? cam).near(tileView(t))))
        let enterCovered = pageCover?.closing == false
        let exitStartAt = CACurrentMediaTime()

        pageOrigin = nil
        pageWideCrop = nil
        pageExiting = t.id
        if there || enterCovered {
            closeFilm(t, instantBlack: enterCovered)
        }
        page = nil
        axFullScreenCache[t.id] = false
        resetTransparentCursorToArrow()
        if let keepSeen { reanchorPointerPreservingSeenAt(t, keep: keepSeen) }
        t.setSkipVideoLook(false)
        playBar?.hear()
        pageOutAt = exitStartAt
        setLive()  // lazily restore multi-slot display when idle
        DisplayGate.markChanged()
        t.hold(nil)
        log("full screen: window \(t.id) is out, back to its place")

        let restore = { [weak self, weak t] in
            guard let self else { return }
            guard let t, self.tiles[t.id] === t else {
                if self.pageExiting == p.id { self.pageExiting = nil }
                if p.mine { self.full = nil }
                self.solid(false)
                self.uncoverPage()
                onRestored?()
                return
            }
            self.restorePageOrigin(
                savedOrigin, fallback: p, for: t, there: there, keepSeen: keepSeen, toOverview: goingOverview)
            self.finishCloseFilm(t, exitStartAt: exitStartAt)
            onRestored?()
        }

        let curtainWait: Double
        if !there || enterCovered || calm || bounds.isEmpty {
            curtainWait = 0
        } else if let c = pageCover, c.closing {
            curtainWait = max(0, PageCover.exitBlack - c.age)
        } else {
            curtainWait = 0
        }
        if curtainWait <= 0.002 {
            restore()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + curtainWait, execute: restore)
        }
    }

    private func restorePageOrigin(
        _ origin: PageOrigin?, fallback p: (id: CGWindowID, was: CGSize, mine: Bool), for t: Tile, there: Bool,
        keepSeen: CGPoint?, toOverview: Bool = false
    ) {
        let keep = currentScreenPointerForReanchor(t) ?? keepSeen
        let origin =
            origin
            ?? (p.mine
                ? .overview(was: p.was, cam: viewHome ?? tileView(t), nearFull: false)
                : .focus(was: full?.was ?? p.was))
        let rawSize: CGSize
        let isWhole: Bool
        switch origin {
        case .focus(let origWas):
            if there && !toOverview {
                rawSize = bounds.isEmpty ? p.was : focusSize
                isWhole = true
            } else {
                rawSize = origWas
                isWhole = split(of: t) != nil
            }
        case .split(let pair, let was, _, _, _):
            if !toOverview, tiles[pair.left] != nil, tiles[pair.right] != nil, splits.contains(where: pair.same) {
                let s = halves(pair.ratio)
                rawSize = t.id == pair.left ? s.left : s.right
                isWhole = true
            } else {
                rawSize = was
                isWhole = split(of: t) != nil
            }
        case .stack(let was, _, _, _):
            rawSize = was
            isWhole = false
        case .overview(let was, _, _):
            rawSize = was
            isWhole = split(of: t) != nil
        }

        let cap = isWhole ? CanvasView.tileSize : CanvasView.workSize
        let restoredSize = CGSize(
            width: min(max(rawSize.width, 64), cap.width), height: min(max(rawSize.height, 64), cap.height))
        t.sizing = nil
        t.want = nil
        t.morphHold = nil
        t.size = restoredSize

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if toOverview {
            if full?.id == t.id {
                full = nil
                dwellAt = 0
                hideHead()
            }
            if splitPair != nil {
                detachSplitSeam()
                splitPair = nil
            }
            solid(false)
            if case .split(let pair, _, _, let mid, let zoom) = origin {
                if let lt = tiles[pair.left], let rt = tiles[pair.right], splits.contains(where: pair.same) {
                    dropHold(lt)
                    dropHold(rt)
                    fitted[lt.id] = nil
                    fitted[rt.id] = nil
                    let lPos = leftSpot(pair, mid: mid, zoom: zoom)
                    setSize(lt, zoom: zoom, centre: lPos)
                    if let b = besideLeft(pair) { setSize(rt, zoom: b.zoom, centre: b.at) }
                    for h in [lt, rt] {
                        h.layer.isHidden = false
                        h.shadow.isHidden = false
                        h.strip.isHidden = false
                    }
                } else {
                    dropHold(t)
                    fitted[t.id] = nil
                    setSize(t, zoom: zoom, centre: mid)
                    t.layer.isHidden = false
                    t.shadow.isHidden = false
                    t.strip.isHidden = isHiddenCard(t)
                }
            } else if case .stack(_, _, let wasFan, let fittedZoom) = origin {
                fitted[t.id] = fittedZoom
                if let f = wasFan, fan != nil {
                    setSize(t, zoom: fittedZoom?.fit ?? t.zoom, centre: t.layer.position)
                    shade.isHidden = false
                    for id in f.pile {
                        if let c = tiles[id] {
                            c.layer.isHidden = false
                            c.shadow.isHidden = false
                            c.strip.isHidden = false
                        }
                    }
                    dimOthers(fan)
                } else {
                    setSize(t, zoom: fittedZoom?.fit ?? ownZoom(t), centre: t.layer.position)
                }
            } else {
                setSize(t, zoom: t.zoom, centre: t.layer.position)
                t.layer.isHidden = false
                t.shadow.isHidden = false
                t.strip.isHidden = isHiddenCard(t)
            }
        } else {
            switch origin {
            case .focus(let origWas):
                if there {
                    full = (t.id, origWas)
                    setSize(t, zoom: t.zoom, centre: t.layer.position)
                    t.layer.isHidden = false
                    t.shadow.isHidden = true
                    t.strip.isHidden = true
                    solid(true)
                    syncFocusTileScanout(t)
                    cam = tileView(t)
                    fly = nil
                    steering = nil
                    apply()
                } else {
                    if full?.id == t.id {
                        full = nil
                        dwellAt = 0
                        hideHead()
                    }
                    if full == nil, splitPair == nil { solid(false) }
                    setSize(t, zoom: t.zoom, centre: t.layer.position)
                    if !bg.isHidden {
                        t.layer.isHidden = false
                        t.shadow.isHidden = false
                        t.strip.isHidden = isHiddenCard(t)
                    }
                }
            case .split(let pair, _, let from, let mid, let zoom):
                if full?.id == t.id {
                    full = nil
                    dwellAt = 0
                    hideHead()
                }
                let adaptedFrom = adaptCamera(from)
                if there {
                    splitState.from = adaptedFrom
                    splitState.mid = mid
                    splitState.zoom = zoom
                    if let lt = tiles[pair.left], let rt = tiles[pair.right], splits.contains(where: pair.same) {
                        splitPair = pair
                        // Layout before liveHalves so `l.want` reflects the current screen geometry before `place(rt)` runs.
                        layoutSplitPair(pair, animated: false)
                        liveHalves(lt, rt)
                        // Sizes already match restored split geometry; drop any redundant holdPart overlays.
                        dropHold(lt)
                        dropHold(rt)
                        solid(true)
                        for h in [lt, rt] {
                            h.layer.backgroundColor = .black
                            syncFocusTileScanout(h)
                        }
                        let other = t === lt ? rt : lt
                        if let ax = other.ax {
                            focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) }
                        }
                    } else {
                        detachSplitSeam()
                        splitPair = nil
                        if full == nil { solid(false) }
                        fitted[t.id] = nil
                        setSize(t, zoom: ownZoom(t), centre: t.layer.position)
                        cam = adaptedFrom
                        fly = nil
                        steering = nil
                        apply()
                    }
                } else {
                    if splitPair == nil { detachSplitSeam() }
                    if full == nil, splitPair == nil { solid(false) }
                    if let lt = tiles[pair.left], let rt = tiles[pair.right], splits.contains(where: pair.same) {
                        if splitPair?.same(pair) != true {
                            dropHold(lt)
                            dropHold(rt)
                            fitted[lt.id] = nil
                            fitted[rt.id] = nil
                            let lPos = leftSpot(pair, mid: mid, zoom: zoom)
                            setSize(lt, zoom: zoom, centre: lPos)
                            if let b = besideLeft(pair) { setSize(rt, zoom: b.zoom, centre: b.at) }
                            if !bg.isHidden {
                                for h in [lt, rt] {
                                    h.layer.isHidden = false
                                    h.shadow.isHidden = false
                                    h.strip.isHidden = false
                                }
                            }
                        }
                    } else {
                        dropHold(t)
                        fitted[t.id] = nil
                        setSize(t, zoom: zoom, centre: mid)
                        if !bg.isHidden {
                            t.layer.isHidden = false
                            t.shadow.isHidden = false
                            t.strip.isHidden = isHiddenCard(t)
                        }
                    }
                }
            case .stack(_, let savedCam, let wasFan, let fittedZoom):
                if full?.id == t.id {
                    full = nil
                    dwellAt = 0
                    hideHead()
                }
                if full == nil, splitPair == nil { solid(false) }
                if splitPair?.has(t.id) != true { fitted[t.id] = fittedZoom }
                if let f = wasFan, fan != nil {
                    setSize(t, zoom: fittedZoom?.fit ?? t.zoom, centre: t.layer.position)
                    if !bg.isHidden {
                        shade.isHidden = false
                        for id in f.pile {
                            if let c = tiles[id] {
                                c.layer.isHidden = false
                                c.shadow.isHidden = false
                                c.strip.isHidden = false
                            }
                        }
                        dimOthers(fan)
                    }
                    if there {
                        cam = adaptCamera(savedCam)
                        fly = nil
                        steering = nil
                        apply()
                    }
                } else {
                    setSize(t, zoom: fittedZoom?.fit ?? ownZoom(t), centre: t.layer.position)
                    if there {
                        cam = adaptCamera(savedCam)
                        fly = nil
                        steering = nil
                        apply()
                    }
                }
            case .overview(_, let savedCam, let nearFull):
                if full?.id == t.id {
                    full = nil
                    dwellAt = 0
                    hideHead()
                }
                if full == nil, splitPair == nil { solid(false) }
                setSize(t, zoom: t.zoom, centre: t.layer.position)
                if !bg.isHidden {
                    t.layer.isHidden = false
                    t.shadow.isHidden = false
                    t.strip.isHidden = isHiddenCard(t)
                }
                if there {
                    cam = nearFull ? tileView(t) : adaptCamera(savedCam)
                    fly = nil
                    steering = nil
                    apply()
                }
            }
        }
        CATransaction.commit()

        switch origin {
        case .stack(_, _, let wasFan, _):
            if wasFan != nil, fan != nil {
                refan()
                recenterShade()
            } else if full == nil, splitPair == nil {
                layPiles()
                dressStrips()
                updateNearShade()
            }
        case .overview:
            if full == nil, splitPair == nil {
                if split(of: t) != nil || pile(t) != nil {
                    layPiles()
                    dressStrips()
                }
                updateNearShade()
            }
        case .focus, .split:
            if full == nil, splitPair == nil {
                layPiles()
                dressStrips()
                updateNearShade()
            }
        }

        if toOverview, let target = overviewTargetCamera(from: cam) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cam = target
            fly = nil
            steering = nil
            apply()
            CATransaction.commit()
        }

        t.region = place(t)
        if inside === t, let keep {
            let f = screenRect(t)
            let vp = viewPoint(keep)
            let validInTile =
                f.width > 0 && f.height > 0 && f.contains(keep)
                && (edgeToEdge(t) ? !atCorner(keep, of: f, shown(t)) : inPage(keep, of: f, shown(t)))
                && underPointer(vp).1 === t
            if validInTile {
                reanchorPointerPreservingSeenAt(t, keep: keep)
            } else {
                let staysFocused = full?.id == t.id || splitPair?.has(t.id) == true
                endInside(why: staysFocused ? "edge" : "overview", to: keep, yours: staysFocused)
                warp(keep)
                seenAt = keep
            }
        }
        if t.ax != nil {
            t.staged = false
            stageIt(t)
        }
        // Resume any sibling streams suspended during narrowStage and refresh chrome cleanly.
        settled = false
        streamsCheckDue = true
        updateLOD(force: true)
        fadeBars()
        wake()
    }
}

/// The canvas's window. Every way in or out of its full screen comes through here (the green button, the View menu,
/// Settings, the launch, the quit): never while a page of Chrome's is in full screen, nor within 2.6 s of another
/// display change (DisplayGate). Only a quit does not wait for that: its timer counts from the ask (leaveTimeout).
class CanvasWindow: NSWindow {
    var toggledAt = 0.0  // when the last change really began: the quit's timer counts from here
    private var turn = false  // this call is the wait's own (pagesOut), not a new one
    private var waiting = false  // for DisplayGate: more presses in the wait are the same one
    private var waitGen = 0
    /// True while a full-screen toggle is queued waiting for DisplayGate's quiet window.
    var isWaitingForFullScreen: Bool { waiting }
    /// Invalidates any pending DisplayGate full-screen wait so a fresh revive or launch toggle is never dropped.
    func cancelPendingFullScreen() {
        waitGen += 1
        waiting = false
    }
    enum FailedPageOutResolution: Equatable {
        case orderOutForMacEnds
        case abortUserQuit
        case toastOnly
    }

    /// Pure resolution when `pagesOut` returns `false` inside `CanvasWindow.toggleFullScreen`:
    /// never bypass `DisplayGate` with `toggleNow` while Chrome is still in native full screen.
    static func resolveFailedPageOutOnToggle(leaving: Bool, macEnds: Bool) -> FailedPageOutResolution {
        guard leaving else { return .toastOnly }
        return macEnds ? .orderOutForMacEnds : .abortUserQuit
    }

    override func toggleFullScreen(_ sender: Any?) {
        guard let v = contentView as? CanvasView,
            v.pageUp || (!turn && (v.needsPageOutCheck || v.outs.contains(where: { !$0.quick })))
        else {
            guard DisplayGate.isQuiet() || (NSApp.delegate as? AppDelegate)?.leaving == true else {
                return toggleWhenQuiet(sender)
            }
            return toggleNow(sender)
        }
        log("full screen: the canvas waits its turn")
        v.pagesOut { [weak self, weak v] ok in
            guard let self, let v else { return }
            let app = NSApp.delegate as? AppDelegate
            let leaving = app?.leaving == true
            if ok {
                self.turn = true
                self.toggleFullScreen(sender)
                self.turn = false
            } else {
                switch Self.resolveFailedPageOutOnToggle(
                    leaving: leaving, macEnds: app?.quitPhase.macWaits == true)
                {
                case .orderOutForMacEnds, .abortUserQuit:
                    app?.handleFullScreenPageStaysOnQuit()
                case .toastOnly:
                    v.showToast(Copy.Toast.pageStays)
                }
            }
        }
    }
    private func toggleWhenQuiet(_ sender: Any?) {
        guard !waiting, (contentView as? CanvasView)?.systemAsleep != true else { return }
        waiting = true
        waitGen += 1
        let gen = waitGen
        let full = styleMask.contains(.fullScreen)
        log("full screen: waits \(Int(DisplayGate.remaining() * 1000)) ms for the last display change")
        let enqueued = DisplayGate.enqueue(
            kind: .fullScreen,
            coalesceKey: "toggleFullScreenWindow",
            shouldRun: { [weak self] in
                guard let self, self.waitGen == gen else { return false }
                let app = NSApp.delegate as? AppDelegate
                return app?.leaving != true && app?.gone != true
                    && (self.contentView as? CanvasView)?.systemAsleep != true
                    && self.styleMask.contains(.fullScreen) == full
            },
            onDrop: { [weak self] in
                guard let self, self.waitGen == gen else { return }
                self.waiting = false
            }
        ) { [weak self] in
            guard let self, self.waitGen == gen else { return }
            self.waiting = false
            if let v = self.contentView as? CanvasView, v.needsPageOutCheck {
                self.toggleFullScreen(sender)
            } else {
                self.toggleNow(sender)
            }
        }
        if !enqueued { waiting = false }
    }
    func toggleNow(_ sender: Any?) {
        let now = CACurrentMediaTime()
        toggledAt = now
        DisplayGate.markChanged(at: now)
        super.toggleFullScreen(sender)
    }
}
