// FocusHandoff: connected focus handoffs when an external link, cross-browser hop, Dock/Cmd-Tab switch,
// same-browser window change, native PiP "Back to tab", or OAuth popup return targets a Chukki tile.
// Decisions are computed by a pure function (`decideFocusHandoff`) so offscreen tests cover every positive
// and negative guard without needing live screens or real browser windows.
import AppKit

enum HandoffReason: String, Equatable {
    case externalActivation
    case externalNewWindow
    case crossAppHop
    case sameBrowserFocus
    case pipBackToTab
    case oauthPopupReturn
}

enum HandoffDecision: Equatable {
    case ignore(String)
    case bringCanvasAndJump(CGWindowID)
    case jumpNow(CGWindowID)
    case wakeMinimizedThenJump(CGWindowID)
    case focusConcealedOnly(CGWindowID)
}

/// Pure input snapshot for `decideFocusHandoff(_:)`.
struct HandoffContext {
    var now: Double
    var reason: HandoffReason
    var targetID: CGWindowID
    var focusID: CGWindowID?
    var targetMovedOut: Bool = false
    var targetInView: Bool = false
    var targetMinimized: Bool = false
    var targetConcealed: Bool = false
    var targetHeld: Bool = false
    var frontPIDMatchesTarget: Bool = true
    var awayFromYou: Bool = false
    var userChangedApp: Bool = true
    var prevFrontBundleID: String? = nil
    var escapeDismissed: Bool = false
    var isSelfFocusEcho: Bool = false
    var raisingCount: Int = 0
    var pipCloseSuppressed: Bool = false
    var pipBackToTabActive: Bool = false
    var tileCloseSuppressed: Bool = false
    var oauthPopupJustClosed: Bool = false
    var recentlyHandedOff: Bool = false
    var systemBlocked: Bool = false
    var displayGateQuiet: Bool = true
    var interactionBlocked: Bool = false
}

/// Recognizes floating launchers and system panels whose Escape dismissal must never jump the camera.
func isLauncherOrSystemPanel(bundleID: String?) -> Bool {
    guard let bid = bundleID?.lowercased(), !bid.isEmpty else { return false }
    if bid == "com.apple.spotlight"
        || bid == "com.apple.launchpad.launcher"
        || bid == "com.apple.controlcenter"
        || bid == "com.raycast.macos"
        || bid == "com.runningwithcrayons.alfred"
        || bid == "com.tinycast.app"
    {
        return true
    }
    return bid.contains("raycast") || bid.contains("alfred") || bid.contains("tinycast")
        || bid.contains("spotlight")
}

/// Pure decision function for external and cross-tile focus handoffs.
/// Every negative guard returns `.ignore(why)` so background events never trigger false camera jumps.
func decideFocusHandoff(_ ctx: HandoffContext) -> HandoffDecision {
    guard ctx.targetID != 0 else { return .ignore("no target") }
    if ctx.targetMovedOut { return .ignore("moved out") }
    if !ctx.frontPIDMatchesTarget && ctx.reason != .pipBackToTab { return .ignore("not frontmost") }
    if ctx.isSelfFocusEcho || ctx.raisingCount > 0 { return .ignore("self focus echo") }
    if ctx.pipCloseSuppressed && ctx.reason != .pipBackToTab { return .ignore("pip close") }
    if ctx.tileCloseSuppressed && ctx.reason != .pipBackToTab { return .ignore("tile close") }
    if ctx.recentlyHandedOff { return .ignore("cooldown") }
    if ctx.systemBlocked || !ctx.displayGateQuiet { return .ignore("system transition") }
    if ctx.interactionBlocked { return .ignore("active interaction") }

    // Unsolicited background browser activation while Chukki is away stays put unless returning from an OAuth popup
    // or native PiP "Back to tab".
    if ctx.awayFromYou && ctx.reason == .externalActivation && !ctx.userChangedApp && !ctx.oauthPopupJustClosed
        && !ctx.pipBackToTabActive
    {
        return .ignore("unsolicited away activation")
    }

    // Dismissing Spotlight/Raycast/Alfred/Tinycast with Escape focuses the previously active tile; never jump.
    if !ctx.awayFromYou && ctx.targetID == ctx.focusID && !ctx.pipBackToTabActive {
        let cameFromLauncher = isLauncherOrSystemPanel(bundleID: ctx.prevFrontBundleID)
        let cameFromExternal =
            ctx.prevFrontBundleID != nil && ctx.prevFrontBundleID != Bundle.main.bundleIdentifier
        if ctx.escapeDismissed || cameFromLauncher || !cameFromExternal || !ctx.userChangedApp || ctx.targetInView {
            return .ignore("same focus or launcher dismiss")
        }
    }

    // Concealed tiles glide camera only, staying frosted with keys on the canvas.
    if ctx.targetConcealed {
        return ctx.awayFromYou ? .bringCanvasAndJump(ctx.targetID) : .focusConcealedOnly(ctx.targetID)
    }

    if ctx.awayFromYou {
        return .bringCanvasAndJump(ctx.targetID)
    }
    if ctx.targetMinimized {
        return .wakeMinimizedThenJump(ctx.targetID)
    }
    return .jumpNow(ctx.targetID)
}

