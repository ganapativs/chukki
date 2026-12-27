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

/// Recognizes AX window subroles used by Chromium Document PiP (Google Meet), Safari floating PiP panels, and Firefox PiP.
func isFloatingPipSubrole(_ subrole: String?) -> Bool {
    guard let subrole else { return false }
    return subrole == kAXStandardWindowSubrole as String
        || subrole == kAXFloatingWindowSubrole as String
        || subrole == kAXDialogSubrole as String
        || subrole == kAXSystemFloatingWindowSubrole as String
}

/// True when `layer` is in the floating PiP window-level range across Chromium, Safari, and Firefox (excluding menus 101 unless titled PiP).
func isFloatingPipLayer(_ layer: Int, title: String?) -> Bool {
    if layer == 101 { return isPipTitle(title) }
    return (1...1001).contains(layer)
}

/// True when a click at `p` lands on the PiP window `id` or one of its own browser child popups/menus, ignoring Chukki's floors and lids.
private func pipTop(_ p: CGPoint, pid: pid_t?, id: CGWindowID) -> Bool {
    let me = getpid()
    guard
        let hit = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []).first(where: {
            let owner = $0[kCGWindowOwnerPID as String] as? pid_t
            let layer = $0[kCGWindowLayer as String] as? Int ?? -1
            return owner != me
                && ($0[kCGWindowOwnerName as String] as? String) != "Window Server"
                && (0..<Int(CGWindowLevelForKey(.cursorWindow))).contains(layer)
                && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0
                && wsFrame($0)?.contains(p) == true
        })
    else { return false }
    if (hit[kCGWindowNumber as String] as? CGWindowID) == id { return true }
    if let pid, pid > 0, (hit[kCGWindowOwnerPID as String] as? pid_t) == pid { return true }
    return false
}

/// True when `frame` is within floating PiP dimensions across Chromium, Safari, and Firefox.
func isFloatingPipFrame(_ frame: CGRect) -> Bool {
    frame.width >= 160 && frame.height >= 90 && frame.width <= 1100 && frame.height <= 900
}

private let pipHostCacheLock = NSLock()
private var pipHostCache: [pid_t: (launch: Date?, bundleID: String?, exe: String?, headless: Bool)] = [:]

