// App states: what the canvas says when it cannot show your windows, one way forward each, never a wait without an
// end. appState is a pure function of what the app knows; the canvas asks it once a second. Launch and Stream
// stopped live in Loader.swift.
import AppKit

enum AppState: String, CaseIterable {
    case firstRun = "firstrun"
    case reopen
    case noDisplay = "nodisplay"
    case notInstalled = "notinstalled"
    case noChrome = "nochrome"
    case empty, ok
}
/// screenAtLaunch: Screen Recording was allowed when this run started (a grant later needs a new start). tiles:
/// windows and placeholders, 1 until the first look.
struct AppFacts {
    var screen = true, access = true, screenAtLaunch = true, installed = true, running = true, stageOK = true, tiles = 1
}

func appState(_ f: AppFacts) -> AppState {
    if !f.screen || !f.access { return .firstRun }
    if !f.screenAtLaunch { return .reopen }
    if !f.stageOK { return .noDisplay }
    if !f.installed { return .notInstalled }
    if !f.running { return .noChrome }
    return f.tiles == 0 ? .empty : .ok
}

private var autoTourShownThisRun = false
private var openChromeGen = 0
private var firstRunDismissGen = 0
private let stateCacheLock = NSLock()
private var cachedScreenOK = false
private var cachedAccessOK = false
private var cachedInstalledOK = false
private var stateCacheAt = -99.0
private var stateCacheRefreshing = false
private var appStateDeferredAway = false

func shouldUseCachedAppState(shownState: AppState, isFirstRunModal: Bool, forced: Bool, warm: Bool) -> Bool {
    warm && !forced && !isFirstRunModal && shownState != .firstRun && shownState != .notInstalled
}

#if HOOKS
    func seedAppStateCacheForTest(screen: Bool, access: Bool, installed: Bool) {
        stateCacheLock.lock()
        cachedScreenOK = screen
        cachedAccessOK = access
        cachedInstalledOK = installed
        stateCacheAt = CACurrentMediaTime()
        stateCacheRefreshing = false
        stateCacheLock.unlock()
    }
#endif

extension CanvasView {
    /// True when the interactive first-run story tour should open automatically after permissions are granted.
    /// Skipped during --selfcheck, test hooks, and off-screen snapshot runs unless invoked explicitly via openOnboarding().
    var shouldAutoOpenTour: Bool {
        shouldAutoOpenTour(screen: CGPreflightScreenCaptureAccess(), access: AXIsProcessTrusted())
    }
    /// Reuses cached permission flags from `checkState()` so the 1 s timer avoids synchronous TCC IPC on main.
    func shouldAutoOpenTour(screen: Bool, access: Bool) -> Bool {
        guard !autoTourShownThisRun,
            !hooks,
            !CommandLine.arguments.contains("--selfcheck"),
            ProcessInfo.processInfo.environment["STACK_OUT"] == nil,
            forcedState == nil,
            modal == nil,
            !Settings.shared.bool(.introSeen),
            screen,
            access,
            screenAtLaunch,
            !stageFailed
        else { return false }
        return true
    }