/// Tracks self-initiated raises, close suppressions, PiP button intent, OAuth popup closes, and dedup cooldowns.
struct SelfFocusSuppressor {
    private var selfMarks: [(pid: pid_t?, tileID: CGWindowID, until: Double)] = []
    private(set) var suppressPipCloseUntil: Double = 0
    private(set) var suppressTileCloseUntil: Double = 0
    private(set) var oauthPopupClosedAt: Double = 0
    private(set) var pipBackToTabIntent: (sourceID: CGWindowID?, until: Double)?
    private(set) var lastHandoff: (id: CGWindowID, at: Double)?

    mutating func mark(pid: pid_t?, tileID: CGWindowID, duration: Double = 0.85, now: Double = CACurrentMediaTime()) {
        let until = now + duration
        selfMarks.removeAll { $0.until <= now }
        selfMarks.append((pid: pid, tileID: tileID, until: until))
    }

    func isSelfEcho(pid: pid_t?, tileID: CGWindowID, now: Double = CACurrentMediaTime()) -> Bool {
        selfMarks.contains { m in
            m.until > now && (m.tileID == tileID || (m.tileID == 0 && pid != nil && m.pid == pid))
        }
    }

    mutating func markPipClose(duration: Double = 0.8, now: Double = CACurrentMediaTime()) {
        suppressPipCloseUntil = max(suppressPipCloseUntil, now + duration)
        pipBackToTabIntent = nil
    }

    mutating func markPipBackToTab(sourceID: CGWindowID?, duration: Double = 1.5, now: Double = CACurrentMediaTime()) {
        pipBackToTabIntent = (sourceID: sourceID, until: now + duration)
    }

    mutating func consumePipBackToTab(now: Double = CACurrentMediaTime()) -> CGWindowID?? {
        guard let intent = pipBackToTabIntent else { return nil }
        pipBackToTabIntent = nil
        return intent.until > now ? .some(intent.sourceID) : nil
    }

    func isPipBackToTabActive(now: Double = CACurrentMediaTime()) -> Bool {
        pipBackToTabIntent.map { $0.until > now } ?? false
    }

    func isPipCloseSuppressed(now: Double = CACurrentMediaTime()) -> Bool {
        now < suppressPipCloseUntil
    }

    mutating func markTileClose(duration: Double = 0.35, now: Double = CACurrentMediaTime()) {
        suppressTileCloseUntil = max(suppressTileCloseUntil, now + duration)
    }

    func isTileCloseSuppressed(now: Double = CACurrentMediaTime()) -> Bool {
        now < suppressTileCloseUntil
    }

    mutating func markOAuthPopupClosed(now: Double = CACurrentMediaTime()) {
        oauthPopupClosedAt = now
    }

    func isOAuthPopupJustClosed(window: Double = 1.5, now: Double = CACurrentMediaTime()) -> Bool {
        oauthPopupClosedAt > 0 && now - oauthPopupClosedAt < window
    }

    mutating func markHandoff(tileID: CGWindowID, now: Double = CACurrentMediaTime()) {
        lastHandoff = (id: tileID, at: now)
    }