/// The running browsers that have a window of a small player's size and level now. Any thread but the main one. The
/// window list costs one call and no permission, so the slow questions are asked only when it names a window.
func pipHosts() -> Set<pid_t> {
    let list =
        (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    let owners = Set(list.compactMap { pipOwner($0) })
    guard !owners.isEmpty else { return [] }
    var matched = Set<pid_t>()
    for pid in owners {
        let app = NSRunningApplication(processIdentifier: pid)
        let launch = app?.launchDate
        pipHostCacheLock.lock()
        let cached = pipHostCache[pid]
        pipHostCacheLock.unlock()
        if let cached, cached.launch == launch {
            if !cached.headless, isChromium(cached.bundleID, exe: cached.exe) { matched.insert(pid) }
            continue
        }
        guard let app else { continue }
        let bid = app.bundleIdentifier
        let exe = app.executableURL?.lastPathComponent
        let headless = startedHeadless(pid)
        pipHostCacheLock.lock()
        if pipHostCache.count > 64 { pipHostCache = pipHostCache.filter { owners.contains($0.key) } }
        pipHostCache[pid] = (launch, bid, exe, headless)
        pipHostCacheLock.unlock()
        if !headless, isChromium(bid, exe: exe) { matched.insert(pid) }
    }
    return matched
}
/// The app of a window that can be a small player by its size and level alone. Layer-101 menus are excluded unless
/// titled as Picture-in-Picture so open menus do not trigger ScreenCaptureKit scans.
func pipOwner(_ w: [String: Any]) -> pid_t? {
    guard let layer = w[kCGWindowLayer as String] as? Int,
        isFloatingPipLayer(layer, title: w[kCGWindowName as String] as? String), let r = wsFrame(w),
        isFloatingPipFrame(r)
    else { return nil }
    return w[kCGWindowOwnerPID as String] as? pid_t
}

/// True when `frame` lies on a hidden stage display (checked consistently by midpoint with origin fallback).
func isPipOnStage(_ frame: CGRect, stage: Area) -> Bool {
    stage.contains(CGPoint(x: frame.midX, y: frame.midY)) || stage.contains(frame.origin)
}

/// Unified floating PiP classifier shared between discovery and teardown so a window accepted by one pass
/// is never immediately torn down by the next refresh pass.
func isFloatingPipCandidate(
    layer: Int, frame: CGRect, subrole: String?, title: String?, intersectsNormalWindow: Bool
) -> Bool {
    guard isFloatingPipFrame(frame), isFloatingPipLayer(layer, title: title) else { return false }
    guard isFloatingPipSubrole(subrole) || isPipTitle(title) else { return false }
    if (subrole == kAXDialogSubrole as String || subrole == kAXFloatingWindowSubrole as String),
        !isPipTitle(title), intersectsNormalWindow
    {
        return false
    }
    return true
}

/// True when a floating PiP candidate should be adopted into the canvas MiniPlayer rather than left to
/// float natively on the desktop Space.
func shouldAdoptPipWindow(
    onStage: Bool, isOnScreen: Bool, seen: Bool, inFullScreen: Bool, title: String?, alreadyTriedDesktop: Bool
) -> Bool {
    guard seen else { return false }
    if onStage {
        return shouldKeepPipOnStage(seen: seen, inFullScreen: inFullScreen, title: title) || alreadyTriedDesktop
    }
    return !isOnScreen
}

/// Keeps untitled / Document PiP windows (e.g. Google Meet) on the hidden stage while Chukki is
/// full-screen so moving them onto the desktop Space cannot trigger a Space switch. Native video PiP
/// windows ("Picture-in-Picture" / "Picture in Picture", canJoinAllSpaces) float natively above
/// full-screen Chukki with live hardware video, seek, hover, and resize at zero capture cost.
func shouldKeepPipOnStage(seen: Bool, inFullScreen: Bool, title: String?) -> Bool {
    seen && inFullScreen && !isPipTitle(title)
}

func pipWindowFrame(_ id: CGWindowID) -> CGRect? {
    (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first.flatMap(wsFrame)
}

extension CanvasView {
    private func detachPipObserver(for tile: Tile) {
        guard let ax = tile.ax, let pid = tile.pid, let o = watchers[pid] else { return }
        axQueue.async { AXObserverRemoveNotification(o, ax, kAXUIElementDestroyedNotification as CFString) }
    }

    /// Each look at the windows (refresh), main thread: the small windows that show nowhere while you look at
    /// the canvas.
    func pipLook(_ found: [(w: SCWindow, e: AXUIElement)]) {
        if let p = pip, !found.contains(where: { $0.w.windowID == p.id }) {
            leavePip()
            detachPipObserver(for: p)
            p.stop()
            miniClosed.remove(p.id)
            pip = nil
            pipAt = nil
            pipStageFrame = nil
            mediaState.pipProbeGen &+= 1
            settled = false
            wake()
            log("pip: window \(p.id) is gone from the canvas")
        }
        guard let f = found.max(by: { $0.w.windowID < $1.w.windowID }), !places.isEmpty else { return }
        if let p = pip, p.id == f.w.windowID {
            knownPipAX[p.id] = (f.e, CACurrentMediaTime())
            pipsOut[p.id] = nil
            p.window = f.w
            var ep: pid_t = 0
            if let pid = f.w.owningApplication?.processID {
                p.ownerPid = pid
            } else if AXUIElementGetPid(f.e, &ep) == .success, ep > 0 {
                p.ownerPid = ep
            }
            pipStageFrame = f.w.frame
            let onStage = isPipOnStage(f.w.frame, stage: stageBounds)
            p.pipOnly = true
            p.region = onStage ? f.w.frame : nil
            p.staged = onStage
            let sizeChanged = p.size != f.w.frame.size
            if sizeChanged || p.part != p.shown {
                p.size = f.w.frame.size
                if !outOfSight, !miniClosed.contains(p.id), mini?.tile === p {
                    p.setLOD(LOD(res: miniLOD(p).res, fps: min(effectiveMaxHz, 60)), fresh: p.part != p.shown)
                    settled = false
                    wake()
                }
            }
            if pipInside { syncPipHand() }
            return
        }
        leavePip()
        if let prev = pip {
            detachPipObserver(for: prev)
            prev.stop()
        }
        let t = Tile(id: f.w.windowID, window: f.w, size: f.w.frame.size, origin: .zero)
        t.ax = f.e
        var axPid: pid_t = 0
        let resolvedPid =
            f.w.owningApplication?.processID
            ?? (AXUIElementGetPid(f.e, &axPid) == .success && axPid > 0 ? axPid : nil)
        if let resolvedPid {
            t.ownerPid = resolvedPid
            if let app = NSRunningApplication(processIdentifier: resolvedPid) {
                t.appName = app.localizedName
                t.appIcon = app.icon
            }
        }
        t.pipOnly = true
        let initialOnStage = isPipOnStage(f.w.frame, stage: stageBounds)
        t.region = initialOnStage ? f.w.frame : nil
        t.staged = initialOnStage
        knownPipAX[t.id] = (f.e, CACurrentMediaTime())
        pipsOut[t.id] = nil
        pip = t
        pipAt = nil
        pipStageFrame = f.w.frame
        mediaState.pipProbeGen &+= 1
        parkPip()
        if let pid = resolvedPid, let o = watchers[pid] {
            let me = Unmanaged.passUnretained(self).toOpaque()
            axQueue.async { AXObserverAddNotification(o, f.e, kAXUIElementDestroyedNotification as CFString, me) }
        }  // its picture goes the moment it closes
        settled = false
        wake()
        log("pip: window \(t.id) \(Int(t.size.width))x\(Int(t.size.height)) shown on the canvas")
    }
    /// At rest (updateMini): out of the place you work in.
    func parkPip() {
        guard !places.isEmpty, let t = pip, let e = t.ax,
            let p = pipSpot(t.size, places: places, busy: (inside ?? focus).map { $0.slot % places.count }), p != pipAt
        else { return }
        pipAt = p
        let target = CGRect(origin: p, size: t.size)
        pipStageFrame = target
        t.pipOnly = true
        t.region = target
        t.staged = isPipOnStage(target, stage: stageBounds)
        // their pictures leave it out (Tile.others)
        for x in tiles.values where places[x.slot % places.count].contains(p) { x.newcomer = true }
        streamsCheckDue = true
        axQueue.async { [weak self, weak t] in
            axSet(e, at: p)
            // Schedule post-move read asynchronously so axQueue never blocks other AX operations for 80 ms.
            axQueue.asyncAfter(deadline: .now() + 0.08) {
                guard let t else { return }
                let landed = pipWindowFrame(t.id) ?? axFrame(e) ?? target
                DispatchQueue.main.async {
                    guard let self, !Tile.quitting, self.pip === t else { return }
                    self.pipStageFrame = landed
                    t.size = landed.size
                    let onStage = isPipOnStage(landed, stage: self.stageBounds)
                    t.region = onStage ? landed : nil
                    t.staged = onStage
                    if !self.outOfSight, !self.miniClosed.contains(t.id), self.mini?.tile === t {
                        t.setLOD(
                            LOD(res: self.miniLOD(t).res, fps: min(self.effectiveMaxHz, 60)), fresh: t.part != t.shown)
                    }
                    self.settled = false
                    self.wake()
                }
            }
        }
    }
    /// Keeps Hand's 120 FPS cursor passthrough aligned whenever MiniPlayer or the parked PiP stage frame resizes or moves.
    func syncPipHand(in m: MiniPlayer? = nil) {
        guard pipInside, let targetMini = m ?? mini, targetMini.tile === pip,
            let pf = pipStageFrame, pf.width > 10, pf.height > 10,
            stageBounds.contains(CGPoint(x: pf.midX, y: pf.midY))
        else { return }
        let vf = targetMini.pipPictureFrame(in: self)
        guard vf.width > 10, vf.height > 10 else { return }
        let stage = stageBounds.at(CGPoint(x: pf.midX, y: pf.midY)) ?? pf
        hand?.aim(HandMap(r: pf, v: vf, b: bounds, k: vf.width / pf.width, whole: false, stage: stage))
    }

    /// Discovers floating PiP windows (Chromium Document PiP with AXFloatingWindow/AXDialog, Firefox PiP at elevated
    /// window levels, or Safari PiP panels behind full-screen Chukki) that a standard-window-only pass would miss.
    func discoverFloatingPipIfNeeded() {
        guard pip == nil, !places.isEmpty, !Tile.quitting, !outOfSight else {
            if pip != nil { mediaState.pipProbeBackoff = 1.5 }
            return
        }
        let now = CACurrentMediaTime()
        let activeCallOrMedia = mediaOn || tiles.values.contains { $0.media != .quiet }
        guard activeCallOrMedia else {
            mediaState.pipProbeBackoff = 1.5
            return
        }
        guard !mediaState.pipProbing, now - mediaState.pipProbeAt > mediaState.pipProbeBackoff else { return }
        let seen = window?.occlusionState.contains(.visible) == true
        let inFullScreen = window?.styleMask.contains(.fullScreen) == true
        let stageNow = stageBounds
        let savedPipAX = pipsOut.mapValues(\.e).merging(knownPipAX.mapValues(\.e)) { a, _ in a }
        guard seen, !stageNow.isEmpty else { return }
        mediaState.pipProbing = true
        mediaState.pipProbeAt = now
        mediaState.pipProbeGen &+= 1
        let probeGen = mediaState.pipProbeGen
        // Off the main thread: each app's executableURL is cached by PID so LaunchServices is not queried every pass.
        // ScreenCaptureKit is asked only when the window list has a likely window.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pids = pipHosts()
            guard !pids.isEmpty else {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.mediaState.pipProbing = false
                    self.mediaState.pipProbeBackoff = 1.5
                }
                return
            }
            self?.findPip(
                pids, gen: probeGen, stage: stageNow, seen: seen, inFullScreen: inFullScreen,
                savedPipAX: savedPipAX)
        }
    }

    private func findPip(
        _ pids: Set<pid_t>, gen probeGen: UInt64, stage stageNow: Area, seen: Bool, inFullScreen: Bool,
        savedPipAX: [CGWindowID: AXUIElement]
    ) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, _ in
            guard let self else { return }
            let candidates = (content?.windows ?? []).filter { w in
                guard let pid = w.owningApplication?.processID, pids.contains(pid),
                    isFloatingPipFrame(w.frame)
                else { return false }
                let onStage = isPipOnStage(w.frame, stage: stageNow)
                let behindDesktop = !w.isOnScreen && !onStage
                return (onStage || behindDesktop) && isFloatingPipLayer(w.windowLayer, title: w.title)
            }
            guard !candidates.isEmpty else {
                DispatchQueue.main.async {
                    self.mediaState.pipProbing = false
                    self.mediaState.pipProbeBackoff = min(10.0, max(5.0, self.mediaState.pipProbeBackoff * 2))
                }
                return
            }
            let normalByPID = Dictionary(
                grouping: (content?.windows ?? []).filter {
                    $0.windowLayer == 0 && pids.contains($0.owningApplication?.processID ?? -1)
                },
                by: { $0.owningApplication!.processID }
            ).mapValues { $0.map(\.frame) }
            axQueue.async {
                var matched: [(w: SCWindow, e: AXUIElement, onStage: Bool)] = []
                var mapsByPID: [pid_t: [CGWindowID: AXUIElement]] = [:]
                for w in candidates {
                    guard let pid = w.owningApplication?.processID else { continue }
                    let map: [CGWindowID: AXUIElement]
                    if let cached = mapsByPID[pid] {
                        map = cached
                    } else {
                        let built = axMap(pid)
                        mapsByPID[pid] = built
                        map = built
                    }
                    guard let e = map[w.windowID] ?? savedPipAX[w.windowID] ?? cachedOtherDesktopWindow(w.windowID)
                    else {
                        continue
                    }
                    let vals = axValues(e, [kAXSubroleAttribute, kAXTitleAttribute])
                    let subrole = vals[0] as? String
                    let axTitle = (vals[1] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let title = axTitle ?? w.title
                    let intersectsNormal = (normalByPID[pid] ?? []).contains(where: { $0.intersects(w.frame) })
                    guard
                        isFloatingPipCandidate(
                            layer: w.windowLayer, frame: w.frame, subrole: subrole, title: title,
                            intersectsNormalWindow: intersectsNormal)
                    else { continue }
                    let onStage = isPipOnStage(w.frame, stage: stageNow)
                    guard
                        shouldAdoptPipWindow(
                            onStage: onStage, isOnScreen: w.isOnScreen, seen: seen, inFullScreen: inFullScreen,
                            title: title, alreadyTriedDesktop: false)
                    else { continue }
                    matched.append((w, e, onStage))
                }
                DispatchQueue.main.async {
                    self.mediaState.pipProbing = false
                    if matched.isEmpty {
                        self.mediaState.pipProbeBackoff = min(10.0, max(5.0, self.mediaState.pipProbeBackoff * 2))
                        return
                    }
                    self.mediaState.pipProbeBackoff = 1.5
                    guard !Tile.quitting, self.mediaState.pipProbeGen == probeGen, self.pip == nil,
                        !self.places.isEmpty, !self.outOfSight, !matched.isEmpty
                    else { return }
                    // Mirror refresh()'s behind-desktop pipFirst mark only after adoption guards succeed, so once
                    // parkPip() stages this window, the next refresh() keeps it in `pips` instead of looping.
                    for item in matched where !item.onStage { _ = pipFirst(item.w.windowID) }
                    self.pipLook(matched.map { ($0.w, $0.e) })
                }
            }
        }
    }

    /// Hands the live macOS cursor to the real floating PiP window on the hidden display for native 120 fps
    /// hover, CSS tooltips, popups, clicks, and scrolling.
    func enterPip(at viewPoint: CGPoint, in m: MiniPlayer) {
        guard let t = pip, modal == nil, !m.held, !pipBusy, !pipInside,
            !NSEvent.modifierFlags.contains(.option),
            let pf = pipStageFrame ?? pipWindowFrame(t.id), pf.width > 10, pf.height > 10,
            stageBounds.contains(CGPoint(x: pf.midX, y: pf.midY))
        else { return }
        if abs(pf.width - t.size.width) > 1 || abs(pf.height - t.size.height) > 1 {
            t.size = pf.size
        }
        if inside != nil { leaveTile(why: "own window") }
        let vf = m.pipPictureFrame(in: self)
        guard vf.width > 10, vf.height > 10 else { return }
        let u = min(max((viewPoint.x - vf.minX) / vf.width, 0.01), 0.99)
        let v = min(max(1 - (viewPoint.y - vf.minY) / vf.height, 0.01), 0.99)
        let target = CGPoint(x: pf.minX + u * pf.width, y: pf.minY + v * pf.height)
        let stage = stageBounds.at(CGPoint(x: pf.midX, y: pf.midY)) ?? pf
        pipInside = true
        m.setPipBar(true)
        inAt = CACurrentMediaTime()
        handStill = 0
        wake()
        arrow.position = viewPoint
        cursor.isHidden = false
        resetTransparentCursorToArrow()
        if arrow.contents == nil { refreshCursorShape() }
        warp(target)
        if let ax = t.ax {
            let tid = t.id
            axQueue.async {
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                if let live = pipWindowFrame(tid) ?? axFrame(ax), live != pf {
                    DispatchQueue.main.async {
                        guard self.pip === t else { return }
                        self.pipStageFrame = live
                        if abs(live.width - t.size.width) > 1 || abs(live.height - t.size.height) > 1 {
                            t.size = live.size
                            self.settled = false
                        }
                        self.syncPipHand()
                    }
                }
            }
        }
        hand?.aim(HandMap(r: pf, v: vf, b: bounds, k: vf.width / pf.width, whole: false, stage: stage))
        if let w = window {
            let q = w.convertPoint(toScreen: convert(viewPoint, to: nil))
            seenAt = CGPoint(x: q.x, y: mainTop() - q.y)
        }
    }
    /// Returns the live cursor cleanly from the hidden-display PiP window back to the canvas without jumping.
    /// Pass `keepBar: true` when exiting onto the resize perimeter or header bridge so PiP chrome stays visible
    /// briefly (armed with `scheduleHoverOut()` so fast exits onto the canvas never strand chrome open).
    func leavePip(to screenPt: CGPoint? = nil, keepBar: Bool = false) {
        guard pipInside else { return }
        pipInside = false
        if keepBar {
            mini?.scheduleHoverOut()
        } else {
            mini?.setPipBar(false)
        }
        hand?.aim(nil)
        cursor.isHidden = true
        if let back = screenPt {
            if back != .zero {
                warp(back)
                seenAt = back
            }
        } else if seenAt != .zero {
            let cur = CGEvent(source: nil)?.location
            let alreadyOffStage = cur.map { !stageBounds.contains($0) } ?? false
            let chukkiActive = window?.isOnActiveSpace == true && (NSApp.isActive || familyFront)
            if !alreadyOffStage || chukkiActive {
                warp(seenAt)
            }
        }
    }
    func pipSizeMenu(_ m: MiniPlayer) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if pipSourceTile() != nil {
            let go = NSMenuItem(title: Copy.Mini.go, action: #selector(goPipSourceWindow), keyEquivalent: "")
            go.target = self
            go.image = Copy.icon("goVideo")
            menu.addItem(go)
            menu.addItem(.separator())
        }
        for (n, w) in zip([Copy.Mini.small, Copy.Mini.medium, Copy.Mini.large], [280, 400, 560]) {
            let i = NSMenuItem(title: n, action: #selector(miniSizeItem(_:)), keyEquivalent: "")
            i.target = self
            i.tag = w
            i.state = abs(miniWide - CGFloat(w)) < 1 ? .on : .off
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let hide = NSMenuItem(title: Copy.Mini.close, action: #selector(closeVideo), keyEquivalent: "")
        hide.target = self
        hide.image = Copy.icon("closeWindow")
        menu.addItem(hide)
        return menu
    }

    func pipSourceTile() -> Tile? {
        guard let pipPid = pip?.pid else { return nil }
        let same = tiles.values.filter { $0.window != nil && !$0.closing && $0.pid == pipPid }
        return same.first(where: { $0.media == .recording })
            ?? same.first(where: { $0.media == .audio })
            ?? same.max(by: { $0.used < $1.used })
    }

    @objc func goPipSourceWindow() {
        guard let host = pipSourceTile() else { return }
        leavePip()
        leaveTile()
        jump(to: host)
    }

    /// A click at (u, v) of its picture, v from the top: the pointer goes to that point of the real window,
    /// clicks, and is back at once.
    func pipClick(_ u: CGFloat, _ v: CGFloat) {
        guard let t = pip, let e = t.ax, !pipBusy, inside == nil, !pipInside else { return }
        pipBusy = true
        let pid = t.pid
        axQueue.async { [weak self, weak t] in
            AXUIElementPerformAction(e, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue)
            let f = t.flatMap { pipWindowFrame($0.id) } ?? axFrame(e)
            DispatchQueue.main.async {
                guard let self else { return }
                guard let t, !Tile.quitting, self.pip === t, self.inside == nil, !self.pipInside else {
                    self.pipBusy = false
                    return
                }
                let p = f.map { CGPoint(x: $0.minX + u * $0.width, y: $0.minY + v * $0.height) }
                guard let p, self.stageBounds.contains(p), pipTop(p, pid: pid, id: t.id) else {
                    self.pipBusy = false
                    return log("pip: no click, window \(t.id) is not on top at its place")
                }
                let live = CGEvent(source: nil)?.location
                let back = (live.map { !self.stageBounds.contains($0) } == true ? live : nil) ?? seenAt
                func post(_ k: CGEventType) {
                    CGEvent(mouseEventSource: nil, mouseType: k, mouseCursorPosition: p, mouseButton: .left)?.post(
                        tap: .cghidEventTap)
                }
                warp(p)
                post(.mouseMoved)
                post(.leftMouseDown)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    post(.leftMouseUp)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                        if back != .zero {
                            warp(back)
                            seenAt = back
                        }
                        self?.pipBusy = false
                        log("pip: a click went into window \(t.id)")
                    }
                }
            }
        }
    }
}
