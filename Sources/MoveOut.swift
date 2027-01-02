// Move out: a window leaves the canvas and is a plain Chrome window on your desktop again, until you bring it back
// or Chukki opens again. macOS leaves protected video out of every capture, so only the real window can show it, and
// moving out is the way to watch it.
import AppKit
import IOSurface

/// Where a page has its videos (units of the window, y down): one question. Chromium has no word for a video, but it
/// answers the one for pictures with the videos too, and only those are plain groups (IsImageOrVideo, Chrome 159).
/// WebKit gives pictures alone: none are found there.
func videosOn(_ page: AXUIElement, _ window: AXUIElement) -> [CGRect] {
    var v: CFTypeRef?
    let ask: [String: Any] = [
        "AXSearchKey": "AXGraphicSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": 50,
        "AXVisibleOnly": true, "AXImmediateDescendantsOnly": false,
    ]
    AXUIElementCopyParameterizedAttributeValue(
        page, "AXUIElementsForSearchPredicate" as CFString, ask as CFDictionary, &v)
    let found = (v as? [AXUIElement] ?? []).compactMap { e -> (on: Bool, r: CGRect)? in
        let a = axValues(e, [kAXRoleAttribute, kAXEnabledAttribute, kAXPositionAttribute, kAXSizeAttribute])
        guard a[0] as? String == kAXGroupRole, let r = axRect(a[2], a[3]) else { return nil }
        return (a[1] as? Bool ?? false, r)
    }
    guard let f = axFrame(window), let p = axFrame(page) else { return [] }
    return videoBoxes(found, page: p, window: f)
}
/// The ones in sight and large enough to watch (as miniPart). on: false for a video that has nothing to play.
func videoBoxes(_ found: [(on: Bool, r: CGRect)], page: CGRect, window f: CGRect) -> [CGRect] {
    found.compactMap {
        let r = $0.r.intersection(page).intersection(f)
        guard $0.on, !r.isNull, r.width >= 240, r.height >= 135 else { return nil }
        return CGRect(
            x: (r.minX - f.minX) / f.width, y: (r.minY - f.minY) / f.height, width: r.width / f.width,
            height: r.height / f.height)
    }
}

/// Tracks a DRM-protected video window moved out to the desktop so Chukki can offer a 1-click return when paused or finished.
struct DRMOutWatch {
    let pid: pid_t
    let bundleID: String?
    let rescuedAt: Double
    var quietSince: Double?
    var lastCheckAt: Double = 0
    var lastAwayCheck: Bool = false
    var pendingOffer = false
    var offered = false
}

/// Where a window goes on your screen s: the home it had there, else the middle, no larger than the screen. All
/// from the top left.
func outFrame(home: CGRect?, size: CGSize, on s: CGRect) -> CGRect {
    if let h = home, s.contains(CGPoint(x: h.midX, y: h.midY)) {
        let w = min(h.width, s.width).rounded(.down)
        let hgt = min(h.height, s.height).rounded(.down)
        let x = min(max(h.minX.rounded(), s.minX), s.maxX - w)
        let y = min(max(h.minY.rounded(), s.minY), s.maxY - hgt)
        return CGRect(x: x, y: y, width: w, height: hgt)
    }
    let z = CGSize(width: min(size.width, s.width), height: min(size.height, s.height))
    return CGRect(x: s.midX - z.width / 2, y: s.midY - z.height / 2, width: z.width, height: z.height).integral
}