    func isInCooldown(tileID: CGWindowID, cooldown: Double = 0.35, now: Double = CACurrentMediaTime()) -> Bool {
        guard let last = lastHandoff else { return false }
        return last.id == tileID && now - last.at < cooldown
    }
}

/// Deferred handoff armed when Chukki is returning from another Space or hidden state.
struct PendingHandoff: Equatable {
    static let ttl: Double = 2.5
    let tileID: CGWindowID
    let pid: pid_t?
    let reason: HandoffReason
    let at: Double

    func isExpired(now: Double = CACurrentMediaTime()) -> Bool {
        now - at > Self.ttl
    }
}

/// Deferred handoff waiting for a minimized target tile to reach the virtual stage.
struct PendingStageHandoff: Equatable {
    static let ttl: Double = 4.0
    let tileID: CGWindowID
    let reason: HandoffReason
    let at: Double

    func isExpired(now: Double = CACurrentMediaTime()) -> Bool {
        now - at > Self.ttl
    }
}

extension CanvasView {
    /// Builds the pure guard context for a candidate focus handoff.
    func handoffContext(
        for targetID: CGWindowID,
        targetPID: pid_t?,
        reason: HandoffReason,
        awayFromYou: Bool,
        userChangedApp: Bool,
        now: Double = CACurrentMediaTime(),
        exemptSpaceChange: Bool = false,
        prevFrontBundleIDOverride: String? = nil
    ) -> HandoffContext {
        let target = tiles[targetID]
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let delegate = NSApp.delegate as? AppDelegate
        let sysBlocked =
            systemAsleep || sessionInactive || isLockedOrSaver || lidAway || launching
            || now - fingersAt < 1.5 || NSEvent.modifierFlags.contains(.control)
            || (!exemptSpaceChange && now - Tile.lastSpaceChangeAt < 0.35)
            || (wokeAt > 0 && now - wokeAt < 3.0)
        let uiBlocked =
            modal != nil || renaming != nil || newWindowPopover != nil || drag != nil || resizing != nil
            || Self.hasPendingTearOffs
            || CGEventSource.buttonState(.hidSystemState, button: .left)
        let inView = target.map { (fly?.to ?? cam).near(tileView($0)) } ?? false
        return HandoffContext(
            now: now,
            reason: reason,
            targetID: targetID,
            focusID: focus?.id,
            targetMovedOut: movedOut[targetID] != nil || (target == nil && reason != .externalNewWindow),
            targetInView: inView,
            targetMinimized: target?.paused == .minimized,
            targetConcealed: target?.paused == .concealed,
            targetHeld: target.map { held($0) } ?? false,
            frontPIDMatchesTarget: targetPID == nil || frontPID == targetPID,
            awayFromYou: awayFromYou,
            userChangedApp: userChangedApp,
            prevFrontBundleID: prevFrontBundleIDOverride ?? delegate?.prevFrontBundleID,
            escapeDismissed: lastEscapeAt > 0 && now - lastEscapeAt < 1.0,
            isSelfFocusEcho: focusSuppressor.isSelfEcho(pid: targetPID, tileID: targetID, now: now),
            raisingCount: raising,
            pipCloseSuppressed: focusSuppressor.isPipCloseSuppressed(now: now),
            pipBackToTabActive: focusSuppressor.isPipBackToTabActive(now: now),
            tileCloseSuppressed: focusSuppressor.isTileCloseSuppressed(now: now),
            oauthPopupJustClosed: focusSuppressor.isOAuthPopupJustClosed(now: now),
            recentlyHandedOff: focusSuppressor.isInCooldown(tileID: targetID, now: now),
            systemBlocked: sysBlocked,
            displayGateQuiet: DisplayGate.isQuiet(),
            interactionBlocked: uiBlocked)
    }