    /// Once a second: the card of the state, or none. do=state forces a look (forcedState); the real state then waits.
    /// After permissions and browser install are confirmed, TCC and LaunchServices checks pause completely out of sight
    /// and refresh asynchronously every 30 s in sight (and once on return) so the 1 s `report()` path stays under 1 ms.
    func checkState() {
        let isFirstRunModal = modal?.kind == .firstRun
        let forced = forcedState != nil
        let away = isMediaAway
        setCanvasMediaAway(away)
        let now = CACurrentMediaTime()
        stateCacheLock.lock()
        let warm = cachedScreenOK && cachedAccessOK && cachedInstalledOK
        let useCached = shouldUseCachedAppState(
            shownState: shownState, isFirstRunModal: isFirstRunModal, forced: forced, warm: warm)
        if useCached, away {
            appStateDeferredAway = true
            stateCacheLock.unlock()
            return
        }
        let returning = appStateDeferredAway
        if returning { appStateDeferredAway = false }
        let stale = returning || now - stateCacheAt >= 30.0
        let running = chrome != nil || BrowserRegistry.shared.anyEnabledBrowserRunning
        if running { chromeLate = false }
        let screen: Bool
        let access: Bool
        let installed: Bool
        if !useCached {
            stateCacheLock.unlock()
            screen = CGPreflightScreenCaptureAccess()
            access = AXIsProcessTrusted()
            installed =
                running || NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) != nil
                || BrowserRegistry.shared.anyEnabledBrowserInstalled
            stateCacheLock.lock()
            cachedScreenOK = screen
            cachedAccessOK = access
            cachedInstalledOK = installed
            stateCacheAt = now
            stateCacheLock.unlock()
        } else {
            screen = cachedScreenOK
            access = cachedAccessOK
            installed = running || cachedInstalledOK
            let startRefresh = stale && !stateCacheRefreshing
            if startRefresh { stateCacheRefreshing = true }
            stateCacheLock.unlock()
            if startRefresh {
                let enabledIDs = BrowserRegistry.shared.enabledBundleIDs
                DispatchQueue.global(qos: .utility).async {
                    let sOK = CGPreflightScreenCaptureAccess()
                    let aOK = AXIsProcessTrusted()
                    let iOK =
                        NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) != nil
                        || enabledIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
                    stateCacheLock.lock()
                    cachedScreenOK = sOK
                    cachedAccessOK = aOK
                    cachedInstalledOK = iOK
                    stateCacheAt = CACurrentMediaTime()
                    stateCacheRefreshing = false
                    stateCacheLock.unlock()
                }
            }
        }
        let f = AppFacts(
            screen: screen, access: access, screenAtLaunch: screenAtLaunch,
            installed: installed,
            running: running,
            stageOK: !stageFailed, tiles: seeded ? tiles.count + loaders.count : 1)
        let s = forcedState ?? appState(f)
        if modal?.kind == .firstRun { updateGrants() }  // the check marks: asked once a second while the card shows
        if s == .firstRun, modal == nil, !firstRunClosed { openFirstRun() }
        if s != .firstRun, s != .reopen, s != .noDisplay, shouldAutoOpenTour(screen: screen, access: access) {
            autoTourShownThisRun = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.modal == nil, !Settings.shared.bool(.introSeen) else { return }
                self.openOnboarding()
            }
        }
        let card = "\(s.rawValue) \(chromeLate) \(firstRunClosed)"
        guard card != shownCard else { return }
        // the permissions came while it runs
        let starts = shownState == .firstRun && s != .firstRun && s != .reopen && stages.isEmpty && dying.isEmpty
        if starts, lidHolds(closed: lidClosed(), outside: outsideScreen(), quiet: DisplayGate.elapsed()) {
            return
        }  // looked at again in a second
        log("state: \(shownState.rawValue) -> \(s.rawValue)\(forcedState != nil ? " (forced, the look only)" : "")")
        if starts { begin() }
        shownCard = card
        shownState = s
        coach?.isHidden = s != .ok
        let cardStood = stateView != nil
        // The last card fades in over 140 ms; a card-to-card swap happens in place, so two titles never
        // share a spot.
        if let old = stateView {
            stateView = nil
            if s == .ok || (s == .firstRun && !firstRunClosed) {
                NSAnimationContext.runAnimationGroup({
                    $0.duration = Tokens.panelClose
                    $0.timingFunction = easeOut
                    old.animator().alphaValue = 0
                }) { old.removeFromSuperview() }
            } else {
                old.removeFromSuperview()
            }
        }
        // The grants came: the check mark shows for a moment, then the card goes (a card you opened from
        // Settings stays until you close it) and the interactive tour follows if unseen.
        if s != .firstRun, modal?.kind == .firstRun, !firstRunAsked {
            firstRunDismissGen += 1
            let gen = firstRunDismissGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, gen == firstRunDismissGen, self.modal?.kind == .firstRun, !self.firstRunAsked else {
                    return
                }
                self.closeModal()
                if self.shouldAutoOpenTour {
                    autoTourShownThisRun = true
                    self.openOnboarding()
                }
            }
        }
        if s != .ok, s != .firstRun || firstRunClosed {
            showCard(s)
            if !cardStood, let v = stateView { rise(v) }
        }  // first run: only after you closed its card, so a missing permission is never a silent canvas
    }

    /// What a launch with both permissions does: the saved places, full screen, then the hidden displays.
    func begin() {
        if !seeded { showSaved() }
        (NSApp.delegate as? AppDelegate)?.startStage()
    }

    /// A state's card in the middle of the canvas: a ghost window with the state's symbol, title, body and one
    /// default button (accent colour, Return presses it), plus a quiet secondary Interactive Tour button on the
    /// empty-canvas state. Not modal: the canvas works around it, and a double-click on it opens a window.
    func showCard(_ s: AppState) {
        endLaunchPill()  // the card says what to do first
        let c = Copy.State.self
        var title = ""
        var body = ""
        var button = ""
        var symbol = ""
        var act: () -> Void = {}
        switch s {
        case .firstRun:
            (title, body, button, symbol) = (c.firstRun, c.firstRunBody, Copy.Pref.checkPermissions, "lock")
            act = { [weak self] in self?.openFirstRun() }
        case .reopen:
            (title, body, button, symbol, act) = (c.reopenTitle, c.reopenBody, c.reopen, "arrow.clockwise", reopenApp)
        case .noDisplay:
            (title, body, button, symbol, act) = (
                c.noDisplayTitle, c.noDisplayBody, c.reopen, "exclamationmark.triangle", reopenApp
            )
        case .notInstalled:
            (title, button, symbol, act) = (
                c.notInstalled, c.getChrome, "arrow.down.circle",
                { if let url = URL(string: "https://www.google.com/chrome/") { NSWorkspace.shared.open(url) } }
            )
        case .noChrome:
            (title, body, button) =
                chromeLate ? (c.lateTitle, c.lateBody, c.openChrome) : (c.noChromeTitle, c.noChromeBody, c.openChrome)
            symbol = "power"
            act = { [weak self] in self?.openChrome() }
        case .empty:
            (title, body, button, symbol) = (c.emptyTitle, c.emptyBody, c.newWindow, "plus")
            act = { [weak self] in if let v = self { v.askNewWindow(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY)) } }
        default: return
        }
        let b = Press(title: button, act)
        b.bezelStyle = .rounded
        b.controlSize = .large
        b.keyEquivalent = "\r"
        b.live = { [weak self] in self?.modal == nil && !(self?.toast != nil && self?.toastActs == true) }
        b.sizeToFit()  // the default button: accent, and Return presses it

        let tourBtn: Press? =
            s == .empty
            ? {
                let tb = Press(title: c.interactiveTour) { [weak self] in self?.openOnboarding() }
                tb.bezelStyle = .rounded
                tb.controlSize = .large
                tb.sizeToFit()
                return tb
            }() : nil

        // From the bottom: button row, 20, body, 6, title, 28, the ghost window (280 wide, the tiles' shape).
        let w: CGFloat = 560
        let gh = (280 * CanvasView.tileSize.height / CanvasView.tileSize.width).rounded()
        let h = b.frame.height + 20 + (body.isEmpty ? 0 : 24) + 28 + 28 + gh
        let v = NSView(
            frame: NSRect(
                x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h))
        v.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        v.wantsLayer = true
        if let tourBtn {
            let gap: CGFloat = 10
            let rowW = b.frame.width + gap + tourBtn.frame.width
            let startX = ((w - rowW) / 2).rounded()
            b.frame.origin = NSPoint(x: startX, y: 0)
            tourBtn.frame.origin = NSPoint(x: startX + b.frame.width + gap, y: 0)
            v.addSubview(tourBtn)
        } else {
            b.frame.origin = NSPoint(x: ((w - b.frame.width) / 2).rounded(), y: 0)
        }
        var y = b.frame.height + 20
        if !body.isEmpty {
            let l = textLabel(
                body, Tokens.body, ink.withAlphaComponent(Tokens.onCanvas(Tokens.inkSecondary)), align: .center)
            l.frame = NSRect(x: 0, y: y, width: w, height: 18)
            v.addSubview(l)
            y += 24
        }
        let t = textLabel(title, Tokens.emptyTitle, ink.withAlphaComponent(Tokens.inkPrimary), align: .center)
        t.frame = NSRect(x: 0, y: y, width: w, height: 28)
        // The real thing in small, where a window would be: a placeholder tile with its shared shadow and
        // the state's symbol, drawn once. The button below names it.
        let light = Settings.shared.theme.light
        let r = CGRect(x: (w - 280) / 2, y: y + 56, width: 280, height: gh)
        let g = CALayer()
        let sh = CALayer()
        let icon = CALayer()
        sh.contents = Chrome.shadow
        sh.contentsScale = 2
        let k = (Chrome.margin + Chrome.radius) / Chrome.side
        sh.contentsCenter = CGRect(x: k, y: k, width: 2 / Chrome.side, height: 2 / Chrome.side)
        sh.frame = r.insetBy(dx: -Chrome.margin, dy: -Chrome.margin)
        sh.opacity = shadowRest
        g.frame = r
        g.backgroundColor = Tokens.placeholder(light: light).cgColor
        g.cornerRadius = Tokens.Radius.tile
        g.cornerCurve = .continuous
        icon.frame = g.bounds
        icon.contentsGravity = .center
        icon.contentsScale = 2
        icon.contents = Chrome.mark(
            Tokens.placeholderInk(light: light).withAlphaComponent(Tokens.stateIcon), symbol, title, size: 28,
            weight: .regular)
        g.addSublayer(icon)
        for l in [sh, g] { v.layer?.addSublayer(l) }
        v.addSubview(t)
        v.addSubview(b)
        v.setAccessibilityElement(true)
        v.setAccessibilityRole(.group)
        // the button inside stays its own element
        v.setAccessibilityLabel([title, body].filter { !$0.isEmpty }.joined(separator: " "))
        addSubview(v, positioned: .below, relativeTo: toolbar)  // under the toolbar, the map, the toast and any modal
        stateView = v
    }

    /// The first-run card over the backdrop: what Chukki is, and a row per permission with a button that opens
    /// its pane of System Settings. The app never presses anything there. A check mark replaces the button once
    /// the grant is seen. `asked`: opened from Settings > General > Check Permissions or by do=state.
    func openFirstRun(asked: Bool = false) {
        // Under the title, why the app is safe. Each row shows the symbol System Settings uses, in a 32 pt
        // rounded square (radius 8, ink 0.08). Layout from the top: 32, icon (64), 16, title, body, 24, two
        // rows (32 each, 16 between), 32. A card opened by hand has Done under the rows.
        let done = asked ? Press(title: Copy.State.done) { [weak self] in self?.closeModal() } : nil
        done?.bezelStyle = .rounded
        done?.keyEquivalent = "\r"
        done?.sizeToFit()
        let w: CGFloat = 560
        let h: CGFloat = 302 + (done.map { 20 + $0.frame.height } ?? 0)
        let (panel, content) = glass(NSSize(width: w, height: h), radius: Tokens.Radius.sheet)
        let title = textLabel(Copy.State.firstRun, Tokens.emptyTitle, ink.withAlphaComponent(Tokens.inkPrimary))
        title.frame = NSRect(x: 30, y: h - 140, width: w - 60, height: 28)  // a label's text starts 2 points in: 32
        let body = textLabel(Copy.State.firstRunBody, Tokens.body, ink.withAlphaComponent(Tokens.inkSecondary))
        body.frame = NSRect(x: 30, y: h - 166, width: w - 60, height: 18)
        let icon = NSImageView(frame: NSRect(x: 26, y: h - 90, width: 64, height: 64))
        // An app icon has 6 points of air round it: its edge is at 32, 32
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        content.addSubview(icon)
        content.addSubview(title)
        content.addSubview(body)
        var views: [(button: NSButton, check: NSImageView)] = []
        for (i, (text, pane, symbol)) in [
            (Copy.State.screenRow, "Privacy_ScreenCapture", "rectangle.dashed.badge.record"),
            (Copy.State.accessRow, "Privacy_Accessibility", "accessibility"),
        ].enumerated() {
            // the row's middle line: the well, the text and the button or check all lie on it
            let mid = h - 206 - CGFloat(i) * 48
            let well = NSView(frame: NSRect(x: 32, y: mid - 16, width: 32, height: 32))
            well.wantsLayer = true
            if let wl = well.layer {
                wl.cornerRadius = Tokens.Radius.button
                wl.cornerCurve = .continuous
                wl.backgroundColor = ink.withAlphaComponent(Tokens.well).cgColor
            }
            let sym = NSImageView(frame: well.bounds)
            sym.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            sym.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            sym.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
            sym.setAccessibilityElement(false)
            well.addSubview(sym)
            content.addSubview(well)
            let b = Press(title: Copy.State.openPrivacy) {
                log("state: Open System Settings, \(pane)")
                // The ask puts Chukki in the pane's list. Here, not at launch: there macOS's
                // question lay over the card that says why
                if i == 0 {
                    CGRequestScreenCaptureAccess()
                } else {
                    _ = AXIsProcessTrustedWithOptions(
                        [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                }
                openPrivacy(pane)
            }
            b.bezelStyle = .rounded
            b.sizeToFit()
            b.frame.origin = NSPoint(x: w - 32 - b.frame.width, y: mid - b.frame.height / 2)
            let l = textLabel(text, Tokens.body, ink.withAlphaComponent(Tokens.inkPrimary))
            let lh = l.fittingSize.height
            l.frame = NSRect(x: 74, y: mid - lh / 2, width: w - 74 - 32 - b.frame.width - 16, height: lh)
            let ok = NSImageView(
                image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: Copy.State.granted)
                    ?? NSImage())
            ok.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            ok.contentTintColor = .systemGreen
            ok.frame = NSRect(x: w - 32 - 22, y: mid - 11, width: 22, height: 22)
            ok.isHidden = true
            for s in [l, b, ok] as [NSView] { content.addSubview(s) }
            views.append((b, ok))
        }
        // Done: only on a card you opened yourself (Settings > General > Check Permissions), from its first
        // moment; the other goes by itself. Return presses it.
        if let done {
            done.frame.origin = NSPoint(x: w - 32 - done.frame.width, y: 32)
            content.addSubview(done)
        }
        openModal(.firstRun, panel)
        firstRunClosed = false  // open again: its state card goes
        grantViews = views
        firstRunAsked = asked
        updateGrants(animated: false)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        log("state: first-run card open\(asked ? ", asked for" : "")")
    }
    /// animated: a grant seen while the card is open. You gave it in another app, so its check mark pops in
    /// (the badge's spring; Reduce Motion: the fade alone).
    func updateGrants(animated: Bool = true) {
        let on = [CGPreflightScreenCaptureAccess(), AXIsProcessTrusted()]
        for (v, on) in zip(grantViews, on) where v.check.isHidden == on {
            v.button.isHidden = on
            v.check.isHidden = !on
            guard on, animated, let l = v.check.layer else { continue }
            let f = CABasicAnimation(keyPath: "opacity")
            f.fromValue = 0
            f.duration = Tokens.calmFade
            f.timingFunction = easeOut
            l.add(f, forKey: "fade")
            if !calm {
                let s = Tokens.spring("transform", Tokens.badgePop)
                s.fromValue = NSValue(caTransform3D: scaled(l, 0.8))
                s.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                l.add(s, forKey: "pop")
            }
        }
    }

    /// Open Browser: starts the first enabled installed browser in the background. 10 s later, if none is running,
    /// the card says so and where to look.
    func openChrome() {
        guard
            let url = BrowserRegistry.shared.installedBrowsers().first?.url
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID)
        else {
            return checkState()
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        log("state: Open Chrome pressed")
        openChromeGen += 1
        let gen = openChromeGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, gen == openChromeGen, !Tile.quitting else { return }
            if self.chrome == nil && !BrowserRegistry.shared.anyEnabledBrowserRunning {
                self.chromeLate = true
                log("state: Chrome did not start in 10 s")
                self.checkState()
            }
        }
    }
    /// Reopen Chukki: a new copy starts when this one is gone, not after a fixed time: a quit can take 3 s
    /// (quitting puts Stage Manager back as usual).
    func reopenApp() {
        log("state: Reopen Chukki pressed")
        (NSApp.delegate as? AppDelegate)?.again = true
        NSApp.terminate(nil)
    }
}
/// At the very end (applicationWillTerminate): a quit can be given up, and a shell started at the press then opened
/// a second copy after the next quit.
func startAgain() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [
        "-c", "while /bin/kill -0 $1 2>/dev/null; do sleep 0.1; done; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath,
        "\(getpid())",
    ]
    try? p.run()
}
/// Both permissions are given. Before that there is no hidden display and no full screen: macOS would open its
/// Accessibility prompt and System Settings on the hidden display, where nobody sees them, and only Accessibility
/// could bring them back.
var granted: Bool { CGPreflightScreenCaptureAccess() && AXIsProcessTrusted() }
/// A pane of System Settings > Privacy & Security.
func openPrivacy(_ pane: String) {
    guard pane.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    else { return }
    NSWorkspace.shared.open(url)
}