extension CanvasView {
    @objc func moveOutItem(_ i: NSMenuItem) { moveOut(meant(i)) }
    /// The windows go to the screen the canvas is on, the last one in front with the keyboard. Their spot, name
    /// and colour here are kept (savePlaces).
    func moveOut(_ ts: [Tile]) {
        if let t = ts.first(where: { page?.id == $0.id }) {  // as closeWindow: out of the page's full screen first
            return pagesOut(quick: true) { [weak self, weak t] ok in
                guard let self, let t, !Tile.quitting else { return }
                if ok {
                    self.pageEnd(t)
                    self.moveOut(ts)
                } else {
                    self.showToast(Copy.Toast.pageStays)
                }
            }
        }
        let go = ts.filter { $0.ax != nil && $0.pid != nil && tiles[$0.id] === $0 }
        let screen = realScreenFrame(visible: true)
        guard !go.isEmpty, !screen.isEmpty else {
            return showToast(Copy.Toast.stillOpening)
        }
        haptic(.land)
        leaveTile()
        go.forEach { unpinLive($0.id) }
        savePlaces()
        var exitedFull = false
        for t in go {
            guard let ax = t.ax, let pid = t.pid else { continue }
            let pulledOnly =
                CompanionAppStore.shared.isPulled(t.id)
                && !CompanionAppStore.shared.isOptedIn(t.app?.bundleIdentifier)
            CompanionAppStore.shared.releasePulledWindow(id: t.id)
            movedOut[t.id] = ax
            if focus === t { focus = nil }  // no jump to the next window: you go with this one
            // not the half's. Not split(of:): the other half may have gone out one step ago
            let pair = splits.first { $0.has(t.id) }
            let size = pair?.was(t.id) ?? sizeKept(t)
            let zoom = pair?.zoom(t.id) ?? ownZoom(t)
            let to = outFrame(home: home(t), size: size, on: screen)
            let name = isConcealed(t) ? baseName(t) : tileNames[String(t.id)] ?? t.tabTitle ?? t.window?.title ?? ""
            let own = CGSize(width: size.width * zoom, height: size.height * zoom)
            outNames[t.id] = name
            let piled = piles.contains { $0.contains(t.id) }
            let seen = calm ? nil : still(t)
            forget(t)
            if pulledOnly {
                seen?.removeFromSuperlayer()
                seen?.contents = nil
            } else {
                // Its own spot; beside the pile if it was a card of one.
                let ph = markOut(
                    t.id, at: piled ? freeSpot(near: t.layer.position, among: occupied(), size: own) : t.layer.position,
                    name, size, zoom, t.appIcon ?? t.app?.icon)
                if let seen {
                    world.insertSublayer(seen, below: ph.layer)
                    iris(seen, ph.layer.frame.size, opens: false) {
                        seen.removeFromSuperlayer()
                        seen.contents = nil
                    }
                }
            }
            if full?.id == t.id {
                exitedFull = true
                endFull(skipNearShade: true)
            }  // after the tile is gone: no order for its old size goes to Chrome
            putOut(t.id, ax, pid, to, front: t === go.last, clearMovedOut: pulledOnly)
        }
        if exitedFull, full == nil, splitPair == nil, fan == nil {
            glide(to: adaptCamera(lookout ?? allWindows() ?? cam))
        }
        refresh()
    }
    /// Until the window is there: a busy Chrome drops an order, and macOS does while a window leaves full
    /// screen. After 18 looks it is a tile again, never lost on the hidden display.
    private func putOut(
        _ id: CGWindowID, _ ax: AXUIElement, _ pid: pid_t, _ to: CGRect, front: Bool,
        clearMovedOut: Bool = false, _ n: Int = 0
    ) {
        guard movedOut[id] != nil, !Tile.quitting else { return }  // asked back, or closed
        guard n < 18 else {
            let label = outName(id)
            movedOut[id] = nil
            outNames[id] = nil
            lookDue = true
            showToast("Could not move \(label) out. It stayed on the canvas.")
            return log("moved out: window \(id) did not go, it is a tile again")
        }
        axQueue.async { [weak self] in
            if axBool(ax, "AXFullScreen") {
                AXUIElementSetAttributeValue(ax, "AXFullScreen" as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            DispatchQueue.main.async {
                guard let self, self.movedOut[id] != nil, !Tile.quitting else { return }
                self.move(ax, to: to) { [weak self] in
                    axQueue.async { [weak self] in
                        let there =
                            axFrame(ax).map { abs($0.midX - to.midX) < 100 && abs($0.midY - to.midY) < 100 } == true
                            && !axBool(ax, "AXFullScreen")  // Chrome and the menu bar can shift it a little
                        if there, front {
                            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                            AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                        }
                        DispatchQueue.main.async {
                            guard let self, self.movedOut[id] != nil, !Tile.quitting else { return }
                            guard there else {
                                return DispatchQueue.main.asyncAfter(deadline: .now() + (n < 5 ? 0.1 : 0.4)) {
                                    [weak self] in
                                    self?.putOut(
                                        id, ax, pid, to, front: front, clearMovedOut: clearMovedOut, n + 1)
                                }
                            }
                            dropHome(id)
                            if clearMovedOut {
                                self.movedOut[id] = nil
                                self.outNames[id] = nil
                            }
                            log("moved out: window \(id) to \(to) after \(n) looks")
                            if front {
                                self.focusSuppressor.mark(pid: pid, tileID: id, duration: 0.85)
                                NSRunningApplication(processIdentifier: pid).map { bringFront($0, window: ax) }
                            }
                        }
                    }
                }
            }
        }
    }
    /// Its spot on the canvas says where it is, and a click there brings it back. A small card, as large on the
    /// screen at every zoom as a name strip is: its app's icon with an arrow out, its name, where it is. size
    /// and zoom are the window's own, for the view that goes to it.
    @discardableResult func markOut(
        _ id: CGWindowID, at c: CGPoint, _ name: String, _ size: CGSize, _ zoom: CGFloat, _ icon: NSImage?
    ) -> Tile {
        let t = Tile(id: 0, window: nil, size: size, origin: .zero)
        let k = Settings.shared.theme.ink
        let light = Settings.shared.theme.light
        let fill = Tokens.placeholder(light: light)
        let face = CALayer()
        let wide = { (s: String, f: Tokens.Face) in
            (s as NSString).size(withAttributes: [.font: Tokens.font(f)]).width.rounded(.up) + 2
        }
        let w = min(max(wide(name, Tokens.pill), wide(Copy.Strip.stillComing, Tokens.caption)), 176)
        t.zoom = zoom
        t.expect = id
        t.note = name
        t.appIcon = icon
        t.card = CGSize(width: 52 + w + 32, height: 52)
        face.frame = CGRect(origin: .zero, size: t.card)
        face.backgroundColor = fill.cgColor
        face.cornerRadius = Tokens.Radius.tile
        face.cornerCurve = .continuous
        face.borderWidth = 1
        face.borderColor = k.withAlphaComponent(Tokens.previewEdge).cgColor
        // in the middle of its window, when that comes (takeOver)
        face.autoresizingMask = [.layerMinXMargin, .layerMaxXMargin, .layerMinYMargin, .layerMaxYMargin]
        func text(_ f: Tokens.Face, _ a: CGFloat, _ y: CGFloat, _ h: CGFloat, _ s: String) -> CATextLayer {
            let l = CATextLayer()
            l.frame = CGRect(x: 52, y: y, width: w, height: h)
            l.font = Tokens.font(f)
            l.fontSize = f.size
            l.foregroundColor = k.withAlphaComponent(a).cgColor
            l.truncationMode = .end
            l.contentsScale = 2
            l.string = s
            l.actions = Chrome.still("string", "contents")
            face.addSublayer(l)
            return l
        }
        _ = text(Tokens.pill, Tokens.inkPrimary, 26, 17, name)
        t.says = text(Tokens.caption, Tokens.inkSecondary, 10, 14, Copy.Strip.isOut)
        let pic = CALayer()
        let out = CALayer()
        pic.frame = CGRect(x: 12, y: 12, width: 28, height: 28)
        pic.contents = icon?.layerContents(forContentsScale: 2)
        pic.contentsGravity = .resizeAspect
        pic.staysSharpWhenSmaller()
        out.frame = CGRect(x: 29, y: 8, width: 16, height: 16)
        out.cornerRadius = 8
        out.backgroundColor = k.cgColor
        out.borderWidth = 2
        out.borderColor = fill.cgColor  // the rim in the card's colour cuts it out of the icon
        out.contents = Chrome.mark(fill, "arrow.up.forward", Copy.Strip.isOut, size: 7, weight: .heavy)
        out.contentsGravity = .center
        out.contentsScale = 2
        let cross = CALayer()
        cross.frame = CGRect(x: t.card.width - 26, y: 26, width: 18, height: 18)
        cross.cornerRadius = 9
        cross.contents = Chrome.mark(
            k.withAlphaComponent(Tokens.inkPrimary), "xmark", Copy.Strip.leaveIt, size: 8, weight: .bold)
        cross.opacity = 0.6
        cross.contentsGravity = .center
        cross.contentsScale = 2
        t.cross = cross
        face.addSublayer(pic)
        face.addSublayer(out)
        face.addSublayer(cross)
        loaders.append(t)
        dress(t)
        t.shadow.isHidden = true
        t.strip.isHidden = true  // flat, with no strip: no window lies here
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.layer.backgroundColor = nil
        t.layer.bounds.size = t.card
        t.layer.position = c
        t.layer.addSublayer(face)
        layoutCard(t)
        if bg.isHidden { t.layer.isHidden = true }
        // Keep a card created while a stack is fanned behind the shade and dimmed so gather() restores it cleanly.
        if fan != nil {
            if shade.superlayer === world {
                world.insertSublayer(t.layer, below: shade)
                invalidateZOrder()
            }
            let a = CABasicAnimation(keyPath: "opacity")
            a.isAdditive = true
            a.fromValue = 0
            a.toValue = -1
            a.duration = Tokens.fanDimIn
            a.timingFunction = easeOut
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            t.layer.add(a, forKey: "fan")
        }
        CATransaction.commit()
        markFades(face, in: true)
        return t
    }
    /// Each frame the zoom changes: the same size on the screen, and never wider than its window would be there.
    func layoutCard(_ t: Tile) {
        let k = min(1 / cam.scale, t.size.width * t.zoom * 0.9 / t.card.width)
        t.layer.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
    }
    private func markFades(_ face: CALayer?, in on: Bool) {
        guard let face else { return }
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = on ? 0 : 1
        o.toValue = on ? 1 : 0
        o.duration = calm ? Tokens.calmFade : on ? Tokens.tileAppearFade : Tokens.tileClose
        o.timingFunction = easeOut
        face.add(o, forKey: "fade")
        if !on { face.opacity = 0 }
        guard !calm else { return }
        let s = on ? Tokens.spring("transform.scale", Tokens.tileAppear) : CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = on ? 0.94 : 1
        s.toValue = on ? 1 : 0.96
        if !on {
            s.duration = Tokens.tileClose
            s.timingFunction = easeOut
        }
        face.add(s, forKey: "size")
    }
    /// The window closes into its card, and opens out of it, around its middle: one way, there and back. small:
    /// the card, in world points.
    func iris(_ l: CALayer, _ small: CGSize, opens: Bool, then: (() -> Void)? = nil) {
        let mask = CALayer()
        let a = Tokens.spring("bounds.size", Tokens.panelOpen)
        let all = l.bounds.size
        let from = opens ? small : all
        let to = opens ? all : small
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            if l.mask === mask {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                l.mask = nil
                CATransaction.commit()
            }
            then?()
        }
        mask.backgroundColor = NSColor.black.cgColor
        mask.cornerRadius = l.cornerRadius
        mask.cornerCurve = .continuous
        mask.position = CGPoint(x: l.bounds.midX, y: l.bounds.midY)
        mask.bounds.size = to
        a.fromValue = NSValue(size: from)
        a.toValue = NSValue(size: to)
        mask.add(a, forKey: "iris")
        l.mask = mask
        if !opens {
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 1
            o.toValue = 0
            o.duration = Tokens.panelOpen.response
            o.timingFunction = easeOut
            l.opacity = 0
            l.add(o, forKey: "fade")
        }
        CATransaction.commit()
    }
    /// The last picture of a tile, where it is, for the moment after it is gone.
    private func still(_ t: Tile) -> CALayer {
        let l = CALayer()
        l.frame = t.layer.frame
        l.contents = t.layer.contents
        l.contentsRect = t.layer.contentsRect
        l.contentsGravity = t.layer.contentsGravity
        l.cornerRadius = t.layer.cornerRadius
        l.staysSharpWhenSmaller()
        l.backgroundColor = t.layer.backgroundColor
        return l
    }
    /// A window you moved out closed, or the theme went light or dark: its mark goes, or is drawn again.
    func unmarkOut(_ ph: Tile) {
        loaders.removeAll { $0 === ph }
        if outHover === ph { outHover = nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in self?.dropLayers(ph) }
        markFades(ph.says?.superlayer, in: false)
        CATransaction.commit()
    }
    func repaintMarks() {
        for ph in outMarks
        where ph.says?.superlayer?.backgroundColor != Tokens.placeholder(light: Settings.shared.theme.light).cgColor {
            let says = ph.says?.string as? String
            unmarkOut(ph)
            markOut(ph.expect, at: ph.layer.position, ph.note ?? "", ph.size, ph.zoom, ph.appIcon).says?.string = says
        }
    }
    var outMarks: [Tile] {
        loaders.isEmpty ? [] : loaders.filter { movedOut[$0.expect] != nil || comingBack[$0.expect] != nil }
    }
    /// The cross of a card: its top right corner, a little more than what you see of it.
    func onCross(_ ph: Tile, _ p: CGPoint) -> Bool {
        let v = cam.toView(ph.layer.frame)
        let k = v.width / max(ph.card.width, 1)
        return ph.cross != nil && movedOut[ph.expect] != nil
            && CGRect(x: v.maxX - 32 * k, y: v.maxY - 32 * k, width: 32 * k, height: 32 * k).contains(p)
    }
    /// The window stays on your desktop and its card goes. The menus, the Dock's menu and the key still bring it back.
    func leaveOut(_ ph: Tile) {
        guard movedOut[ph.expect] != nil else { return }
        haptic(.press)
        unmarkOut(ph)
        log("moved out: the card of window \(ph.expect) closed, the window stays out")
        guard !UserDefaults.standard.bool(forKey: "outTold") else { return }
        UserDefaults.standard.set(true, forKey: "outTold")
        showToast(Copy.Toast.leftOut)
    }
    /// What the Dock's menu calls a window you moved out, also when its card is gone.
    func outName(_ id: CGWindowID) -> String { tileNames[String(id)] ?? outNames[id] ?? Copy.Strip.fallback(Int(id)) }
    func hasOut(_ pid: pid_t) -> Bool {
        movedOut.values.contains { e in
            var p: pid_t = 0
            return AXUIElementGetPid(e, &p) == .success && p == pid
        }
    }
    /// The key, pressed in a window you moved out: that one comes back, and the canvas with it.
    func bringBackFront() {
        guard !movedOut.isEmpty, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        focusQueue.async { [weak self] in
            let id = chromeFocused(pid)
            DispatchQueue.main.async {
                guard let self, let id, self.movedOut[id] != nil else { return }
                self.bringBack([id])
                (NSApp.delegate as? AppDelegate)?.back()
            }
        }
    }
    func outMark(at p: CGPoint) -> Tile? {
        guard full == nil, splitPair == nil, page == nil, fan == nil else { return nil }
        return outMarks.first { !$0.layer.isHidden && cam.toView($0.layer.frame).contains(p) }
    }
    /// What the window takes on the canvas when it is back.
    func place(of ph: Tile) -> CGRect {
        let w = ph.size.width * ph.zoom
        let h = ph.size.height * ph.zoom
        return CGRect(x: ph.layer.position.x - w / 2, y: ph.layer.position.y - h / 2, width: w, height: h)
    }
    /// Under the pointer a card says what a click does, on its cross too.
    func hoverMark(_ ph: Tile?, cross: Bool = false) {
        let ph = ph.flatMap { movedOut[$0.expect] != nil ? $0 : nil }
        guard ph !== outHover || cross != outOnCross else { return }
        outOnCross = cross
        for (t, on) in [(outHover === ph ? nil : outHover, false), (ph, true)] {
            guard let t, let l = t.says, let face = l.superlayer, movedOut[t.expect] != nil else { continue }
            let f = CATransition()
            let k = Settings.shared.theme.ink
            f.duration = on ? Tokens.hoverIn : Tokens.hoverOut
            f.timingFunction = easeOut
            l.add(f, forKey: "says")
            l.string = !on ? Copy.Strip.isOut : cross ? Copy.Strip.leaveIt : Copy.Strip.bringIt
            CATransaction.begin()
            CATransaction.setAnimationDuration(f.duration)
            CATransaction.setAnimationTimingFunction(easeOut)
            face.borderColor = k.withAlphaComponent(on && !cross ? 0.4 : Tokens.previewEdge).cgColor
            t.cross?.opacity = on && cross ? 1 : 0.6
            t.cross?.backgroundColor = k.withAlphaComponent(on && cross ? Tokens.keyCapFill * 2 : 0).cgColor
            CATransaction.commit()
        }
        outHover = ph
    }
    /// It answers the press, not the release.
    func pressMark(_ ph: Tile, _ down: Bool) {
        guard let face = ph.says?.superlayer else { return }
        if calm {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            face.opacity = down ? 0.6 : 1
            CATransaction.commit()
            return
        }
        let a = down ? CABasicAnimation(keyPath: "transform.scale") : Tokens.spring("transform.scale", Tokens.pressBack)
        let to: CGFloat = down ? 0.97 : 1
        a.fromValue = face.presentation()?.transform.m11 ?? face.transform.m11
        a.toValue = to
        if down {
            a.duration = Tokens.press
            a.timingFunction = easeOut
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        face.transform = CATransform3DMakeScale(to, to, 1)
        face.add(a, forKey: "press")
        CATransaction.commit()
    }
    /// Its window is there: the card stands in the middle of it until the first picture (dropFace), and the
    /// window opens around it.
    func openMark(_ ph: Tile, _ t: Tile) {
        guard let face = t.says?.superlayer, let hold = face.superlayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hold.frame = t.layer.bounds
        face.position = CGPoint(x: hold.bounds.midX, y: hold.bounds.midY)
        let k = ph.layer.transform.m11
        face.transform = CATransform3DMakeScale(k, k, 1)
        CATransaction.commit()
        if calm {
            appear(t)
        } else {
            iris(t.layer, ph.layer.frame.size, opens: true)
            for l in [t.shadow, t.strip] {
                let o = CABasicAnimation(keyPath: "opacity")
                o.fromValue = 0
                o.toValue = l.opacity
                o.duration = Tokens.panelOpen.response
                o.timingFunction = easeOut
                l.add(o, forKey: "appear")
            }
        }
    }
    /// The window of a menu item (its tag), or every window you moved out, back at its spot on the canvas; the
    /// view goes to the last one (reached).
    @objc func bringBackItem(_ i: Any?) {
        let one = CGWindowID((i as? NSMenuItem)?.tag ?? 0)
        bringBack(movedOut.keys.filter { one == 0 || $0 == one })
    }
    func bringBack(_ ids: [CGWindowID]) {
        guard !ids.isEmpty else { return }
        // Without a live hidden display (e.g. lid shut in clamshell mode), refresh cannot adopt windows back;
        // refuse before mutating movedOut so cards stay clickable once the stage returns.
        guard !places.isEmpty, !lidAway else { return showToast(Copy.Toast.notReady) }
        if let p = page {
            return pagesOut(quick: true) { [weak self] ok in
                guard let self, !Tile.quitting else { return }
                if ok {
                    if let pt = self.tiles[p.id] {
                        self.pageEnd(pt) { [weak self] in
                            guard let self, !Tile.quitting else { return }
                            self.bringBack(ids)
                        }
                    } else {
                        self.cleanupInterruptedPageFull(nil, clearFocusFull: true)
                        self.bringBack(ids)
                    }
                } else {
                    self.showToast(Copy.Toast.pageStays)
                }
            }
        }
        log("moved out: \(ids.count) asked back")
        haptic(.land)
        for id in ids {
            mediaState.drmOut.removeValue(forKey: id)
            comingBack[id] = movedOut.removeValue(forKey: id)
            outNames[id] = nil
        }
        let marks = loaders.filter { ids.contains($0.expect) }
        for ph in marks {
            if outHover === ph { outHover = nil }
            ph.says?.string = Copy.Strip.comingBack
            ph.cross?.isHidden = true
            whileWaiting(3, ph) { ph.says?.string = Copy.Strip.stillComing }
        }
        let wasFull = full != nil
        if wasFull { endFull(skipNearShade: true) }
        if splitPair != nil { endSplitPair(stay: marks.count == 1) }
        if fan != nil { gather(follow: false) }
        if marks.count == 1 {
            glide(to: tileView(marks[0]))
        } else if wasFull, full == nil, splitPair == nil, fan == nil {
            glide(to: adaptCamera(lookout ?? allWindows() ?? cam))
        }
        pollFast = max(pollFast, CACurrentMediaTime() + 3)
        refresh()
    }

    static let protectedBlackChecks = 3
    /// Protected video stays black. One that opens on black or still loads is black too, for a moment: it had the
    /// message within 1.2 s of its first sound.
    static let protectedBlackSeconds = 3.0
    static func isProtected(looks: Int, black: Double) -> Bool {
        looks >= protectedBlackChecks && black >= protectedBlackSeconds
    }
    static let protectedToastText = "Protected video needs your desktop screen"
    static let protectedToastAction = "Watch on Desktop"

    private static var drmWatchBusy = Set<ObjectIdentifier>()
    private static var protectedCheckState:
        [CGWindowID: (soundAt: Double, title: String, liveHits: Int, lastAt: Double)] = [:]
    private static var emptyVideoState: [CGWindowID: (title: String, size: CGSize, at: Double)] = [:]

    /// Can a video of one flat colour be the one you hear? Not while something moves in the window (that is the one that
    /// plays), nor while a video floats in its own window: its place in the page is empty then.
    static func canBeBlank(_ m: Media, videos: Int, rounds: Int, floats: Bool) -> Bool {
        m == .audio && videos > 0 && rounds == 0 && !floats
    }
    /// Asks the page where its videos are: every 5 s, and every 1.5 s once one is blank, as a scroll moves it.
    /// Read-only (never activates AXEnhancedUserInterface), waits >= 2 s of motionless audio on multi-tab browsers,
    /// and backs off to 30 s on audio-only pages with no video.
    private func askVideos(_ t: Tile) {
        let now = CACurrentMediaTime()
        guard !isMediaAway, let ax = t.ax,
            t.isWeb || (t.soundAt > 0 && now - t.soundAt >= 2.0),
            canInspectBrowserDOM(
                isWeb: t.isWeb, isAudio: t.media == .audio, inFront: t.frontAudio,
                isFocusedWindow: t === inside || t === focus,
                isFocusedBrowserProcess: focusedMultiTabBrowserPIDs().contains(t.pid ?? 0),
                readOnly: true)
        else {
            t.videoBoxes = []
            return
        }
        let title = t.tabTitle ?? t.window?.title ?? ""
        let size = t.size
        if t.blackLooks == 0, t.videoBoxes.isEmpty, let empty = Self.emptyVideoState[t.id],
            empty.title == title, empty.size == size, now - empty.at < 30.0
        {
            return
        }
        guard now - t.videoBoxesAt > (t.blackLooks == 0 ? 5 : 1.5) else { return }
        t.videoBoxesAt = now
        let tid = t.id
        mediaQueue.async { [weak self, weak t] in
            guard let t, !Tile.quitting else { return }
            // a browser's window may show another tab since its player was found
            let boxes = ((t.isWeb ? t.songPage : nil) ?? pageIn(ax)).map { videosOn($0, ax) } ?? []
            DispatchQueue.main.async {
                t.videoBoxes = boxes
                if self != nil {
                    if Self.emptyVideoState.count > 64 { Self.emptyVideoState.removeAll(keepingCapacity: true) }
                    if boxes.isEmpty {
                        Self.emptyVideoState[tid] = (title: title, size: size, at: CACurrentMediaTime())
                    } else {
                        Self.emptyVideoState.removeValue(forKey: tid)
                    }
                }
            }
        }
    }

    /// Protected-video detection: for 3 s in a row while audio plays, the video rect is pure uniform `#000000`, or every
    /// video the page has in sight is one flat colour (Spotify's is dark grey) and nothing else moves. Not
    /// while a page goes in or out of full screen: its picture is black on the way. Respects `Settings.shared.bool(.autoRescueDRM)` when enabled, or shows an
    /// actionable toast ("Watch on Desktop" [Return]) and offers a 1-click return when playback pauses or finishes.
    /// Once live non-black video motion is confirmed on the current playback session, skips pinning 8-slot pool
    /// IOSurfaces during active/focused video and samples non-focused video at most once every 5 s.
    func lookProtected(_ t: Tile) {
        guard pageCover == nil, !held(t) else {
            if t.blackLooks < 10 { t.blackLooks = 0 }
            return
        }
        guard t.media == .audio, t.staged, t.paused == nil, t.blackLooks < 10, !isMediaAway,
            window?.occlusionState.contains(.visible) == true,
            let s = latestSurface(for: t).0 as? IOSurface
        else { return }
        let now = CACurrentMediaTime()
        let title = t.tabTitle ?? t.window?.title ?? ""
        let soundAt = t.soundAt
        if Self.protectedCheckState.count > 64 {
            Self.protectedCheckState = Self.protectedCheckState.filter { tiles[$0.key] != nil }
        }
        if var st = Self.protectedCheckState[t.id], st.soundAt == soundAt, st.title == title {
            if st.liveHits >= 2 {
                if (page?.id == t.id || directTile === t || focus === t) && moving(t) { return }
                guard now - st.lastAt >= 5.0 else { return }
            }
            st.lastAt = now
            Self.protectedCheckState[t.id] = st
        } else {
            Self.protectedCheckState[t.id] = (soundAt: soundAt, title: title, liveHits: 0, lastAt: now)
        }
        Tile.lock.lock()
        let v = t.video
        Tile.lock.unlock()
        // no new picture since the last look: nothing moves, and nothing would count its rounds down
        let rounds = v.sampleSeq == t.videoSeq ? 0 : v.rounds
        t.videoSeq = v.sampleSeq
        if rounds == 0 { askVideos(t) }
        let boxes =
            CanvasView.canBeBlank(
                t.media, videos: t.videoBoxes.count, rounds: rounds, floats: pip != nil || !pipsOut.isEmpty)
            ? t.videoBoxes.map { miniContentsRect(videoPart: $0, tileContentsRect: t.layer.contentsRect) } : []
        s.incrementUseCount()
        DispatchQueue.global(qos: .utility).async { [weak self, weak t] in
            defer { s.decrementUseCount() }
            guard let p = s.lockedPixels() else { return }
            let w = s.width
            let h = s.height
            let bpr = s.bytesPerRow
            var pure = false
            let black: Bool
            if w >= 16, h >= 16, s.pixelFormat == kCVPixelFormatType_32BGRA, bpr >= w * 4 {
                pure = VideoPart.blackBox(p, w, h, bpr)
                black =
                    pure
                    || !boxes.isEmpty
                        && boxes.allSatisfy {
                            VideoPart.blank(
                                p, w, h, bpr,
                                in: CGRect(
                                    x: $0.minX * CGFloat(w), y: (1 - $0.maxY) * CGFloat(h),
                                    width: $0.width * CGFloat(w), height: $0.height * CGFloat(h)))
                        }
            } else {
                black = false
            }
            s.unlock(options: .readOnly, seed: nil)
            DispatchQueue.main.async {
                guard let self, let t, !Tile.quitting, self.tiles[t.id] === t, t.media == .audio, t.blackLooks < 10
                else { return }
                let now = CACurrentMediaTime()
                if t.blackLooks == 0 { t.blackSince = now }
                t.blackLooks = black ? min(t.blackLooks + 1, 9) : 0
                if var st = Self.protectedCheckState[t.id], st.soundAt == soundAt, st.title == title {
                    st.liveHits = black ? 0 : min(st.liveHits + 1, 2)
                    Self.protectedCheckState[t.id] = st
                }
                if CanvasView.isProtected(looks: t.blackLooks, black: now - t.blackSince) {
                    t.blackLooks = 10  // Sentinel: rescued/prompted once for this playback session
                    Self.protectedCheckState.removeValue(forKey: t.id)
                    log("protected: window \(t.id) plays sound over a blank video")
                    // by itself only from pure black: another flat colour can be a title card, and that is no reason to take
                    // the window away
                    if pure, Settings.shared.bool(.autoRescueDRM) {
                        self.rescueProtectedToDesktop(t, auto: true)
                    } else {
                        self.showToast(
                            CanvasView.protectedToastText,
                            action: CanvasView.protectedToastAction
                        ) { [weak self, weak t] in
                            guard let self, let t, self.tiles[t.id] === t else { return }
                            self.rescueProtectedToDesktop(t, auto: false)
                        }
                    }
                }
            }
        }
    }

    func rescueProtectedToDesktop(_ t: Tile, auto: Bool) {
        let id = t.id
        let pid = t.pid ?? 0
        let bid = t.app?.bundleIdentifier
        moveOut([t])
        guard movedOut[id] != nil else { return }
        mediaState.drmOut[id] = DRMOutWatch(pid: pid, bundleID: bid, rescuedAt: CACurrentMediaTime())
        if auto {
            showToast("Moved protected video to your desktop", action: "Bring Back") { [weak self] in
                self?.bringBack([id])
            }
        }
    }

    /// Watches DRM-rescued desktop windows and offers a 1-click "Bring Back" [Return] toast as soon as playback
    /// pauses or finishes and Chukki's canvas is in sight. Uses CoreAudio only while out of sight (0 AX IPCs while
    /// watching on desktop) and a lightweight single-attribute title check at 3-5 s cadence when in sight.
    func watchProtectedDesktopReturn() {
        guard !mediaState.drmOut.isEmpty else { return }
        let now = CACurrentMediaTime()
        for id in Array(mediaState.drmOut.keys) where movedOut[id] == nil {
            mediaState.drmOut.removeValue(forKey: id)
        }
        guard !mediaState.drmOut.isEmpty else { return }
        let canvasVisible = !isMediaAway && window?.occlusionState.contains(.visible) == true
        let snapshot = mediaState.drmOut.compactMap { id, watch -> (CGWindowID, DRMOutWatch, AXUIElement)? in
            guard !watch.offered, now - watch.rescuedAt > 2.0, let ax = movedOut[id] else { return nil }
            return (id, watch, ax)
        }
        for (id, var watch, _) in snapshot where watch.pendingOffer && canvasVisible && !watch.offered {
            watch.offered = true
            mediaState.drmOut[id] = watch
            showToast("Protected video paused on desktop", action: "Bring Back") { [weak self] in
                self?.bringBack([id])
            }
            return
        }
        let interval = canvasVisible ? 3.0 : 4.0
        let toCheck = snapshot.filter { _, watch, _ in
            guard !watch.pendingOffer else { return false }
            // Check immediately on returning to sight so a paused desktop video gets its toast without delay.
            if canvasVisible && watch.lastAwayCheck { return true }
            return now - watch.lastCheckAt >= interval
        }
        let key = ObjectIdentifier(self)
        guard !toCheck.isEmpty, !Tile.quitting, Self.drmWatchBusy.insert(key).inserted else { return }
        for (id, var watch, _) in toCheck {
            watch.lastCheckAt = now
            watch.lastAwayCheck = !canvasVisible
            mediaState.drmOut[id] = watch
        }
        let prefixes = BrowserRegistry.shared.audioBundlePrefixes(
            for: Set(toCheck.compactMap { $0.1.bundleID }).union(BrowserRegistry.shared.enabledBundleIDs))
        mediaQueue.async { [weak self] in
            let audio = chromeAudioState(prefixes)
            var silentIDs: Set<CGWindowID> = []
            for (id, watch, ax) in toCheck {
                let pidPlaying =
                    (watch.pid > 1 && audio.outputPIDs.contains(watch.pid))
                    || BrowserRegistry.shared.matchesAudioOutput(
                        tileBundleID: watch.bundleID, outputBundles: audio.outputBundles)
                if !pidPlaying {
                    silentIDs.insert(id)
                    continue
                }
                // Out of sight: CoreAudio output alone confirms playback with zero AX IPCs to Chrome.
                guard canvasVisible else { continue }
                let title = axString(ax, kAXTitleAttribute) ?? ""
                let windowAudible: Bool
                if BrowserRegistry.shared.marksAudioInTitle(for: watch.bundleID) {
                    windowAudible = soundSaid(title: title, tabs: []) != nil || axWindows(watch.pid).count <= 1
                } else {
                    windowAudible =
                        soundSaid(title: title, tabs: []) != nil
                        || chromeWindowAudio(ax, title: title).audible
                        || axWindows(watch.pid).count <= 1
                }
                if !windowAudible { silentIDs.insert(id) }
            }
            DispatchQueue.main.async {
                Self.drmWatchBusy.remove(key)
                guard let self, !Tile.quitting else { return }
                let ts = CACurrentMediaTime()
                let vis = !self.isMediaAway && self.window?.occlusionState.contains(.visible) == true
                for (id, _, _) in toCheck {
                    guard var cur = self.mediaState.drmOut[id], self.movedOut[id] != nil, !cur.offered else { continue }
                    if silentIDs.contains(id) {
                        let since = cur.quietSince ?? ts
                        cur.quietSince = since
                        if ts - since >= 1.5 {
                            cur.pendingOffer = true
                            if vis {
                                cur.offered = true
                                self.mediaState.drmOut[id] = cur
                                self.showToast("Protected video paused on desktop", action: "Bring Back") {
                                    [weak self] in self?.bringBack([id])
                                }
                                continue
                            }
                        }
                    } else {
                        cur.quietSince = nil
                    }
                    self.mediaState.drmOut[id] = cur
                }
            }
        }
    }
}