    /// Handles `kAXFocusedWindowChangedNotification` and `kAXMainWindowChangedNotification` with 35 ms coalescing.
    /// Zero AX IPC for known tiles (matches via `CFEqual`); falls back to `axWindowID` off-main.
    func browserWindowFocused(_ e: AXUIElement, notification: String) {
        guard !Tile.quitting else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success, pid > 0 else { return }
        let hitTile = tiles.values.first { $0.ax.map { CFEqual($0, e) } == true }
        let enqueue = { [weak self] (id: CGWindowID) in
            guard let self, !Tile.quitting, id != 0 else { return }
            self.focusCoalesceWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !Tile.quitting else { return }
                self.focusCoalesceWork = nil
                guard self.tiles[id] != nil else { return }
                let now = CACurrentMediaTime()
                let isAway = (NSApp.delegate as? AppDelegate)?.awayFromYou ?? false
                let reason: HandoffReason =
                    self.focusSuppressor.isPipBackToTabActive(now: now) ? .pipBackToTab : .sameBrowserFocus
                let ctx = self.handoffContext(
                    for: id, targetPID: pid, reason: reason, awayFromYou: isAway,
                    userChangedApp: self.lastHand.changedApp(now, clickWindow: 1.5), now: now)
                let decision = decideFocusHandoff(ctx)
                self.applyHandoffDecision(decision, pid: pid, reason: reason, now: now)
            }
            self.focusCoalesceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: work)
        }
        if let hitTile {
            DispatchQueue.main.async { enqueue(hitTile.id) }
        } else {
            axQueue.async {
                guard let id = axWindowID(e) else { return }
                DispatchQueue.main.async { enqueue(id) }
            }
        }
    }

    /// Handles browser/PWA activation while Chukki is visible (cross-tile hops, Dock/Cmd-Tab, web notifications).
    func handleInSightBrowserActivation(_ app: NSRunningApplication, prevBundleID: String? = nil) {
        let pid = app.processIdentifier
        let tilesForPid = tiles.values.filter { $0.pid == pid && !$0.closing }
        guard !tilesForPid.isEmpty else { return }
        let now = CACurrentMediaTime()
        let capturedPrevBid = prevBundleID ?? (NSApp.delegate as? AppDelegate)?.prevFrontBundleID
        let userMoved =
            lastHand.changedApp(now, clickWindow: 1.5)
            || LastHand.told().changedApp(now, clickWindow: 1.8, keyWindow: 1.8)
        axQueue.async { [weak self] in
            let focusedID = chromeFocused(pid)
            DispatchQueue.main.async {
                guard let self, !Tile.quitting else { return }
                let resolvedID =
                    focusedID ?? (tilesForPid.count == 1 ? tilesForPid[0].id : nil)
                guard let targetID = resolvedID, let target = self.tiles[targetID] else {
                    self.resumeTile()
                    return
                }
                if let awayTile = self.away, awayTile === target {
                    self.resumeTile()
                    return
                }
                if self.inside === target { return }
                let reason: HandoffReason =
                    self.focusSuppressor.isPipBackToTabActive(now: now)
                    ? .pipBackToTab
                    : (self.inside != nil ? .crossAppHop : .externalActivation)
                let ctx = self.handoffContext(
                    for: targetID, targetPID: pid, reason: reason, awayFromYou: false,
                    userChangedApp: userMoved, now: now, prevFrontBundleIDOverride: capturedPrevBid)
                let decision = decideFocusHandoff(ctx)
                if case .ignore = decision {
                    if self.away === target { self.resumeTile() }
                    return
                }
                self.applyHandoffDecision(decision, pid: pid, reason: reason, now: now)
            }
        }
    }

    /// Arms a pending handoff when a browser or PWA activates while Chukki is hidden, minimized, or on another Space.
    func handleAwayBrowserActivation(pid: pid_t, focusedID: CGWindowID?, seen: Bool, sure: Bool) {
        let now = CACurrentMediaTime()
        let tile = focusedID.flatMap { tiles[$0] }
        let targetID: CGWindowID? =
            tile?.id
            ?? (focusedID.flatMap { Self.isAutoStaging($0) ? $0 : nil })
            ?? (tiles.values.filter { $0.pid == pid && !$0.closing }.count == 1
                ? tiles.values.first { $0.pid == pid && !$0.closing }?.id : nil)
        let isNewStageWindow =
            focusedID != nil && tile == nil && Self.isAutoStaging(focusedID!)
        guard let targetID else {
            if !seen, tiles.values.contains(where: { $0.pid == pid }) {
                if let d = NSApp.delegate as? AppDelegate {
                    NSApp.unhide(nil)
                    d.window.deminiaturize(nil)
                    if !d.window.isOnActiveSpace { d.back() }
                }
            } else if sure {
                log(
                    "front: a browser by your hand, its window \(focusedID ?? 0) is no tile, it shows \(seen ? "one" : "none") on your screen"
                )
            }
            return
        }
        if let t = tiles[targetID], held(t) { return }
        let reason: HandoffReason =
            focusSuppressor.isOAuthPopupJustClosed(now: now)
            ? .oauthPopupReturn
            : (isNewStageWindow ? .externalNewWindow : .externalActivation)
        let ctx = handoffContext(
            for: targetID, targetPID: pid, reason: reason, awayFromYou: true,
            userChangedApp: lastHand.changedApp(now, clickWindow: 1.5)
                || LastHand.told().changedApp(now, clickWindow: 1.8, keyWindow: 1.8),
            now: now, exemptSpaceChange: true)
        switch decideFocusHandoff(ctx) {
        case .ignore(let why):
            if sure { log("handoff: ignored away activation for \(targetID) (\(why))") }
        case .bringCanvasAndJump(let id), .jumpNow(let id), .wakeMinimizedThenJump(let id),
            .focusConcealedOnly(let id):
            pendingHandoff = PendingHandoff(tileID: id, pid: pid, reason: reason, at: now)
            log("handoff: bringing canvas back for window \(id) (\(reason.rawValue))")
            NSApp.unhide(nil)
            if let d = NSApp.delegate as? AppDelegate {
                d.window.deminiaturize(nil)
                if !d.window.isOnActiveSpace {
                    d.back()
                } else {
                    consumePendingHandoff()
                }
            }
        }
    }

    /// Executes any armed `pendingHandoff` once the canvas is back on the active Space.
    /// Keeps `pendingHandoff` armed while unexpired and waiting for a newly opening tile to finish staging.
    func consumePendingHandoff() {
        guard let p = pendingHandoff else { return }
        let now = CACurrentMediaTime()
        if p.isExpired(now: now) || Tile.quitting {
            pendingHandoff = nil
            return
        }
        guard let target = tiles[p.tileID] else { return }
        pendingHandoff = nil
        guard !target.closing else { return }
        executeHandoff(to: target, reason: p.reason)
    }

    /// Applies a `HandoffDecision` safely across all tile states.
    func applyHandoffDecision(_ decision: HandoffDecision, pid: pid_t?, reason: HandoffReason, now: Double) {
        switch decision {
        case .ignore:
            return
        case .bringCanvasAndJump(let id):
            pendingHandoff = PendingHandoff(tileID: id, pid: pid, reason: reason, at: now)
            NSApp.unhide(nil)
            if let d = NSApp.delegate as? AppDelegate {
                d.window.deminiaturize(nil)
                if !d.window.isOnActiveSpace { d.back() } else { consumePendingHandoff() }
            }
        case .jumpNow(let id):
            guard let t = tiles[id], !t.closing else { return }
            executeHandoff(to: t, reason: reason)
        case .wakeMinimizedThenJump(let id):
            guard let t = tiles[id], !t.closing else { return }
            pendingStageHandoff = PendingStageHandoff(tileID: id, reason: reason, at: now)
            stageIt(t)
        case .focusConcealedOnly(let id):
            guard let t = tiles[id], !t.closing else { return }
            focusSuppressor.markHandoff(tileID: id, now: now)
            if inside !== t { leaveTile(why: "handoff") }
            glide(to: tileView(t))
            keysHome(t)
        }
    }

    /// State-safe execution of a focus handoff: exits `PageFull`, preserves `.concealed` privacy, wakes `.minimized`
    /// and `.stale` (unless `Tile.held`), clears `.shared`, pops buried stacks, and updates Focus/Split cleanly.
    func executeHandoff(to target: Tile, reason: HandoffReason) {
        guard tiles[target.id] === target, !target.closing else { return }
        let now = CACurrentMediaTime()
        if focusSuppressor.isInCooldown(tileID: target.id, now: now) { return }
        // Defer flights and lid changes until activeSpaceDidChangeNotification lands on the canvas Space.
        if window?.isOnActiveSpace == false || NSApp.isHidden {
            pendingHandoff = PendingHandoff(tileID: target.id, pid: target.pid, reason: reason, at: now)
            return
        }
        // PageFull safety: exit cleanly before jumping so solid(true)/narrowStage are restored.
        if let activePage = page, activePage.id != target.id {
            pendingHandoff = PendingHandoff(tileID: target.id, pid: target.pid, reason: reason, at: now)
            pagesOut(quick: true) { [weak self] _ in
                guard let self, self.page == nil else { return }
                self.consumePendingHandoff()
            }
            return
        }
        if target.paused == .concealed {
            focusSuppressor.markHandoff(tileID: target.id, now: now)
            if inside !== target { leaveTile(why: "handoff") }
            glide(to: tileView(target))
            keysHome(target)
            return
        }
        if target.paused == .minimized || !target.staged {
            pendingStageHandoff = PendingStageHandoff(tileID: target.id, reason: reason, at: now)
            stageIt(target)
            return
        }
        focusSuppressor.markHandoff(tileID: target.id, now: now)
        if target.paused == .stale && !Tile.held {
            target.restreams = 0
            setPaused(target, nil)
        }
        if inside != nil && inside !== target {
            leaveTile(why: "handoff")
        }
        focusSuppressor.mark(pid: target.pid, tileID: target.id, duration: 0.85, now: now)
        if isUnder(target) { bringTop(target) }
        jump(to: target)
        log("handoff: jumped to window \(target.id) (\(reason.rawValue))")
    }

    /// Consumes a `pendingStageHandoff` once a waking tile reaches the virtual stage.
    func consumePendingStageHandoff(for t: Tile) {
        if let psh = pendingStageHandoff, psh.tileID == t.id {
            pendingStageHandoff = nil
            if !psh.isExpired() {
                executeHandoff(to: t, reason: psh.reason)
                return
            }
        }
        if let ph = pendingHandoff, ph.tileID == t.id, window?.isOnActiveSpace == true {
            consumePendingHandoff()
        }
    }

    /// Called when a PiP window closes/is destroyed: distinguishes native "Back to tab" clicks from `×` Close so
    /// closing PiP never triggers a false jump.
    func onPipDestroyed(sourceID: CGWindowID?, pid: pid_t?) {
        let now = CACurrentMediaTime()
        if case .some(let intentSource) = focusSuppressor.consumePipBackToTab(now: now) {
            let targetID = intentSource ?? sourceID
            guard let targetID, let host = tiles[targetID], !host.closing else { return }
            let isAway = (NSApp.delegate as? AppDelegate)?.awayFromYou ?? false
            let ctx = handoffContext(
                for: targetID, targetPID: host.pid ?? pid, reason: .pipBackToTab,
                awayFromYou: isAway, userChangedApp: true, now: now)
            applyHandoffDecision(decideFocusHandoff(ctx), pid: host.pid ?? pid, reason: .pipBackToTab, now: now)
        } else {
            focusSuppressor.markPipClose(duration: 0.8, now: now)
        }
    }

    /// Classifies a click over a floating native PiP window off-main via AX hit-testing to distinguish "Back to tab"
    /// from close/mute controls.
    func classifyPipClickIntent(at screenPoint: CGPoint, sourceID: CGWindowID?) {
        let pipAX = pip?.ax
        let known = knownPipAX.values.map(\.0)
        guard pipAX != nil || !known.isEmpty else { return }
        axQueue.async { [weak self] in
            var el: AXUIElement?
            let sys = AXUIElementCreateSystemWide()
            guard AXUIElementCopyElementAtPosition(sys, Float(screenPoint.x), Float(screenPoint.y), &el) == .success,
                let el
            else { return }
            let vals = axValues(el, [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute])
            let labels = vals.compactMap { $0 as? String }
            let isBack = labels.contains { isPipBackToTabLabel($0) }
            let isClose = labels.contains {
                let s = $0.lowercased()
                return s.contains("close") || s.contains("dismiss")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if isBack {
                    self.focusSuppressor.markPipBackToTab(sourceID: sourceID)
                } else if isClose {
                    self.focusSuppressor.markPipClose(duration: 0.8)
                }
            }
        }
    }
}
