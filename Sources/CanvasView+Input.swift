// CanvasView input: mouse, scroll, pinch, keys, hot keys, new-window menus.
import AppKit
import Carbon.HIToolbox

extension CanvasView {
    /// The keys that work from anywhere in the workbench, also while the keyboard is in a tile (Chrome and
    /// macOS use none): 1 = option-tab, 11...19 = control-option-1...9, 21...24 = control-option-arrow, 50 and
    /// 51 = control-option-[ and ], 52 = -K (switcher), 43 = -J (scenes), 53 = -/ (shortcut sheet), 56 = -V (the
    /// playing video), 55 = Command-Q while it would quit a tile's app (quitHeld): Chukki quits instead, 54 =
    /// control-option-backtick (the window you worked in last, and back).
    func hotKey(_ id: Int) {
        clearSwipeFreeze()
        dismissQuickPeek(animated: false)
        // Tooltip-proof capture: run BEFORE sending Escape to Chrome popups or calling leaveTile().
        if id == 47, window?.isOnActiveSpace == true {
            return captureWindowScreenshot()
        }
        if id == 48, window?.isOnActiveSpace == true {
            return toggleWindowRecording()
        }
        if id == 49, window?.isOnActiveSpace == true {
            return ocrWindowText()
        }
        // Command-Q with the keyboard in a window showed a toast and quit nothing. You see one app, Chukki:
        // it quits, Chrome stays.
        if id == 55, let t = inside ?? focus {
            log(
                "keys: command-Q in window \(t.id), pointer \(inside == nil ? "on the canvas" : "in it"): Chukki quits, \(t.app?.localizedName ?? "Chrome") stays"
            )
            (NSApp.delegate as? AppDelegate)?.quitBy = "the key q in window \(t.id)"
            return RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
            // Runs from the run loop, as SIGTERM's quit does (AppDelegate.swift): a quit in full screen
            // waits for the window, so neither this hot key handler nor a main-queue block may block on it.
        }
        // from a window you moved out, on your desktop
        if window?.isOnActiveSpace != true, id >= 60, id - 60 < AppDelegate.menuKeys.count,
            AppDelegate.menuKeys[id - 60].id == "bringBack"
        {
            return bringBackFront()
        }
        guard window?.isOnActiveSpace == true else { return }
        hotNow = true
        defer { hotNow = false }
        endLostPress()
        // BREAK-IT 13: an arrange or a jump flew the view out from under the hand, and one undo undid both
        guard drag == nil, resizing == nil, !isDraggingZone else {
            return log("keys: hot key \(id) during a drag, not taken")
        }
        // A Chrome menu open in the tile you leave would stay open on the stage. Escape closes it: sent to
        // Chrome's process only, never to the system's event stream, and only when Chrome has a window at
        // the pop-up menu layer (101). Read from the menu look's list (at most 1/30 s old with a menu open,
        // 0.2 s else), so no window list on the main thread.
        // the process of the tile you are in: Chrome's, or X's
        if let pid = inside?.pid, popups.contains(where: { $0.layer == 101 }) {
            for down in [true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Escape), keyDown: down)?.postToPid(pid)
            }
            log("menu: Escape to Chrome before the jump, a menu was open")
        }
        // the interactive tour's own small desk answers the key, and your windows stay where they are
        if modal != nil, let tour { return tour.input.send(.key(id)) }
        if let m = modal {  // a hot key closes the modal panel; the one that opened it only closes it
            let isCloseHotKey =
                id >= 60 && id - 60 < AppDelegate.menuKeys.count && AppDelegate.menuKeys[id - 60].id == "closeWindow"
            let again =
                (id == 52 && m.kind == .switcher) || (id == 53 && m.kind == .sheet) || (id == 43 && m.kind == .scenes)
                || (isCloseHotKey && m.kind == .closeConfirm)
            closeModal()
            if again { return }
        }
        closeNewWindowPopover(animated: false, restoreFocus: false)
        closeTabDrawer(animated: false, restoreFocus: false)
        if isCutoutCropActive { cancelCutoutCrop() }
        if wipeCompareOverlay != nil { dismissWipeCompare() }
        if id == 52 { return openSwitcher() }
        if id == 43 { return openScenes() }
        if id == 53 { return openShortcuts() }
        if id == 40 {
            if fan != nil { gather() } else if let t = keyPile() { fanOut(t) }
            return
            // control-option-S: fan out the pile you point at, else the one with the keyboard (or
            // nearest the middle), again: gather
        }
        if id == 41 { return focusSplitPair() }
        if id == 39 { return toggleSplitWithLast() }
        if id == 42 { return swapSplitPair() }
        if id == 44 { return toggleFilterLensBar() }
        if id == 45 {
            _ = toggleLinkedScroll()
            return
        }
        if id == 46 { return reloadBothSplitPanes() }
        if id == 1 { return goPointed() }
        if id == 57 {
            if let t = pointed() ?? focus ?? ordered.max(by: { $0.used < $1.used }) {
                leaveTile()
                focusWindow(t)
            }
            return
        }  // control-option-Return: the window you point at, else the one with the keyboard, fills the screen, and back
        if id == 58 { return toggleLock() }  // control-option-L: Lock.swift
        if id == 59 { return toggleZenMode() }  // control-option-Z: ZenMode.swift
        if id >= 60, id - 60 < AppDelegate.menuKeys.count {  // as its menu item: grey there, it does nothing here
            let act = AppDelegate.menuKeys[id - 60].act
            guard
                (NSApp.delegate as? AppDelegate)?.validateMenuItem(
                    NSMenuItem(title: "", action: act, keyEquivalent: "")) == true
            else { return }
            haptic(.press)
            NSApp.sendAction(act, to: NSApp.delegate, from: nil)
            return
        }
        if id == 56 { return goVideo() }  // control-option-V: the window that plays a video
        if id == 50 || id == 51 { return goHistory(id == 50 ? -1 : 1) }
        if id >= 30, id < 30 + Layout.allCases.count {
            leaveTile()
            return arrange(Layout.allCases[id - 30])
        }  // control-option-G, P, F, T, R
        var to: Tile?
        // a stack or a split is one window here; in an open split the other half is one too
        let mine = splitPair == nil ? focus.flatMap(split) : nil
        let others = ordered.filter { !isUnder($0) && mine?.has($0.id) != true }
        if id >= 11, id <= 19 {
            let o = ordered
            if id - 11 < o.count { to = o[id - 11] }
        } else if id >= 21, id <= 24 {
            // in an open stack: from card to card
            let here = fan.map { f in focus.flatMap { fanned($0.id) ? $0 : nil } ?? tiles[f.pile[f.pick]] } ?? focus
            let from =
                here.map { CGPoint(x: $0.layer.frame.midX, y: $0.layer.frame.midY) }
                ?? cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
            // left, right, up, down: the canvas's y grows upward
            let d = [CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1)][id - 21]
            // a pile is one tile for the arrows
            to = neighbour(of: from, d, others.filter { $0 !== here && (fan == nil || fanned($0.id)) })
        } else if id == 54 {
            to = others.filter { $0 !== focus }.max { $0.used < $1.used }
        }  // focusOn sets used, so 2 windows toggle; with more, the newest other one
        guard let t = to, t.staged else { return }
        log("jump: to window \(t.id) by key \(id)")
        leaveTile()
        jump(to: t)
    }
    /// The nearest of `ts` in direction d from a point of the world.
    func neighbour(of from: CGPoint, _ d: CGPoint, _ ts: [Tile]) -> Tile? {
        ts.compactMap { t -> (Tile, CGFloat)? in
            let v = CGPoint(x: t.layer.frame.midX - from.x, y: t.layer.frame.midY - from.y)
            let along = v.x * d.x + v.y * d.y
            let across = abs(v.x * d.y - v.y * d.x)
            return along > 0 && across <= along * 1.5 ? (t, hypot(v.x, v.y)) : nil
        }.min { $0.1 < $1.1 }?.0
    }
    /// Pasteboard types accepted by `CanvasView` for external file, screenshot thumbnail, image promise, and link drags.
    static var externalDraggedTypes: [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL, .URL, .string, .png, .tiff, .pdf, .html, .rtf,
            NSPasteboard.PasteboardType("public.image"),
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("public.data"),
        ]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        return types
    }

    /// Pure timing rule for entering a tile during an external file, screenshot, or link drag:
    /// - Primary tile (Focus Mode, focused tile, Near-Full, or Split Focus half) inside its 24 pt interior:
    ///   enter after 0.06 s even while moving smoothly toward a drop target.
    /// - Overview / non-primary tile (or outer border): enter after 0.10 s stillness (< 16 pt) or 0.22 s hover.
    static func shouldEnterTileForDrag(
        now: Double, enteredAt: Double, stillSince: Double, distanceMoved: CGFloat,
        isPrimaryTile: Bool, inInterior: Bool
    ) -> Bool {
        let dwell = now - enteredAt
        if isPrimaryTile && inInterior {
            return dwell >= 0.06
        }
        let still = distanceMoved < 16 && (now - stillSince) >= 0.10
        return still || dwell >= 0.22
    }

    /// A file, link or picture dragged from another app onto a tile goes in to the tile at that point, with no
    /// click and no flight. The real pointer, still dragging, is then over the window on the stage, and Chrome
    /// takes the drop (an upload field, a link that opens). A drag that started here is not one. A 10 pt margin
    /// around the screen edge keeps drags aimed at the Dock, hot corners, or other Spaces on the real screen.
    /// Picks a concrete accepted `NSDragOperation` from the drag source's mask so AppKit keeps delivering
    /// `draggingUpdated` events across dwell timing and handoff onto the hidden display.
    static func externalDragOperation(mask: NSDragOperation) -> NSDragOperation {
        if mask.contains(.copy) { return .copy }
        if mask.contains(.generic) { return .generic }
        if mask.contains(.link) { return .link }
        if mask.contains(.move) { return .move }
        return mask.isEmpty ? .copy : mask
    }

    /// True when hovering `targetID` during an external drag should immediately focus and raise that tile
    /// on frame 0 so its browser window is on top of its stage slot before the dragging pointer enters.
    static func shouldPreFocusDragTarget(
        currentFocusID: CGWindowID?, targetID: CGWindowID, isSharedPaused: Bool
    ) -> Bool {
        currentFocusID != targetID || isSharedPaused
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        clearStaleShotGuardOnCanvasClick()
        dropAt = nil
        if s.draggingSource == nil, inside != nil, modal == nil, newWindowPopover == nil {
            leaveTile(why: "external drag", yours: false)
        }
        let op = draggingUpdated(s)
        if s.draggingSource == nil, inside == nil, modal == nil, newWindowPopover == nil {
            return op.isEmpty ? Self.externalDragOperation(mask: s.draggingSourceOperationMask) : op
        }
        return op
    }
    override func draggingExited(_ s: NSDraggingInfo?) {
        dropAt = nil
        clearContextDropRing()
    }
    override func draggingEnded(_ s: NSDraggingInfo) {
        dropAt = nil
        clearContextDropRing()
        if NSEvent.pressedMouseButtons == 0, dropping {
            dropping = false
            wideTill = min(wideTill, CACurrentMediaTime() + 0.25)
            lookSoon = max(lookSoon, CACurrentMediaTime() + 0.35)
            wakeLookTimer(urgent: true)
        }
    }
    /// During external drag hover (e.g. screenshot thumbnail drag), only AX-raise the hovered tile without
    /// activating its browser app until dwell triggers `goIn`.
    static func shouldActivateAppDuringDragHover() -> Bool { false }

    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let p = convert(s.draggingLocation, from: nil)
        if let thumb = s.draggingSource as? CaptureThumbView, thumb.artifact != nil {
            if let target = contextDropTile(at: p) {
                showContextDropRing(on: target)
                return .copy
            }
            clearContextDropRing()
            return []
        }
        let now = CACurrentMediaTime()
        guard s.draggingSource == nil, inside == nil, modal == nil, newWindowPopover == nil,
            bounds.insetBy(dx: 10, dy: 10).contains(p),
            let rawT = underPointer(p).1
        else {
            dropAt = nil
            clearContextDropRing()
            return []
        }
        let t = isHiddenCard(rawT) ? (pile(rawT)?.first ?? rawT) : rawT
        guard t.staged, t.paused == nil || (t.paused == .shared && t.ax != nil && t.app != nil) else {
            dropAt = nil
            clearContextDropRing()
            return []
        }
        let r = cam.toView(t.layer.frame)
        guard r.width > 0, r.height > 0 else {
            dropAt = nil
            clearContextDropRing()
            return []
        }
        var d: (tileID: CGWindowID, enteredAt: Double, stillAt: CGPoint, stillSince: Double)
        let enteredNewTile = dropAt?.tileID != t.id
        if var cur = dropAt, cur.tileID == t.id {
            if hypot(p.x - cur.stillAt.x, p.y - cur.stillAt.y) >= 16 {
                cur.stillAt = p
                cur.stillSince = now
            }
            d = cur
        } else {
            d = (tileID: t.id, enteredAt: now, stillAt: p, stillSince: now)
        }
        dropAt = d
        showContextDropRing(on: t)
        if enteredNewTile {
            let sharedPaused = t.paused == .shared
            if sharedPaused { t.forced = false }
            if Self.shouldPreFocusDragTarget(
                currentFocusID: focus?.id, targetID: t.id, isSharedPaused: sharedPaused),
                let ax = t.ax
            {
                // AX-raise only without activating the browser app so macOS screenshot thumbnail drags never abort.
                focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) }
            }
        }
        let isPrimary =
            fills(t) || page?.id == t.id || t === focus || cam.near(tileView(t)) || (splitPair != nil && inSplit(t))
        let interior = r.width > 48 && r.height > 48 ? r.insetBy(dx: 24, dy: 24) : r
        if interior.contains(p), !shotThumbnailRects.isEmpty {
            shotThumbnailRects = []
        }
        let dist = hypot(p.x - d.stillAt.x, p.y - d.stillAt.y)
        let dragOp = Self.externalDragOperation(mask: s.draggingSourceOperationMask)
        guard
            Self.shouldEnterTileForDrag(
                now: now, enteredAt: d.enteredAt, stillSince: d.stillSince, distanceMoved: dist,
                isPrimaryTile: isPrimary, inInterior: interior.contains(p))
        else { return dragOp }
        dropAt = nil
        clearContextDropRing()
        clearStaleShotGuardOnCanvasClick()
        if t.paused == .shared { t.forced = false }
        log("drop: a drag from another app came onto window \(t.id), going in")
        goIn(t, u: (p.x - r.minX) / r.width, v: (r.maxY - p.y) / r.height, click: false, fly: false)
        if inside === t {
            dropping = true
            // Switch to stage-excluding capture immediately so the macOS drag preview renders live over the browser.
            wideTill = max(wideTill, now + 1.0)
            setWide(t, true, ["drag"], foreign: true)
        }
        return dragOp
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { clearContextDropRing() }
        guard let thumb = s.draggingSource as? CaptureThumbView, let artifact = thumb.artifact else {
            return false
        }
        let p = convert(s.draggingLocation, from: nil)
        guard let target = contextDropTile(at: p) else { return false }
        sendCaptureCardContext(artifact: artifact, to: target)
        return true
    }

    func tile(at viewPoint: CGPoint) -> Tile? {
        let wp = cam.toWorld(viewPoint)
        for t in zOrdered.reversed() where t.layer.opacity > 0 && !t.layer.isHidden && (fan == nil || fanned(t.id)) {
            if t.layer.frame.contains(wp) { return t }
        }
        return nil
    }

    /// p is over the window or its title strip, on your screen.
    func overYours(_ t: Tile, _ p: CGPoint) -> Bool {
        var r = screenRect(t)
        r.origin.y -= CanvasView.header
        r.size.height += CanvasView.header
        return r.contains(p)
    }
    /// Maps `NSEvent.Phase` to `CGEventField.scrollWheelEventScrollPhase` values.
    static func scrollPhaseField(for phase: NSEvent.Phase, first: Bool) -> Int64 {
        if first { return 1 }
        if phase.contains(.began) { return 1 }
        if phase.contains(.changed) { return 2 }
        if phase.contains(.ended) { return 4 }
        if phase.contains(.cancelled) { return 8 }
        if phase.contains(.mayBegin) { return 128 }
        return 0
    }
    /// Maps `NSEvent.Phase` to `CGEventField.scrollWheelEventMomentumPhase` values.
    static func momentumPhaseField(for phase: NSEvent.Phase) -> Int64 {
        if phase.contains(.began) { return 1 }
        if phase.contains(.changed) { return 2 }
        if phase.contains(.ended) || phase.contains(.cancelled) { return 3 }
        return 0
    }
    /// True when a global `.magnify` event received while a browser holds focus should zoom the canvas instead.
    static func shouldInterceptGlobalPinch(
        outOfSight: Bool, onActiveSpace: Bool, appActive: Bool, familyFront: Bool,
        inside: Bool, inFocusMode: Bool, inPageFull: Bool, inSplitFocus: Bool,
        modalOpen: Bool, popoverOrRename: Bool, cursorOverCanvas: Bool, cursorOverAwayTile: Bool
    ) -> Bool {
        !outOfSight && onActiveSpace && !appActive && familyFront
            && !inside && !inFocusMode && !inPageFull && !inSplitFocus
            && !modalOpen && !popoverOrRename && cursorOverCanvas && !cursorOverAwayTile
    }
    /// This scroll goes on in the page under the pointer: a new event, not a copy, which would still name this
    /// app's window as its target. Chrome needs the gesture's first phase; without it the page did not move.
    func pageScroll(_ e: NSEvent, first: Bool) {
        let precise = e.hasPreciseScrollingDeltas
        guard
            let c = CGEvent(
                scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2,
                wheel1: Int32(e.scrollingDeltaY.rounded()),
                wheel2: Int32(e.scrollingDeltaX.rounded()), wheel3: 0)
        else { return }
        c.setIntegerValueField(.eventSourceUserData, value: CanvasView.pageScrollEventTag)
        if precise {
            c.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            let scrollPhase = Self.scrollPhaseField(for: e.phase, first: first)
            if scrollPhase != 0 {
                c.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
            }
            let momentumPhase = Self.momentumPhaseField(for: e.momentumPhase)
            if momentumPhase != 0 {
                c.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
            }
        }
        c.flags = e.cgEvent?.flags ?? []
        c.post(tap: .cghidEventTap)
    }
    override func scrollWheel(with e: NSEvent) {
        if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == CanvasView.pageScrollEventTag { return }
        Tile.noteDirectInput(scroll: true)
        snapFocusReadingRateOnInput()
        clearSwipeFreeze()
        if e.phase == .ended || e.phase == .cancelled {
            held = false
            rawL = nil
        }
        if inside == nil || e.modifierFlags.contains(.command)
            || e.phase == .mayBegin || e.phase == .began
        {
            forwardingPageScroll = false
        }
        guard modal == nil else { return }
        // The coast of an earlier fling must not end a jump's flight; the keys already went to
        // that tile
        if fly != nil, !e.momentumPhase.isEmpty { return }
        // Forward remaining .changed and momentum events locked to Chukki's window after a scroll entered a tile.
        let hasPhases = !e.phase.isEmpty || !e.momentumPhase.isEmpty
        let scrollEnded =
            e.phase == .ended || e.phase == .cancelled || e.momentumPhase == .ended || e.momentumPhase == .cancelled
        if !e.modifierFlags.contains(.command), hasPhases, let t = inside,
            !t.closing, t.paused == nil, window?.isOnActiveSpace != false, NSApp.isActive || familyFront,
            forwardingPageScroll || !canvasScroll
        {
            pageScroll(e, first: e.phase == .began)
            if splitPair != nil, linkedScrollEnabled {
                _ = forwardLinkedScroll(
                    deltaY: e.scrollingDeltaY, from: t, precise: e.hasPreciseScrollingDeltas)
            }
            if scrollEnded { forwardingPageScroll = false }
            return
        }
        if scrollEnded { forwardingPageScroll = false }
        // A scroll that starts over the window that is still yours (away) or locked is the page's, never a pan: the
        // pointer goes back in and this event goes after it. If it cannot go in now (another app is in
        // front, a bar lies there), the scroll does nothing. A wheel with no phases asks at each notch. A
        // scroll that begins while the view still flies to that window waits for the landing, and its next
        // event goes in.
        if fly != nil, let a = away ?? locked, flightLog?.id == a.id || fills(a), !e.modifierFlags.contains(.command) {
            canvasScroll = false
            scrollWaits = !e.phase.isEmpty
            return
        }
        let starts = e.phase == .began || e.phase == .mayBegin || (scrollWaits && e.phase == .changed)
        let hasDelta = e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0
        let scrollStartsPage = e.phase == .began || hasDelta
        if isTabDrawerOpen, starts || (e.phase.isEmpty && e.momentumPhase.isEmpty) { closeTabDrawer() }
        if let pop = newWindowPopover {
            let p = convert(e.locationInWindow, from: nil)
            if !pop.frame.contains(p), starts || (e.phase.isEmpty && e.momentumPhase.isEmpty) {
                closeNewWindowPopover(animated: true)
            }
            return
        }
        scrollWaits = false
        let isExplicitScroll = e.phase == .began || (e.phase.isEmpty && e.momentumPhase.isEmpty)
        let scrollPoint = isExplicitScroll ? liveCursorLocation() : nil
        let clearOfThumb =
            scrollPoint.map { sp in
                !shotThumbnailRects.contains(where: { $0.insetBy(dx: -8, dy: -8).contains(sp) })
            } ?? true
        if isExplicitScroll, clearOfThumb {
            clearStaleShotGuardOnCanvasClick()
        }
        if !e.modifierFlags.contains(.command), starts || (e.phase.isEmpty && e.momentumPhase.isEmpty) {
            func forwardOrWait(_ entered: Bool, target: Tile, linkSplit: Bool) {
                if entered {
                    forwardingPageScroll = !e.phase.isEmpty
                    pageScroll(e, first: true)
                    if linkSplit, linkedScrollEnabled {
                        _ = forwardLinkedScroll(
                            deltaY: e.scrollingDeltaY, from: target, precise: e.hasPreciseScrollingDeltas)
                    }
                } else {
                    scrollWaits = !e.phase.isEmpty
                }
            }
            func waitIfPendingStart() -> Bool {
                guard scrollStartsPage else {
                    if e.phase == .mayBegin || e.phase == .changed { scrollWaits = true }
                    return true
                }
                return false
            }
            let canReenterOnScroll: (CGPoint) -> Bool = { p in
                let scrollNow = CACurrentMediaTime()
                let inGrace = Self.isInForeignOverlayGrace(
                    at: p, now: scrollNow, lastHitAt: self.foreignOverlayHitAt,
                    lastHitPoint: self.foreignOverlayHitPoint)
                let canvasNum = self.window?.windowNumber ?? 0
                let needsLiveCheck =
                    inGrace || (self.foreignOverlayHitAt > 0 && scrollNow - self.foreignOverlayHitAt < 2.0)
                    || abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY)
                let liveTop: Int
                if needsLiveCheck, canvasNum > 0 {
                    let nsPt = NSPoint(x: p.x, y: mainTop() - p.y)
                    liveTop = NSWindow.windowNumber(at: nsPt, belowWindowWithWindowNumber: 0)
                    self.topWindowCache = (
                        number: liveTop, point: CGPoint(x: nsPt.x, y: nsPt.y), at: scrollNow
                    )
                    if liveTop > 0 && liveTop != canvasNum {
                        self.noteForeignOverlayHit(at: p, now: scrollNow)
                    }
                } else {
                    liveTop = canvasNum
                }
                return !Self.shouldBlockScrollReentryForForeignOverlay(
                    inForeignGrace: inGrace, liveTopWindow: liveTop, canvasWindow: canvasNum)
            }
            if let sp = splitPair, let p = liveCursorLocation() {
                let hoveredHalf = [tiles[sp.left], tiles[sp.right]].compactMap { $0 }.first {
                    !$0.closing && $0.staged && $0.paused == nil && screenRect($0).contains(p)
                }
                if let target = hoveredHalf {
                    canvasScroll = false
                    if waitIfPendingStart() { return }
                    guard canReenterOnScroll(p) else { return }
                    let at = viewPoint(p)
                    if underPointer(at).1 === target {
                        let f = screenRect(target)
                        if away === target {
                            forwardOrWait(
                                backIn(target, p, edge: true, ignoreThumbnail: clearOfThumb),
                                target: target, linkSplit: true)
                        } else if f.width > 0, f.height > 0, window?.isOnActiveSpace != false,
                            NSApp.isActive || familyFront
                        {
                            goIn(
                                target, u: (p.x - f.minX) / f.width, v: (p.y - f.minY) / f.height,
                                click: false, fly: false)
                            forwardOrWait(inside === target, target: target, linkSplit: true)
                        }
                    }
                    return
                }
            }
            if let a = away, tiles[a.id] === a, let p = liveCursorLocation(), overYours(a, p) {
                canvasScroll = false
                // over its title: the window's, so not a pan of the canvas; there is no page under the
                // pointer to scroll
                guard screenRect(a).contains(p) else { return }
                if waitIfPendingStart() { return }
                guard canReenterOnScroll(p) else { return }
                let ok = backIn(a, p, edge: true, ignoreThumbnail: clearOfThumb)
                forwardOrWait(ok, target: a, linkSplit: splitPair != nil)
                if !ok {
                    log("scroll: over window \(a.id), which is still yours, but the pointer cannot go in now: no pan")
                }
                return
            }
            if away == nil, let l = locked, tiles[l.id] === l,
                let p = liveCursorLocation(), screenRect(l).contains(p)
            {
                canvasScroll = false
                if waitIfPendingStart() { return }
                guard canReenterOnScroll(p) else { return }
                let at = viewPoint(p)
                let f = screenRect(l)
                if underPointer(at).1 === l, f.width > 0, f.height > 0, l.staged, l.paused == nil,
                    window?.isOnActiveSpace != false, NSApp.isActive || familyFront
                {
                    goIn(l, u: (p.x - f.minX) / f.width, v: (p.y - f.minY) / f.height, click: false, fly: false)
                    forwardOrWait(inside === l, target: l, linkSplit: false)
                }
                return
            }
        }
        // Focus mode: the canvas stays. Command-scroll and a pinch leave.
        if !e.modifierFlags.contains(.command), locked != nil || splitPair != nil {
            canvasScroll = false
            if e.phase == .ended || e.phase == .cancelled { held = false }
            return
        }
        // Block Command-scroll zoom while PageFull owns the screen so video cannot shrink into the black backdrop.
        if page != nil {
            canvasScroll = false
            return
        }
        let zoomScroll = e.modifierFlags.contains(.command)
        let lockedPart: Lock = zoomScroll ? .zoom : .pan
        if lock.contains(lockedPart) {
            canvasScroll = false
            if starts { lockPull = 0 }
            // Two fingers that only rest (mayBegin) or drift are no try: 24 points, once a gesture. A wheel's notch is
            let d = e.momentumPhase.isEmpty ? hypot(e.scrollingDeltaX, e.scrollingDeltaY) : 0
            let was = lockPull
            lockPull += d
            if e.phase.isEmpty ? d > 0 : was < 24 && lockPull >= 24 { lockedTry(lockedPart) }
            return
        }  // Lock.swift: independent pan and zoom locks
        // Fingers on: a new gesture, a new raw zoom for the rubber band (set before endSplitPair so maxScale holds).
        if starts {
            held = true
            rawL = nil
            canvasScroll = true
            if scrollStartsPage, inside == nil, full == nil, page == nil {
                activateCanvasIfFamilyFront()
            }
        }
        if splitPair != nil {  // Command-scroll leaves a split, from the view it had
            let wasHeld = held
            held = true
            rawL = nil
            canvasScroll = true
            endSplitPair(stay: true)
            if e.phase.isEmpty { held = wasHeld }
        }
        // The rest of a gesture that began in a tile, after the pointer was taken out (a moving thumb, a
        // page's new window, another app, a Space change): not a pan. A mouse wheel has no phase and always
        // pans.
        else if !canvasScroll, !(e.phase.isEmpty && e.momentumPhase.isEmpty) {
            return
        }
        let p = convert(e.locationInWindow, from: nil)
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        steer(e.timestamp) { c in
            if e.modifierFlags.contains(.command) {
                bandZoom(&c, about: p, by: exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.006 : 0.06)))
            } else {
                c.offset.x += e.scrollingDeltaX * k
                c.offset.y -= e.scrollingDeltaY * k
            }
        }
        if e.phase == .ended || e.phase == .cancelled {
            held = false
            if steering == nil { settleBand() }
        }  // else when the steering (or the coast after it) ends: tick
    }
    func handleMagnify(magnification: CGFloat, phase: NSEvent.Phase, timestamp: TimeInterval, at p: CGPoint) {
        Tile.noteDirectInput(scroll: false)
        clearSwipeFreeze()
        if phase == .ended || phase == .cancelled {
            held = false
            rawL = nil
        }
        guard modal == nil else { return }
        if page != nil { return }
        if let pop = newWindowPopover {
            if !pop.frame.contains(p), phase == .began { closeNewWindowPopover(animated: true) }
            return
        }
        if lock.contains(.zoom) {
            if phase == .began { lockPinch = 0 }
            let was = lockPinch
            lockPinch += abs(magnification)
            if was < 0.05, lockPinch >= 0.05 { lockedTry(.zoom) }
            return
        }
        if phase == .began {
            if isTabDrawerOpen { closeTabDrawer() }
            held = true
            rawL = nil
        }
        if magnification != 0, splitPair != nil { endSplitPair(stay: true) }
        if magnification != 0 { steer(timestamp) { bandZoom(&$0, about: p, by: 1 + magnification) } }
        // back from past a limit, or a fast pinch coasts on
        if phase == .ended || phase == .cancelled { pinchEnded(p) }
    }
    override func magnify(with e: NSEvent) {
        let p: CGPoint
        if e.window === window {
            p = convert(e.locationInWindow, from: nil)
        } else {
            let sp = CGPoint(x: NSEvent.mouseLocation.x, y: mainTop() - NSEvent.mouseLocation.y)
            p = viewPoint(sp)
        }
        handleMagnify(magnification: e.magnification, phase: e.phase, timestamp: e.timestamp, at: p)
    }
    override func mouseDown(with e: NSEvent) {
        clearOverviewFocus()
        clearForeignOverlayGrace()
        clearStaleShotGuardOnCanvasClick()
        // a click from the real mouse, not from the test
        if e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) { realClicks += 1 }
        // a press catches a coast where it is. A flight goes on: a click on a window bends it with its
        // speed (glide), a drag takes the view over, a click on the landing window in the last 5% goes in
        // (goIn)
        if fly?.coasting == true { fly = nil }
        wake()
        // a press keeps the screen's clock running for 0.3 s: it runs up from rest now, not in the first
        // frames of the zoom the click starts
        idle = -36
        retryAccess()
        pressMode = .idle
        dragged = false
        downAt = e.locationInWindow
        lastDrag = downAt
        lastPull = downAt
        if let pop = newWindowPopover, !pop.frame.contains(convert(downAt, from: nil)) {
            closeNewWindowPopover(animated: true)
            onBar = true
            dragTile = nil
            return
        }
        pressedRim(convert(downAt, from: nil))  // FocusMode.swift
        onBar =
            onBars(convert(downAt, from: nil))
            // under(): the map's padding too, never the tile under it
            || (underPointer(convert(downAt, from: nil)).0 == .bar && mapPoint(e) == nil)
        if onBar {
            if let pop = tabDrawerPopover, !pop.frame.contains(convert(downAt, from: nil)) {
                closeTabDrawer(animated: true, restoreFocus: false)
            }
            dragTile = nil
            return endRename(commit: true, restoreFocus: false)
            // the toolbar's padding, the toast's text, the coach line: the press is theirs (mouseUp and
            // mouseDragged then do nothing)
        }
        if dismissTabDrawerIfClickOutside(convert(downAt, from: nil)) {
            onBar = true
            dragTile = nil
            return
        }
        if handleZoneMouseDown(at: convert(downAt, from: nil)) {
            onBar = true
            dragTile = nil
            return
        }
        if let w = mapPoint(e) {
            clearPendingZoneSelect()
            onMap = true
            dragTile = nil
            let s = stacked
            if let i = frontmost(w, s.map(\.layer.frame)) {
                jump(to: s[i])
            } else if free(.view) {
                var c = cam
                c.look(at: w, in: bounds.size)
                glide(to: c)
            }  // A flight, not a cut
            return
        }
        endRename(commit: true)  // a click outside the name field takes what you typed
        if let t = opener(at: convert(downAt, from: nil)) {
            clearPendingZoneSelect()
            openerDown = t
            dragTile = nil
            return pressOpener(t, true)
        }  // a stack's handle (Stacks.swift)
        if headerTile(at: convert(downAt, from: nil)) == nil, let c = corner(at: convert(downAt, from: nil)) {
            clearPendingZoneSelect()
            let f = split(of: c.tile) != nil ? block(c.tile) : c.tile.layer.frame
            let w = cam.toWorld(convert(downAt, from: nil))
            resizing = (
                c.tile, c.anchor, c.dx, c.dy, centres(), zooms(),
                CGPoint(x: c.anchor.x + c.dx * f.width - w.x, y: c.anchor.y + c.dy * f.height - w.y)
            )
            dragTile = nil
            if let sp = split(of: c.tile), let lt = tiles[sp.left], let rt = tiles[sp.right] {
                raise(lt)
                raise(rt)
            } else {
                raise(c.tile)
            }
            return
        }  // Sizes.swift: a corner or outer edge scales the tile or split pair
        if fan != nil, nearCard == nil, tile(at: convert(downAt, from: nil)) == nil,
            headerTile(at: convert(downAt, from: nil)) == nil
        {  // outside the open stack: it closes, and the press is spent on that, as a click beside a menu
            hold = holdStep(hold, .clickOutside)
            gather()
            onBar = true
            dragTile = nil
            return
        }
        if let t = underPointer(convert(downAt, from: nil)).1 {
            pressMode = .tile(t, header: false)
        } else if let t = headerTile(at: convert(downAt, from: nil)) {
            pressMode = .tile(t, header: true)
        } else {
            pressMode = .idle
        }  // the name strip: drag it to move the tile, click it to go there, click its mark to close
        if let t = dragTile, isHiddenCard(t) { dragTile = pile(t)?.first }  // the edge of a hidden card means its pile
        if let t = dragTile, onHeader, t.closer.opacity == 1, onCloseMark(t, convert(downAt, from: nil)) {
            setCloserOpacity(t.closer, 0.5, immediate: true)
        }  // The close mark answers the press immediately, without the 250 ms implicit opacity fade.
        if let t = dragTile, onHeader {
            let pl = Chrome.plate(for: self)
            if pl.superlayer === t.strip, pl.opacity > 0 { pressPlate(true) }
        }  // the action under the pointer (TileChrome.swift)
        if let t = dragTile, onHeader, headerPart(t, convert(downAt, from: nil)) == "recBadge" {
            recBadgePressedTile = t
            pressRecBadge(t, true)
        }
        if dragTile == nil, let ph = outMark(at: convert(downAt, from: nil)) {
            clearPendingZoneSelect()
            markDown = ph
            pressMark(ph, true)
        }
    }
    /// Sets close-button opacity instantly on press-down or with a crisp `hoverOut` fade on release/cancel.
    private func setCloserOpacity(_ layer: CALayer, _ value: Float, immediate: Bool) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = value
        if !immediate, !calm, abs(from - value) > 0.01 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = value
            fade.duration = Tokens.hoverOut
            fade.timingFunction = easeOut
            layer.add(fade, forKey: "closerPress")
        } else {
            layer.removeAnimation(forKey: "closerPress")
        }
        CATransaction.commit()
    }

    /// Keeps scrolling anchored to `t` when clicking a non-defocusing header utility action on the focused tile.
    func keepTileAnchored(_ t: Tile) {
        if hold == .free, tiles[t.id] === t, t.staged, t.paused == nil, focus === t,
            fills(t) || centred === t || cam.near(tileView(t))
        {
            hold = .away(t, nil)
        }
    }

    /// The close mark hit area matches `headerPart(_:_:)` and `showPlate` so hover plate, press dim,
    /// tooltip, and click share one exact hitbox.
    func onCloseMark(_ t: Tile, _ p: CGPoint) -> Bool {
        headerPart(t, p) == "close"
    }
    /// Which part of t's strip is at view point p: right actions (`close`, `more`, `focus`, `conceal`,
    /// `recBadge`, `rec`, `shot`), then left slots (`key`, `state`, `icon`, `mono`), or `title`.
    func headerPart(_ t: Tile, _ p: CGPoint) -> String {
        let x = (cam.toWorld(p).x - t.layer.frame.minX) * cam.scale
        let leftUsed = t.label.position.x
        if !t.recBadge.isHidden, t.recBadge.opacity > 0.05,
            t.recBadge.frame.minX >= leftUsed,
            x >= t.recBadge.frame.minX - 2 && x <= t.recBadge.frame.maxX + 2
        {
            return "recBadge"
        }
        for (part, l) in [
            ("close", t.closer), ("more", t.moreMark), ("focus", t.focusMark), ("conceal", t.hideMark),
            ("back", t.backMark), ("rec", t.recMark), ("shot", t.shotMark),
            ("key", t.keyCap), ("state", t.stateMark), ("icon", t.browserMark), ("mono", t.mono),
        ] where !l.isHidden && l.opacity > 0.05 && x >= l.frame.minX - 2 && x <= l.frame.maxX + 2 {
            return part
        }
        return "title"
    }
    /// Tile overflow menu (`⋯`), anchored under its mark.
    func popTileMoreMenu(_ t: Tile) {
        log("menu: window \(t.id), header more")
        let v = cam.toView(t.layer.frame)
        tileMenu(t).withIcons.popUp(
            positioning: nil, at: CGPoint(x: v.minX + t.moreMark.frame.minX, y: v.maxY + 2), in: self)
    }
    /// Window Size's menu, anchored near `moreMark`.
    func popSizeMenu(_ t: Tile) {
        log("size: menu of window \(t.id)")
        let v = cam.toView(t.layer.frame)
        sizeMenu(t).withIcons.popUp(
            positioning: nil, at: CGPoint(x: v.minX + max(t.moreMark.frame.minX, 8), y: v.maxY + 2), in: self)
    }
    override func mouseDragged(with e: NSEvent) {
        if handleZoneMouseDragged(at: convert(e.locationInWindow, from: nil)) { return }
        if pressOver || openerDown != nil { return }
        if splitPair != nil || full != nil || page != nil { return }
        let p = e.locationInWindow
        // Filter tiny click tremor while starting drags immediately.
        if !dragged, hypot(p.x - downAt.x, p.y - downAt.y) < 2.5 { return }
        if let t = dragTile, t.id == 0 { return }
        let wasDragged = dragged
        if !dragged {
            fly = nil
            hover(nil)
            showPlate(nil, nil)
        }  // a drag takes the view over, and no window is pointed at
        // a drag over empty canvas selects (Picks.swift); with Option it moves the view, and with the view
        // locked it says so (lockedDrag)
        let adds = !e.modifierFlags.isDisjoint(with: [.shift, .command])
        if !dragged, dragTile == nil, !onMap, resizing == nil,
            adds || !e.modifierFlags.contains(.option)
        {
            dragged = true
            boxBegin(convert(downAt, from: nil), adds: adds, flips: e.modifierFlags.contains(.command))
        }
        if box != nil {
            if window == nil {
                boxTo(convert(p, from: nil))
            } else {
                if !wasDragged { pull(to: p) }
                wake()
            }
            return
        }
        // a drag of the strip is no close
        if let t = dragTile, onHeader, t.closer.opacity == 0.5 { setCloserOpacity(t.closer, 1, immediate: false) }
        pressPlate(false)
        if let bt = recBadgePressedTile {
            pressRecBadge(bt, false)
            recBadgePressedTile = nil
        }
        if isContextDragging {
            dragged = true
            updateContextDrag(at: convert(p, from: nil))
            return
        }
        // Option-dragging a standalone tile strip sends its link/context without moving windows on the canvas.
        // Pile strips keep their existing Option-drag tear-off gesture.
        if !dragged, !onMap, let t = dragTile, onHeader, e.modifierFlags.contains(.option), pile(t) == nil {
            dragged = true
            beginContextDrag(from: t, at: convert(p, from: nil))
            return
        }
        if !onMap, lockedDrag(p) { return }  // Lock.swift: a locked part keeps the press
        if resizing != nil {
            dragged = true
            if !wasDragged { pull(to: p) }
            return wake()
        }  // pull
        if onMap {
            dragged = true
            if !onBar, let w = mapPoint(e), free(.view) { steer(e.timestamp) { $0.look(at: w, in: bounds.size) } }
            return
        }  // drag on the map: the view follows your hand, resampled per frame
        if !dragged, let t = dragTile {
            dragBegin(t, tear: fanned(t.id) || (onHeader && e.modifierFlags.contains(.option) && pile(t) != nil))
        }  // Guides.swift: lift, and above the others. A fan card or an Option-drag of a pile's strip can tear off
        dragged = true
        // drag a tile: anywhere on the canvas, guides snap it; Command held: no snapping (pull)
        if dragTile != nil {
            if !wasDragged { pull(to: p) }
            return wake()
        }
        let d = CGPoint(x: p.x - lastDrag.x, y: p.y - lastDrag.y)
        lastDrag = p
        steer(e.timestamp) {
            $0.offset.x += d.x
            $0.offset.y += d.y
        }  // an Option-drag of empty space: move the view
    }
    /// The tile or the corner goes to where your hand is now: once a frame (tick), and at the place where you
    /// let go. Once per mouse event it moved between frames, and with one move each only 67 of 96 frames moved
    /// it.
    func pull(to at: CGPoint? = nil) {
        guard resizing != nil || drag != nil || box != nil, let p = at ?? window?.mouseLocationOutsideOfEventStream,
            at != nil || p != lastPull
        else { return }
        lastPull = p
        #if HOOKS
            defer { if at == nil { steps.add(p) } }
        #endif
        if box != nil { return boxTo(convert(p, from: nil)) }
        if resizing != nil { return resizeBy(convert(p, from: nil)) }
        let d = CGPoint(x: p.x - lastDrag.x, y: p.y - lastDrag.y)
        lastDrag = p
        dragBy(d, free: NSEvent.modifierFlags.contains(.command), hand: convert(p, from: nil))
    }
    /// A drag of a tile, a corner or the map whose mouse-up never came (the app or the Space changed mid-drag)
    /// ends as the up would end it. Without this, every hot key was refused until the next press, no full
    /// level-of-detail pass ran and a strip's note retried every 50 ms. Asked at each hot key and once a
    /// second.
    /// Single cleanup path for any active pointer press (drag, resize, selection box, map, opener, or locked hold).
    func clearActivePress() {
        clearPendingZoneSelect()
        cancelZoneDrag()
        cancelSplitSeamDrag()
        cancelPageCutoutDrags()
        cancelWipeCompareDrag()
        playBar?.cancelDrag()
        cancelContextDrag()
        _ = lockedUp()
        if let ph = markDown {
            markDown = nil
            pressMark(ph, false)
        }
        if let t = openerDown {
            openerDown = nil
            pressOpener(t, false)
        }
        if let t = dragTile, onHeader, t.closer.opacity == 0.5 { setCloserOpacity(t.closer, 1, immediate: false) }
        pressPlate(false)
        if let bt = recBadgePressedTile {
            pressRecBadge(bt, false)
            recBadgePressedTile = nil
        }
        if box != nil {
            boxEnd()
        } else if onMap {
            onMap = false
            overMap(nil)
        } else if resizing != nil {
            resizeEnd()
        } else if drag != nil {
            dragEnd(free: NSEvent.modifierFlags.contains(.command))
            if !canvasZones.isEmpty { layoutZones() }
            savePlaces()
        }
        // Drags still in the queue do not count either: the first one moved the view by the whole way since
        // the press, and it coasted on.
        pressOver = true
        dragged = true
        dragTile = nil
        settled = false
    }

    func endLostPress() {
        let buttonsUp = NSEvent.pressedMouseButtons & 1 == 0
        if buttonsUp, lockedUp() {
            pressOver = true
            return
        }  // Lock.swift: the window a locked drag held goes back
        if buttonsUp {
            if let t = openerDown {
                openerDown = nil
                pressOpener(t, false)
            }
            if let m = mini, m.held { m.cancelDrag() }
            playBar?.cancelDrag()
            cancelPageCutoutDrags()
            cancelWipeCompareDrag()
            if splitState.draggingSeam { cancelSplitSeamDrag() }
            if isDraggingZone { cancelZoneDrag() }
            if isContextDragging { cancelContextDrag() }
        }
        guard drag != nil || resizing != nil || onMap || box != nil, !dragHeld else { return }
        log(
            "press: no button is down and no mouse-up came: the \(resizing != nil ? "corner drag" : drag != nil ? "tile drag" : "map drag") ends here"
        )
        clearActivePress()
        updateLOD()  // a mouse-up still in the queue ends nothing more: not a click on the tile, nor on its close mark
    }
    override func mouseUp(with e: NSEvent) {
        if markDown != nil || openerDown != nil || onMap || resizing != nil {
            clearPendingZoneSelect()
        }
        if handleZoneMouseUp(at: convert(e.locationInWindow, from: nil)) { return }
        if let ph = markDown {
            markDown = nil
            pressMark(ph, false)
        }
        if let t = openerDown {
            openerDown = nil
            pressOpener(t, false)
            if opener(at: convert(e.locationInWindow, from: nil)) === t { fanOut(t) }
            return
        }
        // a full pass when the view rests, not now: a drag of empty space ends while the view still
        // steers its last steps.
        if onMap {
            onMap = false
            overMap(convert(e.locationInWindow, from: nil))
            settled = false
            return updateLOD()
        }
        if lockedUp() { return }
        if dragged, resizing != nil || drag != nil { pull(to: e.locationInWindow) }
        if let r = resizing {  // a click on a window's edge, with no drag, is a click on the window
            if dragged { return resizeEnd() }
            resizing = nil
            dragTile = r.tile
            onHeader = false
        }
        if box != nil {
            boxTo(convert(e.locationInWindow, from: nil))
            boxEnd()
            settled = false
            return updateLOD()
        }
        if let t = dragTile, onHeader, t.closer.opacity == 0.5 { setCloserOpacity(t.closer, 1, immediate: false) }
        pressPlate(false)
        if let bt = recBadgePressedTile {
            pressRecBadge(bt, false)
            recBadgePressedTile = nil
        }
        if isContextDragging {
            endContextDrag(at: convert(e.locationInWindow, from: nil))
            settled = false
            updateLOD()
            return
        }
        guard !dragged else {
            // the grid catches it if no guide did; it rests on whole points
            if dragTile != nil {
                dragEnd(free: e.modifierFlags.contains(.command))
                if !canvasZones.isEmpty { layoutZones() }
            } else {
                panEnded()
            }
            settled = false
            updateLOD()
            savePlaces()
            return
        }
        let p = convert(e.locationInWindow, from: nil)
        if let t = dragTile, t.id == 0 {
            if isWaking(t), t.expect != 0 { prioritizeWakingTile(t, at: p) }
            return
        }
        log("canvas: click \(e.clickCount) on \(dragTile.map { "tile \($0.id)" } ?? "empty canvas")")
        if dragTile == nil { clearLaunchClickTarget() }
        if !e.modifierFlags.isDisjoint(with: [.command, .shift]) {
            if let t = dragTile { togglePick(t) }
            return
        }  // Command-click or Shift-click selects; beside a tile it keeps what is selected
        choose([])
        // MoveOut.swift; a second click, while it comes, is not a new window
        if dragTile == nil, let ph = outMark(at: p) {
            let (from, to) = (onCross(ph, convert(downAt, from: nil)), onCross(ph, p))
            if from || to { return from && to ? leaveOut(ph) : () }
            return movedOut[ph.expect] != nil ? bringBack([ph.expect]) : ()
        }
        // one motion at a spot: Halftone's light and the ripple; the second click of a double-click lets it
        // run (the mesh moves, no shape is added)
        if dragTile == nil, e.clickCount != 2 { clickBackground(at: p) }
        // The second click of a double-click on a name strip: the first one started a flight, so this click
        // is not on the strip any more. It still means that tile.
        if e.clickCount == 2, let t = headerClicked, tiles[t.id] === t {
            headerClicked = nil
            return rename(t)
        }
        headerClicked = nil
        if let t = dragTile, onHeader {
            switch headerPart(t, p) {
            case "close": requestClose(t)
            case "more":
                keepTileAnchored(t)
                popTileMoreMenu(t)
            case "focus": focusWindow(t)
            case "conceal": toggleConcealed([t], at: p)
            case "back": overview()
            case "shot":
                keepTileAnchored(t)
                captureWindowScreenshot(for: t)
            case "rec", "recBadge":
                keepTileAnchored(t)
                toggleWindowRecording(for: t)
            case "state":
                if isPinnedLive(t) {
                    keepTileAnchored(t)
                    togglePinLive(t)
                } else {
                    if handleDimmedTileClick(t) { return }
                    headerClicked = t
                    let alreadyHere = (fly?.to ?? cam).near(tileView(t))
                    if alreadyHere || e.clickCount != 1 || !clickFocus(t) { jump(to: t) }
                }
            default:
                if onBadge(t, p) {
                    fanOut(t)
                } else {
                    if handleDimmedTileClick(t) { return }
                    headerClicked = t
                    let alreadyHere = (fly?.to ?? cam).near(tileView(t))
                    if alreadyHere || e.clickCount != 1 || !clickFocus(t) { jump(to: t) }
                }  // the pile's badge; else the name: go there (a second click renames)
            }
        } else if let t = dragTile {
            if handleDimmedTileClick(t) { return }
            let r = cam.toView(t.layer.frame)
            if t.paused != nil {
                if t.paused == .shared, r.contains(p), t.staged, place(t) != nil, t.ax != nil, t.app != nil,
                    !shotCornerActive, CACurrentMediaTime() >= shotGuardUntil, !shotKeysDown()
                {
                    t.forced = false
                    goIn(t, u: (p.x - r.minX) / r.width, v: (r.maxY - p.y) / r.height, click: false, fly: false)
                    if inside !== t, t.paused == nil { _ = clickFocus(t) }
                    return
                }
                wakeUp(t)
                clickFocus(t)
                return
            }  // Loader.swift: a paused tile's click does what its strip says, no click goes into the page
            if !r.contains(p) {
                if !clickFocus(t) { focusOn(t) }
                return
                // the edge you drag, just outside the window, or the edge of a hidden card (its
                // pile's top card): the window, no click in its page
            }
            goIn(t, u: (p.x - r.minX) / r.width, v: (r.maxY - p.y) / r.height)
        } else if e.clickCount == 2 {
            askNewWindow(at: p)
        }
    }
    /// Smart zoom (a two-finger double-tap, the Mac's own "zoom to this"): on a window or its name strip, the
    /// view fits it and it gets the keyboard; on empty canvas, it fits all windows, and again back, as
    /// Option-Tab. In a tile the tap is Chrome's: the pointer is on the stage.
    override func smartMagnify(with e: NSEvent) {
        guard modal == nil else { return }
        if page != nil { return }
        let p = convert(e.locationInWindow, from: nil)
        hover(at: p)
        goPointed()
    }
    /// Pure non-interference gate for plain Overview keyboard navigation (`Arrow`, `Tab`/`Shift-Tab`, `Return`,
    /// `Space`, `Escape`). Returns false whenever Chukki is not active, pointer is inside a browser/PiP, a modal,
    /// popover, rename, fan, or split is active, or a text field editor owns focus.
    static func canHandleCanvasKey(
        inside: Bool, pipInside: Bool, modalOpen: Bool, popoverOpen: Bool,
        renaming: Bool, fanOpen: Bool, splitOpen: Bool,
        cutoutCrop: Bool = false, wipeActive: Bool = false,
        tabDrawerOpen: Bool = false, filterLensOpen: Bool = false,
        firstResponderIsText: Bool, appActive: Bool, hasShortcutMods: Bool
    ) -> Bool {
        appActive && !inside && !pipInside && !modalOpen && !popoverOpen
            && !renaming && !fanOpen && !splitOpen && !cutoutCrop && !wipeActive
            && !tabDrawerOpen && !filterLensOpen
            && !firstResponderIsText && !hasShortcutMods
    }

    func canPasteLinksNow() -> Bool {
        Self.canHandleCanvasKey(
            inside: inside != nil, pipInside: pipInside, modalOpen: modal != nil,
            popoverOpen: newWindowPopover != nil, renaming: renaming != nil,
            fanOpen: fan != nil, splitOpen: splitPair != nil,
            cutoutCrop: isCutoutCropActive, wipeActive: wipeCompareOverlay != nil,
            tabDrawerOpen: isTabDrawerOpen, filterLensOpen: filterLensBar != nil,
            firstResponderIsText: window?.firstResponder is NSText,
            appActive: NSApp.isActive, hasShortcutMods: false)
    }

    @objc func paste(_ sender: Any?) {
        guard canPasteLinksNow() else { return }
        _ = pasteLinksFromClipboard()
    }

    func clearOverviewFocus() {
        guard overviewFocusID != nil else { return }
        overviewFocusID = nil
        layoutOverviewRing()
    }

    /// Handles plain Overview keyboard navigation under `canHandleCanvasKey`. Returns true if consumed.
    func handleOverviewKey(code: Int, mods: NSEvent.ModifierFlags, appActive: Bool = NSApp.isActive) -> Bool {
        let nonShift = mods.intersection([.command, .option, .control])
        let allowed = Self.canHandleCanvasKey(
            inside: inside != nil, pipInside: pipInside, modalOpen: modal != nil,
            popoverOpen: newWindowPopover != nil, renaming: renaming != nil,
            fanOpen: fan != nil, splitOpen: splitPair != nil,
            cutoutCrop: isCutoutCropActive, wipeActive: wipeCompareOverlay != nil,
            tabDrawerOpen: isTabDrawerOpen, filterLensOpen: filterLensBar != nil,
            firstResponderIsText: window?.firstResponder is NSText,
            appActive: appActive, hasShortcutMods: !nonShift.isEmpty)
        guard allowed else { return false }
        let visible = ordered.filter { !isHiddenCard($0) }
        guard !visible.isEmpty else { return false }
        switch code {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            let dir: (CGFloat, CGFloat) =
                switch code {
                case kVK_LeftArrow: (-1, 0)
                case kVK_RightArrow: (1, 0)
                case kVK_UpArrow: (0, 1)
                default: (0, -1)
                }
            let current = overviewFocusID.flatMap { tiles[$0] } ?? focus ?? visible[0]
            let fromPt = CGPoint(x: current.layer.frame.midX, y: current.layer.frame.midY)
            let next =
                neighbour(of: fromPt, CGPoint(x: dir.0, y: dir.1), visible.filter { $0 !== current }) ?? current
            overviewFocusID = next.id
            layoutOverviewRing()
            NSAccessibility.post(
                element: self, notification: .announcementRequested,
                userInfo: [
                    .announcement: next.label.string as? String ?? "Window",
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
            return true
        case kVK_Tab:
            let step = mods.contains(.shift) ? -1 : 1
            if let id = overviewFocusID, let idx = visible.firstIndex(where: { $0.id == id }) {
                let nextIdx = idx + step
                if !visible.indices.contains(nextIdx) {
                    clearOverviewFocus()
                    return false  // hand off cleanly to toolbar / mapFit / playBar / hint pill
                }
                overviewFocusID = visible[nextIdx].id
            } else {
                overviewFocusID = (step > 0 ? visible.first : visible.last)?.id
            }
            layoutOverviewRing()
            if let id = overviewFocusID, let t = tiles[id] {
                NSAccessibility.post(
                    element: self, notification: .announcementRequested,
                    userInfo: [
                        .announcement: t.label.string as? String ?? "Window",
                        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                    ])
            }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space:
            guard let id = overviewFocusID, let t = tiles[id] else { return false }
            clearOverviewFocus()
            if mods.contains(.shift), code != kVK_Space {
                focusWindow(t)
            } else {
                jump(to: t)
            }
            return true
        case kVK_Escape:
            if overviewFocusID != nil {
                clearOverviewFocus()
                NSAccessibility.post(
                    element: self, notification: .announcementRequested,
                    userInfo: [
                        .announcement: "Selection cleared",
                        .priority: NSAccessibilityPriorityLevel.low.rawValue,
                    ])
                return true
            }
            if inside == nil, let t = focus, (fly?.to ?? cam).near(tileView(t)) {
                overview()
                return true
            }
            return false
        default:
            return false
        }
    }

    override func keyDown(with e: NSEvent) {
        Tile.noteDirectInput(scroll: false)
        snapFocusReadingRateOnInput()
        clearSwipeFreeze()
        if !shotKeysDown() { clearStaleShotGuardOnCanvasClick() }
        if inside == nil, Int(e.keyCode) == kVK_Escape, clearShotGuardOnEscape() {
            return
        }
        if Int(e.keyCode) == kVK_Escape,
            isContextDragging || isDraggingZone || drag != nil || resizing != nil || box != nil
                || splitState.draggingSeam
        {
            if isContextDragging { cancelContextDrag() }
            if isDraggingZone { cancelZoneDrag(restore: true) }
            if splitState.draggingSeam { cancelSplitSeamDrag() }
            // clearActivePress ends a marquee too, and aborts the press: boxEnd alone left `dragged` set, so the next
            // mouseDragged panned the canvas by the whole marquee distance.
            let held = box != nil || resizing != nil || drag != nil
            dragCancel()  // first: clearActivePress drops what you carry
            if held { clearActivePress() }
            return
        }
        let hadQuickPeek = quickPeekOverlay != nil
        let suppressOnEsc = Int(e.keyCode) == kVK_Escape && (hadQuickPeek || e.modifierFlags.contains(.option))
        dismissQuickPeek(animated: false, suppressUntilOptionUp: suppressOnEsc)
        if hadQuickPeek, Int(e.keyCode) == kVK_Escape { return }
        if newWindowPopover != nil {
            if Int(e.keyCode) == kVK_Escape { closeNewWindowPopover(animated: true) }
            return
        }
        if isTabDrawerOpen, Int(e.keyCode) == kVK_Escape {
            closeTabDrawer(animated: true)
            return
        }
        if let m = modal {
            if m.kind == .closeConfirm, closeConfirm?.handleKeyDown(e) == true { return }
            if m.kind == .sheet, scrollShortcutSheet(keyCode: Int(e.keyCode)) { return }
            if Int(e.keyCode) == kVK_Escape {
                closeModal()
                log("modal: closed with Escape")
            }
            return
        }  // the shortcut sheet or the first-run card has the keyboard
        if isCutoutCropActive, Int(e.keyCode) == kVK_Escape {
            cancelCutoutCrop()
            return
        }
        if handleWipeCompareKey(e) { return }
        if handleFilterLensKey(e) { return }
        if Int(e.keyCode) == kVK_ANSI_K,
            e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        {
            return openSwitcher()
        }  // the usual search key. In a page it is the page's own (Slack, Notion): there Control-Option-K
        if Int(e.keyCode) == kVK_ANSI_V,
            e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
            canPasteLinksNow(),
            pasteLinksFromClipboard()
        {
            return
        }
        // the selection (Picks.swift): Escape ends it, Command-Delete closes it, as Finder's keys
        if !chosen.isEmpty, fan == nil {
            if Int(e.keyCode) == kVK_Escape { return choose([]) }
            if Int(e.keyCode) == kVK_Delete, e.modifierFlags.contains(.command) { return requestClose(picks) }
        }
        if selectedZoneID != nil, fan == nil, Int(e.keyCode) == kVK_Escape {
            selectedZoneID = nil
            return
        }
        if fanKey(Int(e.keyCode)) { return }  // Stacks.swift: arrows, Return and Escape while a fan is open, only
        if splitPair != nil, Int(e.keyCode) == kVK_Escape {
            endSplitPair()
            return
        }
        if launchClickTarget != nil, Int(e.keyCode) == kVK_Escape {
            clearLaunchClickTarget()
            return
        }
        if handleOverviewKey(code: Int(e.keyCode), mods: e.modifierFlags) { return }
        // After the keyboard ring and the step from a centred tile back to the Working View: Escape leaves it last.
        if activeWorkingScope != nil, fan == nil, splitPair == nil, full == nil, Int(e.keyCode) == kVK_Escape {
            exitWorkingScopeToAllWindows()
            return
        }
        // no plain letters as commands: a dictation tool types into the front app (the menus carry the
        // keys)
        if holdKey(e) { return }
        super.keyDown(with: e)
    }
    /// The keyboard is on its way to a window (the view flies there, or its app comes to the front), and this app still
    /// has it: what you type meanwhile waits and goes to that window. It was lost before.
    func holdKey(_ e: NSEvent) -> Bool {
        guard let t = focus, t.paused != .concealed, afterFlight != nil || afterFlightPending || raising > 0,
            heldKeys.count < 64,
            Int(e.keyCode) != kVK_Escape,
            e.modifierFlags.intersection([.command, .control]).isEmpty,
            !e.isARepeat || !heldKeys.isEmpty,  // a Return you still hold from the switcher is not typed
            let key = e.cgEvent?.copy()
        else { return false }
        if heldFor !== t {  // you went on to another window: only what you type for that one
            heldKeys = []
            heldFor = t
        }
        heldKeys.append(key)
        guard heldKeys.count == 1 else { return true }
        whenFocused(t, keys: true) { [weak self] ready in
            guard let self, self.heldFor === t else { return }
            self.heldFor = nil
            let keys = self.heldKeys
            self.heldKeys = []
            guard ready, self.focus === t, let pid = t.pid else {
                return log(
                    "keys: \(keys.count) typed on the way to window \(t.id) dropped, it did not get the keyboard")
            }
            for down in keys {
                down.postToPid(pid)
                let up = down.copy()
                up?.type = .keyUp
                up?.postToPid(pid)
            }
            log("keys: \(keys.count) typed on the way went to window \(t.id)")
        }
        return true
    }

    // Double-click empty canvas: choose whose window opens there. It is a normal Chrome window, so tabs,
    // extensions and logins are Chrome's own. No ring at the spot: The placeholder and the flight to it show
    // where it opens.
    func askNewWindow(at p: CGPoint, fromBar: Bool = false) {
        if newWindowPopover != nil {
            closeNewWindowPopover(animated: true)
            if fromBar { return }
        }
        leaveTile()
        menuSpot = cam.toWorld(p)
        // Settings > Windows: one profile for every new window, so no menu
        let fixed = Settings.shared.string(.newWindowProfile)
        if !fixed.isEmpty, BrowserRegistry.shared.isBrowserEnabled(chromeID) {  // it is a profile of Chrome
            log("menu: none, new windows open with the profile from Settings")
            return openWindow(browserID: chromeID, profile: fixed, incognito: false, at: menuSpot)
        }
        let browsers = BrowserRegistry.shared.installedBrowsers()
        guard !browsers.isEmpty else {
            return showToast(Copy.Toast.chromeDidntStart)
        }
        askAllBrowserProfiles()
        let resolved = NewWindowPopoverView.resolveNewWindowTarget(
            browsers: browsers,
            savedBrowserID: NewWindowPopoverView.lastBrowserBundleID,
            savedProfile: NewWindowPopoverView.lastBrowserProfile,
            focusBrowserID: focus?.app?.bundleIdentifier,
            focusProfile: focus?.profile,
            fixedProfile: fixed)
        let initialBrowser = resolved?.bundleID ?? browsers[0].bundleID
        let openWebApps = Set(
            tiles.values.compactMap { $0.app?.bundleIdentifier }.filter {
                BrowserRegistry.shared.isWebApp(bundleID: $0, executable: nil)
            })
        let model = NewWindowLauncherModel(
            browsers: browsers,
            profiles: browserProfiles,
            webApps: BrowserRegistry.shared.webAppURLs(),
            openWebAppBundleIDs: openWebApps,
            selectedBrowserID: initialBrowser,
            query: "")
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        let opensDown: Bool
        let anchor: CGPoint
        if fromBar, let bar = toolbar {
            opensDown = isTop
            let x = bar.frame.minX
            let y = isTop ? bar.frame.minY - 8 : bar.frame.maxY + 8
            anchor = CGPoint(x: x, y: y)
        } else {
            opensDown = p.y > bounds.midY
            anchor = CGPoint(x: p.x - NewWindowPopoverView.popoverWidth / 2, y: opensDown ? p.y - 6 : p.y + 6)
        }
        let pop = NewWindowPopoverView(
            model: model, ink: ink, light: Settings.shared.theme.light,
            anchor: anchor, opensDown: opensDown)
        pop.position(in: bounds)
        pop.onPick = { [weak self] target in
            guard let self else { return }
            let spot = self.menuSpot
            self.closeNewWindowPopover(animated: true, restoreFocus: false)
            switch target {
            case .browser(let bid, let prof, let incog):
                self.openWindow(browserID: bid, profile: prof, incognito: incog, at: spot)
            case .webApp(let url, _):
                self.openApp(url, at: spot)
            }
        }
        pop.onDismiss = { [weak self] in self?.closeNewWindowPopover(animated: true) }
        newWindowPreviousResponder = window?.firstResponder
        addSubview(pop)
        newWindowPopover = pop
        pop.focusField()
        NSAccessibility.post(element: self, notification: .layoutChanged, userInfo: nil)
        log("launcher: opened with \(browsers.count) browser(s)")
    }
    func closeNewWindowPopover(animated: Bool = true, restoreFocus: Bool = true) {
        guard let pop = newWindowPopover else { return }
        newWindowPopover = nil
        let prev = newWindowPreviousResponder
        newWindowPreviousResponder = nil
        NSAccessibility.post(element: self, notification: .layoutChanged, userInfo: nil)
        pop.dismiss(animated: animated) { [weak self] in
            guard let self, self.modal == nil, self.newWindowPopover == nil, self.renaming == nil else { return }
            if let prev, (prev as? NSView)?.window === self.window || prev === self {
                self.window?.makeFirstResponder(prev)
            } else {
                self.window?.makeFirstResponder(self)
            }
            if restoreFocus {
                self.restoreFocusAnchorIfNeeded(reactivate: true)
            }
        }
    }
    /// Context-menu version grouped by every installed enabled browser, plus Web Apps. menuSpot must be set.
    func newWindowMenu() -> NSMenu {
        let m = NSMenu()
        askAllBrowserProfiles()
        let browsers = BrowserRegistry.shared.installedBrowsers()
        for b in browsers {
            let sub = NSMenu(title: b.fullName)
            let profs = (browserProfiles[b.bundleID] ?? []).filter { !$0.isEmpty }
            if profs.count > 1 {
                for incognito in [false, true] {
                    for name in profs {
                        let i = sub.addItem(
                            withTitle: incognito ? "\(name) (\(b.privateLabel))" : name,
                            action: #selector(pick(_:)), keyEquivalent: "")
                        i.target = self
                        i.image = Copy.icon(incognito ? "newIncognito" : "profile")
                        i.representedObject = [b.bundleID, name, incognito] as [Any]
                    }
                    if !incognito { sub.addItem(.separator()) }
                }
            } else {
                for incognito in [false, true] {
                    let i = sub.addItem(
                        withTitle: incognito ? "New \(b.privateLabel) Window" : "New Window",
                        action: #selector(pick(_:)), keyEquivalent: "")
                    i.target = self
                    i.image = Copy.icon(incognito ? "newIncognito" : "newWindow")
                    i.representedObject = [b.bundleID, profs.first ?? "", incognito] as [Any]
                }
            }
            let item = m.addItem(withTitle: b.fullName, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: b.url.resolvingSymlinksInPath().path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.submenu = sub
        }
        let apps = BrowserRegistry.shared.webAppURLs()
        if !apps.isEmpty {
            m.addItem(.separator())
            let appSub = NSMenu(title: "Web Apps")
            for u in apps {
                let i = appSub.addItem(
                    withTitle: u.deletingPathExtension().lastPathComponent, action: #selector(pickApp(_:)),
                    keyEquivalent: "")
                i.target = self
                i.representedObject = u
                i.image = NSWorkspace.shared.icon(forFile: u.path)
                i.image?.size = NSSize(width: 16, height: 16)
            }
            let appsItem = m.addItem(withTitle: "Web Apps", action: nil, keyEquivalent: "")
            appsItem.image = NSImage(systemSymbolName: "app.badge", accessibilityDescription: nil)
            appsItem.submenu = appSub
        }
        return m
    }
    /// The profile names of every enabled browser that runs, for the launcher and the menu.
    /// Runs browser discovery and AX profile reads off the main thread so `refresh()` never stalls on LaunchServices.
    func askAllBrowserProfiles() {
        let now = CACurrentMediaTime()
        guard now - browserProfilesAt > 20 else { return }
        browserProfilesAt = now
        mediaQueue.async {
            let running = BrowserRegistry.shared.installedBrowsers().filter { $0.isRunning && $0.pid != nil }
            guard !running.isEmpty else { return }
            var found: [String: [String]] = [:]
            for b in running {
                guard let pid = b.pid else { continue }
                let adapter = BrowserRegistry.shared.anyAdapter(for: b.bundleID) ?? ChromiumAdapter()
                let names = adapter.profiles(pid: pid).map(\.name).filter { !$0.isEmpty }
                if !names.isEmpty { found[b.bundleID] = names }
            }
            guard !found.isEmpty else { return }
            DispatchQueue.main.async {
                self.browserProfiles.merge(found) { _, new in new }
                self.newWindowPopover?.updateProfiles(self.browserProfiles)
            }
        }
    }
    @objc func pick(_ i: NSMenuItem) {
        guard let a = i.representedObject as? [Any], a.count == 3, let bid = a[0] as? String,
            let name = a[1] as? String, let incognito = a[2] as? Bool
        else { return log("menu: an item has no profile to open") }
        log("menu: picked a profile (\(bid))")
        openWindow(browserID: bid, profile: name.isEmpty ? nil : name, incognito: incognito, at: menuSpot)
    }

    @objc func pickApp(_ i: NSMenuItem) {
        log("menu: picked \(i.title)")
        if let u = i.representedObject as? URL { openApp(u, at: menuSpot) }
    }
    /// A web app (X) or another Chromium browser from the new-window menu. If it has a tile already, the view
    /// goes to its newest one. Otherwise Launch Services starts or reopens it (no shell, no child process, as
    /// openChrome in AppStates.swift), and its first new window is the asked tile.
    func openApp(_ url: URL, at spot: CGPoint) {
        guard !places.isEmpty else { return showToast(Copy.Toast.notReady) }
        let id = Bundle(url: url)?.bundleIdentifier
        let name = url.deletingPathExtension().lastPathComponent
        if let t = tiles.values.filter({ $0.window?.owningApplication?.bundleIdentifier == id }).max(by: {
            $0.used < $1.used
        }) {
            log("open: the app has a window here, going there")
            leaveTile()
            return jump(to: t)
        }
        let ph = startLoader(at: spot, profile: name, incognito: false)
        lastAsk = (id ?? chromeID, name, false, spot, url)
        pendingSpot = ph.layer.position
        pendingProfile = nil
        pendingIncognito = false
        pendingProfiles = 0
        pendingPid = 0  // pid: when Launch Services answers
        pendingAfter = lastMaxID
        pendingTaken = nil
        pollFast = CACurrentMediaTime() + 20
        log("open: an app at \(Int(spot.x)),\(Int(spot.y))")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, err in
            DispatchQueue.main.async {
                guard let app else {
                    log("open: the app did not start: \(err?.localizedDescription ?? "?")")
                    return self.failLoader(ph)
                }
                guard self.asking === ph else { return }
                self.pendingPid = app.processIdentifier
                self.watchChrome(app.processIdentifier)  // its window-made notice moves the window to the stage at once
            }
        }
    }

    // Opens a normal or private window in any enabled browser via its Accessibility File/Profiles menus,
    // or cold-starts it via Launch Services with browser-specific arguments.
    func openWindow(browserID: String = chromeID, profile: String?, incognito: Bool, at spot: CGPoint) {
        let t0 = CACurrentMediaTime()
        defer { slow("open window", t0) }
        guard !places.isEmpty else { return showToast(Copy.Toast.notReady) }
        let adapter = BrowserRegistry.shared.anyAdapter(for: browserID) ?? ChromiumAdapter()
        let browserLabel = BrowserRegistry.shared.shortName(browserID)
        NewWindowPopoverView.rememberBrowser(bundleID: browserID, profile: incognito ? nil : profile)
        // Loader.swift: frame 0 is a placeholder at a free spot and the flight to it
        let ph = startLoader(
            at: spot, profile: profile ?? (browserID == chromeID ? nil : browserLabel), incognito: incognito)
        lastAsk = (browserID, profile, incognito, spot, nil)
        pendingSpot = ph.layer.position
        pendingProfile = profile
        pendingIncognito = incognito  // the window lands where its placeholder is
        // window numbers only grow: an older window that shows up again is not the one you asked for
        pendingAfter = lastMaxID
        pendingTaken = nil
        pendingProfiles = 0
        pendingPid = 0  // the profile count comes from Chrome below, before any menu press; the pid with it
        pollFast = CACurrentMediaTime() + 20
        log(
            "open: browser=\(browserID) profile=\(profile ?? "-") incognito=\(incognito) at \(Int(spot.x)),\(Int(spot.y))"
        )
        let targetApp = NSRunningApplication.runningApplications(withBundleIdentifier: browserID).first
        guard let targetApp else {  // Browser is not running: start it
            // As openChrome() does, by Launch Services: a child process of this app would run its
            // camera, microphone and screen checks under this app's grants.
            pendingProfile = nil
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browserID) else {
                log("open: \(browserLabel) is not installed")
                failLoader(ph)
                return showToast(Copy.Toast.notOpened(browserLabel))
            }
            let args = adapter.coldStartArguments(incognito: incognito, bundleID: browserID)
            // Safari, Dia and Arc take no such switch: once started, their menu opens the window. Until it is
            // pressed no window is the asked one (isAskedWindow): the one they open at a start is a normal one, and
            // Dia's title does not tell them apart.
            let byMenu = args.isEmpty && (incognito || profile != nil)
            if byMenu { pendingProfiles = -1 }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.arguments = args
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, err in
                DispatchQueue.main.async {
                    if let app {
                        let pid = app.processIdentifier
                        if self.asking === ph {
                            self.pendingPid = pid
                            self.watchChrome(pid)
                        }
                        if byMenu {
                            func tryMenu(_ n: Int) {
                                guard self.asking === ph, n < 25 else { return }
                                axQueue.asyncAfter(deadline: .now() + 0.25) {
                                    // its own first window comes before the press, or not at all (3 s)
                                    let last = axMap(pid).keys.max()
                                    let count: Int
                                    let ok: Bool
                                    if last != nil || n > 12 {
                                        count = adapter.profiles(pid: pid).count
                                        ok =
                                            profile.map {
                                                adapter.openProfile(
                                                    $0, incognito: incognito, pid: pid, bundleID: browserID)
                                            } == true
                                            || adapter.performFileAction(
                                                incognito ? .newIncognito : .newWindow, pid: pid)
                                    } else {
                                        count = 0
                                        ok = false
                                    }
                                    DispatchQueue.main.async {
                                        guard ok else { return tryMenu(n + 1) }
                                        guard self.asking === ph else { return }
                                        self.pendingAfter = max(self.pendingAfter, last ?? 0)
                                        self.pendingProfiles = max(count, incognito ? 2 : 1)
                                        self.pollFast = max(self.pollFast, CACurrentMediaTime() + 10)
                                        self.refresh()  // the window can be here before this rule
                                    }
                                }
                            }
                            tryMenu(0)
                        }
                    } else {
                        log("open: \(browserLabel) did not start: \(err?.localizedDescription ?? "?")")
                        self.failLoader(ph)
                        self.showToast(Copy.Toast.notOpened(browserLabel))
                    }
                }
            }
            return
        }
        let pid = targetApp.processIdentifier
        let after = pendingAfter
        pendingPid = pid
        // Non-Chrome browsers take a direct semantic File / Profile menu press without disturbing Chrome's
        // workbench profile-switching sequence.
        if browserID != chromeID {
            pendingProfiles = -1
            watchChrome(pid)
            axQueue.async {
                let profiles = adapter.profiles(pid: pid)
                let count = profiles.count
                DispatchQueue.main.async {
                    if self.asking === ph { self.pendingProfiles = max(count, incognito ? 2 : 1) }
                }
                let ok: Bool
                if let name = profile,
                    adapter.openProfile(name, incognito: incognito, pid: pid, bundleID: browserID)
                {
                    ok = true
                } else {
                    if let hit = profiles.first(where: { $0.name == profile }) {
                        AXUIElementPerformAction(hit.item, kAXPressAction as CFString)
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                    ok = chromeFile(pid, incognito ? .newIncognito : .newWindow, bundleID: browserID)
                }
                DispatchQueue.main.async {
                    if !ok {
                        log("open: \(browserLabel) menu press failed")
                        self.failLoader(ph)
                    }
                    self.pollFast = max(self.pollFast, CACurrentMediaTime() + 10)
                    self.refresh()
                }
            }
            return
        }
        let chrome = targetApp
        // on its way (axQueue below, before any press): until it is here no new window is the asked one
        // (isAskedWindow)
        pendingProfiles = -1
        watchChrome(pid)
        // Every question and press to Chrome below runs on axQueue: Chrome answers on its own main thread,
        // and on this app's main thread that cost 5 to 17 ms per window. The steps keep their order; what
        // needs this app's main thread (activate, the focus wait, timers) hops back.
        // axQueue: the profile File > New window will use
        let front = { chromeFocusedElement(pid).flatMap { profileIn(axString($0, kAXTitleAttribute)) } }
        let state = { (space: Bool) in
            "Chrome's focused window \(chromeFocused(pid) ?? 0) of profile \(front() ?? "?"), canvas on this Space \(space)"
        }  // axQueue
        func new() {  // main thread
            let space = window?.isOnActiveSpace ?? false
            axQueue.async {
                log("open: File > New \(incognito ? "Incognito window" : "window") | \(state(space))")
                let pressed = chromeFile(pid, incognito ? .newIncognito : .newWindow)
                DispatchQueue.main.async {
                    if !pressed {
                        log("open: File menu press failed")
                        self.failLoader(ph)
                    }  // its toast says Chrome didn't open the window
                    // Chrome is not brought to the front here: its new window can be born on a
                    // desktop Space, and macOS goes to the Space of the front app's window,
                    // away from the full-screen canvas. Chrome's notice hands the window over
                    // (chromeMadeWindow); with no window after 1.5 s, Chrome comes to the front
                    // the old way.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if self.pendingSpot != nil, self.asking === ph {
                            log("open: no new window taken in 1.5 s, Chrome comes to the front")
                            chrome.activate()
                        }
                        // Only this open's timer may bring Chrome forward; stale timers must never raise the top window.
                    }
                    // Chrome can leave the screen on the Space of your own full-screen window,
                    // while the new window is a normal window on the canvas's Space (measured:
                    // 1700x900@22,59, never seen by Accessibility). Come back to that Space so
                    // the window can be taken.
                    for delay in [0.8, 2.0, 4.0] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            guard self.pendingSpot != nil, self.asking === ph, self.window?.isOnActiveSpace == false
                            else { return }
                            log("open: the screen is on another Space, coming back for the new window")
                            (NSApp.delegate as? AppDelegate)?.back()
                        }
                    }
                }
            }
        }
        let home = tiles.values.filter { $0.staged && !$0.incognito && $0.profile == profile && $0.pid == pid }.max {
            $0.used < $1.used
        }  // Chrome's own: an X tile has no profile either
        let known = home?.ax
        let space = window?.isOnActiveSpace ?? false
        let chromeFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == chromeID
        axQueue.async {
            log("open: before | \(state(space))")
            // before any press: chromeMadeWindow and refresh need the count to tell the asked window
            // from yours (isAskedWindow)
            let all = chromeProfiles(pid)
            DispatchQueue.main.async { if self.asking === ph { self.pendingProfiles = all.count } }
            // A workbench window of that profile is the best start: Chrome opens the new window beside
            // it on the stage, windowed. Nothing shows on your screen.
            if let home, let ax = axWindow(home.id, pid: pid, known: known) {
                log("open: from workbench window \(home.id) of that profile")
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                return DispatchQueue.main.async {
                    if self.tiles[home.id] === home { home.ax = ax }
                    chrome.activate()
                    self.whenFocused(home) { ready in
                        // A window Chrome would not focus (61 looks) failed every open
                        // after the first. With no profile asked, the path without a
                        // workbench window presses File > New in Chrome's focused window
                        // anyway. A named profile still fails, since the window could be
                        // another profile's.
                        if ready || profile == nil {
                            if !ready {
                                log(
                                    "open: Chrome did not bring that window to the front, File > New in its focused window"
                                )
                            }
                            // The new window has the keyboard, but Chrome itself may
                            // still count another profile as the active one for a
                            // moment, and New Window then opened in that one (about 1
                            // run in 3). Chrome's Profiles menu says which profile is
                            // active.
                            func look(_ n: Int) {
                                axQueue.asyncAfter(deadline: .now() + (n == 0 ? 0 : 0.05)) {
                                    let now =
                                        profile == nil || all.count < 2
                                        ? nil : chromeProfiles(pid).first { $0.current }?.name
                                    if n == 20, let now, now != profile {
                                        log("open: Chrome's active profile is still another one after 1 s")
                                        return DispatchQueue.main.async { self.failLoader(ph) }
                                    }  // never a window in the wrong profile
                                    guard let name = profile, all.count > 1, now != name, n < 20 else {
                                        if n > 0 {
                                            log("open: Chrome's active profile is the asked one after \(n * 50) ms")
                                        }
                                        return DispatchQueue.main.async { new() }
                                    }
                                    look(n + 1)
                                }
                            }
                            look(0)
                        } else {
                            log("open: Chrome did not bring that window to the front")
                            self.failLoader(ph)
                        }
                    }
                }
            }
            func viaMenus(_ inFront: Bool) {  // axQueue
                guard let name = profile, all.count > 1, front() != name, let p = all.first(where: { $0.name == name })
                else { return DispatchQueue.main.async { new() } }
                // Another profile than Chrome's active one: Chrome first shows a window of it, or
                // makes one. Then New window is that profile's.
                log("open: Profiles menu | Chrome in front: \(inFront)")
                AXUIElementPerformAction(p.item, kAXPressAction as CFString)
                func look(_ n: Int) {  // every 0.2 s, at most 21 looks
                    axQueue.asyncAfter(deadline: .now() + 0.2) {
                        guard front() == name || n > 20 else { return look(n + 1) }
                        if !incognito, let made = newChromeWindow(after: after, pid: pid) {
                            return log("open: the profile had no window, Chrome made one: \(made)")
                        }  // that one is yours
                        DispatchQueue.main.async { new() }
                    }
                }
                look(1)
            }
            // No workbench window of that profile: Chrome will show or use one of your own windows.
            // While Chrome is the front app, macOS follows it to that window's Space. So this app takes
            // the front first, and Chrome does its menu work in the background, where macOS does not
            // follow it.
            guard chromeFront else { return viaMenus(false) }
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                func look(_ n: Int) {  // until this app has the front, at most 0.3 s
                    let front = NSWorkspace.shared.frontmostApplication
                    guard front == .current || n >= 15 else {
                        return DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { look(n + 1) }
                    }
                    axQueue.async { viaMenus(front?.bundleIdentifier == chromeID) }
                }
                look(0)
            }
        }
    }

    /// True when system-inserted text (for example from the Emoji & Symbols picker) arrived on the canvas
    /// with no Chukki text UI open and should be forwarded to the active browser tile.
    static func canForwardSystemTextToTile(
        text: String, inside: Bool, modalOpen: Bool, popoverOpen: Bool,
        renaming: Bool, tabDrawerOpen: Bool, filterLensOpen: Bool,
        firstResponderIsText: Bool, hasTargetTile: Bool
    ) -> Bool {
        _ = inside
        return !text.isEmpty && !modalOpen && !popoverOpen && !renaming
            && !tabDrawerOpen && !filterLensOpen && !firstResponderIsText && hasTargetTile
    }

    /// True when invoking `orderFrontCharacterPalette(_:)` while Chukki is frontmost should focus the active tile
    /// and open the picker against the browser instead of attaching it to the canvas.
    static func shouldRedirectCharacterPaletteToTile(
        appActive: Bool, inside: Bool, modalOpen: Bool, popoverOpen: Bool,
        renaming: Bool, tabDrawerOpen: Bool, filterLensOpen: Bool,
        firstResponderIsText: Bool, hasTargetTile: Bool
    ) -> Bool {
        appActive && !inside && !modalOpen && !popoverOpen && !renaming
            && !tabDrawerOpen && !filterLensOpen && !firstResponderIsText && hasTargetTile
    }

    func activeTextTargetTile() -> Tile? {
        guard let t = inside ?? away ?? focus,
            tiles[t.id] === t, t.staged, !t.closing, t.paused == nil, !isConcealed(t),
            t.app != nil, t.ax != nil
        else { return nil }
        return t
    }

    @objc func orderFrontCharacterPalette(_ sender: Any?) {
        let target = activeTextTargetTile()
        guard
            Self.shouldRedirectCharacterPaletteToTile(
                appActive: NSApp.isActive,
                inside: inside != nil,
                modalOpen: modal != nil,
                popoverOpen: newWindowPopover != nil,
                renaming: renaming != nil,
                tabDrawerOpen: isTabDrawerOpen,
                filterLensOpen: filterLensBar != nil,
                firstResponderIsText: window?.firstResponder is NSText,
                hasTargetTile: target != nil),
            let t = target
        else {
            NSApp.orderFrontCharacterPalette(sender)
            return
        }
        wideTill = max(wideTill, CACurrentMediaTime() + 2.5)
        setWide(t, true, ["emoji"], foreign: true)
        focusOn(t, deferLOD: false, knownYours: true, verifyFocus: true)
        whenFocused(t, keys: false) { [weak self] ready in
            guard let self else { return }
            guard ready, self.tiles[t.id] === t else {
                NSApp.orderFrontCharacterPalette(sender)
                return
            }
            guard let src = CGEventSource(stateID: .privateState),
                let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Space), keyDown: true),
                let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Space), keyDown: false)
            else {
                NSApp.orderFrontCharacterPalette(sender)
                return
            }
            down.flags = [.maskCommand, .maskControl]
            up.flags = [.maskCommand, .maskControl]
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            self.lookSoon = max(self.lookSoon, CACurrentMediaTime() + 1.8)
            self.wakeLookTimer(urgent: true)
            for delay in [0.03, 0.12, 0.25] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.tiles[t.id] === t else { return }
                    self.lookMenus()
                }
            }
        }
    }

    /// Forwards text committed to `CanvasView` (for example from the Emoji & Symbols picker) into `target`
    /// using a transient-marked pasteboard write and spaced private-state Cmd+V so Chromium, Electron, and WebKit
    /// reliably accept surrogate pairs, ZWJ clusters, and flags without polluting clipboard managers.
    func forwardInsertedText(_ raw: String, to target: Tile) {
        focusOn(target, deferLOD: false, knownYours: true, verifyFocus: true)
        whenFocused(target, keys: false) { [weak self] ready in
            guard let self, self.tiles[target.id] === target, let pid = target.pid else { return }
            let targetFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            guard ready || targetFront else { return }
            self.forwardInsertedTextViaPasteboard(raw, to: target, pid: pid)
        }
    }

    /// Clipboard restore delay after forwarding an Emoji Picker insertion via transient pasteboard (`1.2 s` so
    /// heavy browser load never causes late `Cmd+V` processing to paste the restored clipboard instead of the emoji).
    static let emojiPasteRestoreDelay: Double = 1.2

    /// Pure `changeCount` guard for restoring the pre-emoji clipboard snapshot without clobbering newer copies.
    static func shouldRestoreEmojiPasteboard(currentChangeCount: Int, writtenChangeCount: Int?) -> Bool {
        guard let writtenChangeCount else { return false }
        return currentChangeCount == writtenChangeCount
    }

    private func forwardInsertedTextViaPasteboard(_ raw: String, to target: Tile, pid: pid_t) {
        let pb = NSPasteboard.general
        emojiPasteRestoreWork?.cancel()
        if emojiPasteSnapshot == nil {
            let items = pb.pasteboardItems ?? []
            emojiPasteSnapshot = items.map { item in
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                return dict
            }
        }
        let item = NSPasteboardItem()
        item.setString(raw, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("de.petermaurer.TransientPasteboardType"))
        pb.clearContents()
        pb.writeObjects([item])
        emojiPasteWrittenCount = pb.changeCount

        let scheduleRestore: (Double) -> Void = { [weak self] delay in
            guard let self else { return }
            self.emojiPasteRestoreWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let pb = NSPasteboard.general
                if Self.shouldRestoreEmojiPasteboard(
                    currentChangeCount: pb.changeCount, writtenChangeCount: self.emojiPasteWrittenCount),
                    let snapshot = self.emojiPasteSnapshot
                {
                    pb.clearContents()
                    if !snapshot.isEmpty {
                        let restored: [NSPasteboardItem] = snapshot.compactMap { entry in
                            guard !entry.isEmpty else { return nil }
                            let restoredItem = NSPasteboardItem()
                            for (type, data) in entry {
                                restoredItem.setData(data, forType: type)
                            }
                            return restoredItem
                        }
                        if !restored.isEmpty { pb.writeObjects(restored) }
                    }
                }
                self.emojiPasteSnapshot = nil
                self.emojiPasteWrittenCount = nil
                self.emojiPasteRestoreWork = nil
            }
            self.emojiPasteRestoreWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        guard let src = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
            let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else {
            scheduleRestore(0.05)
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) {
            up.postToPid(pid)
        }
        scheduleRestore(Self.emojiPasteRestoreDelay)
        log("emoji: pasted \(raw.count) char(s) to window \(target.id)")
    }

}

extension CanvasView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let raw = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        let target = activeTextTargetTile()
        guard
            Self.canForwardSystemTextToTile(
                text: raw,
                inside: inside != nil,
                modalOpen: modal != nil,
                popoverOpen: newWindowPopover != nil,
                renaming: renaming != nil,
                tabDrawerOpen: isTabDrawerOpen,
                filterLensOpen: filterLensBar != nil,
                firstResponderIsText: window?.firstResponder is NSText,
                hasTargetTile: target != nil),
            let t = target
        else { return }
        forwardInsertedText(raw, to: t)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let mouse = NSEvent.mouseLocation
        var x = mouse.x
        var y = mouse.y
        if let f = window?.frame, !f.isEmpty {
            x = min(max(x, f.minX), max(f.minX, f.maxX - 1))
            y = min(max(y, f.minY), max(f.minY, f.maxY - 18))
        }
        return NSRect(x: x, y: y, width: 1, height: 18)
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }
}
