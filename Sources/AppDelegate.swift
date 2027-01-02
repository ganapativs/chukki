// App delegate: windows, menus, hot keys, launch and quit.
import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, NSWindowDelegate {
    static var deferStageForFullScreenLaunch = false
    private static let fastFullScreenDuration: TimeInterval = 0.14
    private var launchStagePending = false
    private var launchStageGen = 0
    private var reviveResumePending = false
    private var pendingFillOnReturn = false
    private var fillGen = 0
    private var fillScheduled = false
    private var fillPolling = false
    private var terminateRelaunchChecked = false
    private var restartSpawned = false
    private var backGen = 0
    var prevFrontBundleID: String?
    private var leaveTimer: Timer?
    private var leaveRetries = 0
    var window: CanvasWindow!
    var again = false  // Reopen or Restart was pressed: a new copy starts after this one, unless the quit is given up
    var e2e = false, switchedStageManager = false
    var quitPhase: QuitPhase = .active
    var gone: Bool { quitPhase.isGone }
    var leaving: Bool { quitPhase.isLeaving }
    // who asked the app to quit, for the "quit:" log row; leftAt: when full screen exit started
    var quitBy = "", leftAt = 0.0, quitAt = 0.0
    enum HotKeyMode: Equatable {
        case all
        case bringBackOnly
        case none
    }
    /// Determines which global Carbon hot keys should be active: all shortcuts while the canvas is active on the
    /// current Space, only `bringBack` (`id == 61`) while off-Space/hidden/miniaturized with moved-out windows, or
    /// none so off-Space apps keep their native Option-Tab / Ctrl-Option shortcuts.
    static func desiredHotKeyMode(
        gone: Bool, onActiveSpace: Bool, appHidden: Bool, miniaturized: Bool,
        isOurFront: Bool, hasMovedOut: Bool
    ) -> HotKeyMode {
        guard !gone, isOurFront else { return .none }
        if onActiveSpace && !appHidden && !miniaturized { return .all }
        return hasMovedOut ? .bringBackOnly : .none
    }
    // keysTold: the toast of keys another app has, once per launch
    var hotKeys: [EventHotKeyRef] = [], keysTold = false
    private var hotKeyGen: UInt64 = 0
    private var hotKeyMode: HotKeyMode = .none
    private var hotKeyVoiceOver = false
    /// Defers synchronous `RegisterEventHotKey` Mach RPCs (`SLSSetHotKeyWithOptions`) when returning during a Space
    /// swipe so WindowServer's transition frames are never stalled by 15 blocking hotkey registrations.
    static func shouldDeferHotKeyRegistration(sinceFingers: Double) -> Bool {
        sinceFingers >= 0 && sinceFingers < 0.8
    }
    private func isOurFrontApp(_ app: NSRunningApplication?) -> Bool {
        !gone
            && (app?.processIdentifier == getpid() || canvas?.ownsTile(app) == true
                || app.map { canvas?.hasOut($0.processIdentifier) == true } == true)
    }
    private func unregisterHotKeys() {
        hotKeyGen &+= 1
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys = []
        hotKeyMode = .none
    }
    func syncHotKeys(
        front app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication, deferOnSwipe: Bool = false
    ) {
        let vo = isVoiceOverEnabledCached()
        let mode = Self.desiredHotKeyMode(
            gone: gone, onActiveSpace: window?.isOnActiveSpace == true, appHidden: NSApp.isHidden,
            miniaturized: window?.isMiniaturized == true, isOurFront: isOurFrontApp(app),
            hasMovedOut: canvas?.movedOut.isEmpty == false)
        if mode == hotKeyMode, mode == .none || (vo == hotKeyVoiceOver && !hotKeys.isEmpty) { return }
        unregisterHotKeys()
        guard mode != .none else { return }
        if deferOnSwipe, Self.shouldDeferHotKeyRegistration(sinceFingers: CACurrentMediaTime() - fingersAt) {
            let gen = hotKeyGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, self.hotKeyGen == gen else { return }
                self.syncHotKeys(deferOnSwipe: false)
            }
            return
        }
        registerHotKeys(mode: mode, voiceOver: vo)
    }
    private func registerHotKeys(mode: HotKeyMode = .all, voiceOver: Bool = isVoiceOverEnabledCached()) {
        guard !gone, mode != .none, hotKeys.isEmpty else { return }
        // Settings > Shortcuts: control-option, or control-option-command when VoiceOver owns control-option.
        // Option-tab stays when all hot keys are active; off-Space keeps only bringBack (id 61) if windows moved out.
        let withCmd = Settings.shared.withCommand || voiceOver
        let both = controlKey | optionKey | (withCmd ? cmdKey : 0)
        let allKeys = Self.hotKeyTable(both)
        let keys = mode == .bringBackOnly ? allKeys.filter { $0.2 == 61 } : allKeys
        hotKeyMode = mode
        hotKeyVoiceOver = voiceOver
        var taken = 0
        for (code, mods, id) in keys {
            var r: EventHotKeyRef?
            if RegisterEventHotKey(
                UInt32(code), UInt32(mods), EventHotKeyID(signature: 0x5443_4B59, id: UInt32(id)),
                GetEventDispatcherTarget(), 0, &r) == noErr, let r
            {
                hotKeys.append(r)
            } else {
                taken += 1
                log("hot key: key \(id) could not be taken (another app has it)")
            }
        }
        // A key another app owns failed with a log row only, while the sheet and
        // the coach line still showed it. Say so once, with the way out.
        if taken > 0, !keysTold, let v = canvas {
            keysTold = true
            v.showToast(
                Copy.Toast.keysTaken(taken, command: withCmd),
                action: withCmd ? nil : Copy.Pref.shortcuts
                // With command already on, Settings has nothing to offer
            ) {
                SettingsWindow.show(pane: SettingsWindow.paneNames.firstIndex(of: "shortcuts"))
            }
        }
    }
    var onFront: ((NSRunningApplication?) -> Void)?  // takes or gives back the jump keys for the app now in front
    var stageGuard: Pipe?  // held until the app ends (guardStageManager)
    private var stageGuardStarting = false
    // "kill" must also put Stage Manager back
    let onTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)

    /// No App Nap: macOS may slow the timers of an app that is out of sight, and the first frames after you
    /// come back with them. The lid's look, 20 times a second, is such a timer: late, the hidden display is still there
    /// when the lid is shut, and that can stop the window server (Lid.swift). So this one is held to the end.
    var awake: NSObjectProtocol?
    /// While you see the canvas: no rounding of its timers either, also with Chrome in front.
    private var keen: NSObjectProtocol?
    private var activityAsleep = false
    private var activityObservers: [NSObjectProtocol] = []
    private func updateActivityToken(asleep: Bool? = nil) {
        if let asleep { activityAsleep = asleep }
        let active =
            !gone && !leaving && !activityAsleep && window != nil && window.isVisible
            && window.occlusionState.contains(.visible) && window.isOnActiveSpace
        if active, keen == nil {
            keen = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "live 120 Hz windows on the canvas")
        } else if !active, let token = keen {
            ProcessInfo.processInfo.endActivity(token)
            keen = nil
        }
    }
    /// Computes the initial launch window frame so notched displays entering macOS full screen match their
    /// post-fullscreen content height from frame 0, ensuring Custom and photo worlds bake once instead of twice.
    static func initialLaunchFrame(
        screenFrame: NSRect, visibleFrame: NSRect, safeAreaTop: CGFloat, willFillAtLaunch: Bool
    ) -> NSRect {
        guard willFillAtLaunch else { return visibleFrame }
        let notch = max(0, safeAreaTop)
        return NSRect(
            x: screenFrame.minX, y: screenFrame.minY,
            width: screenFrame.width, height: max(600, screenFrame.height - notch))
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        SystemPrefsCache.refreshAsync(force: true) { [weak self] in
            self?.syncHotKeys()
        }
        awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "live windows on the canvas")
        // Precompile Presenter's Metal shader off the main thread after launch UI paints so the first focus entry
        // never hits a ~280 ms synchronous MTLCompilerService stall inside a frame tick.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Presenter.warmPipeline()
            NewWindowPopoverView.warmIcons(
                browsers: BrowserRegistry.shared.installedBrowsers().map(\.url),
                webApps: BrowserRegistry.shared.webAppURLs())
        }
        // The log starts fresh where logURL is first read (Support.swift): a delete here was a no-op, or
        // dropped any row written before it
        log("start: screen recording=\(CGPreflightScreenCaptureAccess()) accessibility=\(AXIsProcessTrusted())")
        let wasOn = stageManagerWas(
            on: stageManagerIsOn(), putBack: UserDefaults.standard.double(forKey: "stageManagerBack"),
            // this clock runs on in sleep, systemUptime does not
            boot: Date().timeIntervalSince1970 - Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9)
        UserDefaults.standard.removeObject(forKey: "stageManagerBack")
        // Measured (SystemHooks.swift, stageManager): with it on, the windows on the hidden display that do
        // not have the keyboard go into its strip and their tiles stop.
        if wasOn {
            takeStageManager()
            switchedStageManager = true
        }
        log(
            "Stage Manager: was \(wasOn ? "on, now off until this app quits" : UserDefaults.standard.bool(forKey: "stageManagerWasOn") ? "off since this app's last run, goes back on at quit" : "off, left alone")"
        )
        if UserDefaults.standard.bool(forKey: "stageManagerWasOn") {
            armStageGuard()
        }
        if !args.contains("--selfcheck"), ProcessInfo.processInfo.environment["STACK_OUT"] == nil {
            let backing = NSScreen.main?.backingScaleFactor ?? 2
            Backgrounds.queue.async {
                _ = Chrome.shadow
                CanvasView.prewarmInitialGridTile(backing: backing)
            }
        }
        signal(SIGTERM, SIG_IGN)
        // From the run loop, not from this main-queue block: a quit in full screen waits for the window
        // (terminateLater), and the main queue cannot run while one of its blocks waits.
        onTerm.setEventHandler { [weak self] in
            self?.quitBy = "SIGTERM"
            RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
        }
        onTerm.resume()
        // DESIGN.md section 8: tooltips after 350 ms, in this app only
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 350])
        if !hooks {
            Updates.shared.start()
            ExtensionBridge.shared.syncWithSetting()
        }  // a test asks nobody
        let menu = NSMenu()
        let it = Copy.menuItem
        func sub(_ title: String, _ items: [NSMenuItem?]) -> NSMenu {  // nil: a separator
            let m = NSMenu(title: title)
            let top = NSMenuItem()
            items.forEach { m.addItem($0 ?? .separator()) }
            top.submenu = m
            menu.addItem(top)
            return m
        }
        _ = sub(
            Copy.Menu.app,
            [
                it("about", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), nil,
                it("update", #selector(checkForUpdates)), nil, it("settings", #selector(openSettings)), nil,
                it("hide", #selector(NSApplication.hide(_:))),
                it("hideOthers", #selector(hideOtherApps)),
                it("showAll", #selector(NSApplication.unhideAllApplications(_:))), nil,
                it("quit", #selector(NSApplication.terminate(_:))),
            ])
        let fm = sub(
            Copy.Menu.file,
            [
                it("newWindow", #selector(newWindow)), it("newIncognito", #selector(newIncognito)),
                it("reopen", #selector(reopen)), nil, it("copyLink", #selector(copyLink)),
                it("share", #selector(shareLink)), nil, it("closeWindow", #selector(closeChromeWindow)),
            ])
        // Command-W with Settings in front closes Settings, never the canvas (whose close quits the app).
        let closeKey = NSMenuItem(
            title: Copy.key("closeWindow").title, action: #selector(closeOwnWindow), keyEquivalent: "w")
        closeKey.isHidden = true
        closeKey.allowsKeyEquivalentWhenHidden = true
        fm.addItem(closeKey)
        // Edit: undo of moves and arranges (the window's undo manager names them); Cut to Select All for
        // the switcher's field and the rename field; then the tile with the keyboard.
        let em = sub(
            Copy.Menu.edit,
            [
                it("undo", #selector(undo(_:))), it("redo", #selector(redo(_:))), nil,
                it("cut", #selector(NSText.cut(_:))), it("copy", #selector(NSText.copy(_:))),
                it("paste", #selector(NSText.paste(_:))), it("selectAll", #selector(NSText.selectAll(_:))),
                it("deselectAll", #selector(deselectAll)), nil, it("rename", #selector(renameFocus)), it("colour", nil),
            ])
        let colours = NSMenu(title: Copy.Menu.colour)
        colours.delegate = self
        em.items.last?.submenu = colours  // filled for the tile with the keyboard when it opens
        let video = NSMenuItem(title: Copy.Menu.video, action: nil, keyEquivalent: "")
        video.image = Copy.icon("miniVideo")
        let videoMenu = NSMenu(title: Copy.Menu.video)  // MiniPlayer.swift
        [
            it("goVideo", #selector(goVideo)), it("playVideo", #selector(playVideo)), .separator(),
            it("miniVideo", #selector(toggleMini)),
        ].forEach { videoMenu.addItem($0) }
        video.submenu = videoMenu
        _ = sub(
            Copy.Menu.view,
            [
                it("goto", #selector(goTo)), it("scenes", #selector(showScenes)), it("back", #selector(historyBack)),
                it("forward", #selector(historyForward)), it("all", #selector(allWindows)), nil,
                it("zoomIn", #selector(zoomIn)), it("zoomOut", #selector(zoomOut)), it("fit", #selector(fitFocus)),
                it("focus", #selector(focusThis)), it("splitFocus", #selector(splitFocusItem)),
                it("splitLast", #selector(splitLastItem)),
                it("swapSplit", #selector(swapSplitItem)),
                it("linkedScroll", #selector(toggleLinkedScrollItem)),
                it("reloadBoth", #selector(reloadBothItem)), nil,
                it("filterLenses", #selector(toggleFilterLensesItem)),
                it("grid", #selector(toggleGrid)), it("snap", #selector(toggleSnap)),
                it("guides", #selector(toggleGuides)), it("zen", #selector(toggleZen)), nil, video,
                it("meter", #selector(toggleMeter)),
                it("fullScreen", #selector(NSWindow.toggleFullScreen(_:))),
            ])
        let am = sub(
            Copy.Menu.arrange,
            Layout.allCases.map { it("layout.\($0.rawValue)", #selector(arrangeItem(_:))) } + [
                nil, it("fan", #selector(fanItem)), it("stackPicks", #selector(stackPicks)), it("stackWith", nil),
                it("splitWith", nil), it("swapWith", nil),
                it("takeOut", #selector(takeOutItem)), it("unstack", #selector(unstackItem)),
                it("applyRules", #selector(applySmartRulesItem)), nil,
                it("lock", #selector(lockItem)),
            ])  // Stacks.swift; Lock.swift
        for (i, item) in am.items.enumerated() { item.tag = i }
        // the keyboard's way to what a drop offers: each is filled for the window with the keyboard
        for (id, title) in [
            ("stackWith", Copy.Strip.stackWith), ("splitWith", Copy.Strip.splitWith), ("swapWith", Copy.Strip.swapWith),
        ] {
            let m = NSMenu(title: title)
            m.delegate = self
            am.items.first { $0.representedObject as? String == id }?.submenu = m
        }
        let sizes = NSMenuItem(title: Copy.Strip.sizes, action: nil, keyEquivalent: "")
        sizes.image = Copy.icon("size")
        sizes.submenu = NSMenu(title: Copy.Strip.sizes)  // populated on open for the keyboard-focused window
        let wm = sub(
            Copy.Menu.window,
            [
                it("minimize", #selector(NSWindow.performMiniaturize(_:))),
                it("zoom", #selector(NSWindow.performZoom(_:))), nil, sizes, it("conceal", #selector(concealThis)),
                it("screenshot", #selector(screenshotWindow)),
                {
                    let item = NSMenuItem(
                        title: "Capture Screen", action: #selector(screenshotPrimaryScreen),
                        keyEquivalent: "")
                    item.image = Copy.icon("screenshot")
                    return item
                }(),
                it("recordVideo", #selector(toggleRecordWindow)),
                it("ocrWindow", #selector(ocrWindowMenuItem)), nil,
                it("moveOut", #selector(moveOut)),
                it("bringBack", #selector(bringBack(_:))), nil,
            ])
        wm.delegate = self  // the workbench's windows are listed here, each with its jump key
        let help = sub(
            Copy.Menu.help,
            [
                it("shortcuts", #selector(showShortcuts)), it("tour", #selector(showTour)), nil,
                it("reportIssue", #selector(reportIssue)),
            ])
        // Command-?, the sheet's first key: kept, unlisted, while this app is in front
        let old = NSMenuItem(title: Copy.Sheet.title, action: #selector(showShortcuts), keyEquivalent: "?")
        old.isHidden = true
        old.allowsKeyEquivalentWhenHidden = true
        help.addItem(old)
        NSApp.mainMenu = menu

        // A standard window with close, minimise and full-screen buttons, and the system's own full screen
        // (green button, control-command-F, View menu). A borderless window above everything on every Space
        // hid the title-bar buttons and had to hide itself for other apps, so it was dropped.
        let oneSpace = !NSScreen.screensHaveSeparateSpaces
        let willFillAtLaunch =
            fillsAtStart && !args.contains("--selfcheck") && ProcessInfo.processInfo.environment["STACK_OUT"] == nil
        Self.deferStageForFullScreenLaunch = willFillAtLaunch
        let targetScreen = canvasScreen() ?? NSScreen.main ?? NSScreen.screens.first
        let frame =
            targetScreen.map {
                Self.initialLaunchFrame(
                    screenFrame: $0.frame, visibleFrame: $0.visibleFrame,
                    safeAreaTop: $0.safeAreaInsets.top, willFillAtLaunch: willFillAtLaunch)
            } ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        window = CanvasWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = Copy.Menu.app
        // below this the toolbar and the map meet, and the sheet (780) has no room
        window.contentMinSize = NSSize(width: 860, height: 600)
        // with Full Keyboard Access, Tab reaches every button of the toolbar and the map
        window.autorecalculatesKeyViewLoop = true
        // the canvas's glass and menus follow the theme (Paper is light)
        window.appearance = NSAppearance(named: Settings.shared.theme.light ? .aqua : .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Settings.shared.theme.base
        window.acceptsMouseMovedEvents = true
        // Stage Manager shows one app's windows at a time. Turning it off keeps the canvas on screen while
        // Chrome is the active app (measured). With one Space for all displays no way into full screen
        // (menu, Settings, green button, launch) is offered.
        window.collectionBehavior = [.canJoinAllApplications, oneSpace ? .fullScreenNone : .fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.delegate = self  // a close that you did not ask for (windowShouldClose) never quits the app
        window.contentView = CanvasView(frame: NSRect(origin: .zero, size: frame.size))
        window.setFrame(frame, display: !willFillAtLaunch)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
        NSApp.activate(ignoringOtherApps: true)
        syncPerf()
        updateActivityToken()
        activityObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                self?.updateActivityToken()
                if self?.window.occlusionState.contains(.visible) == true {
                    self?.triggerPendingFillIfReady()
                }
            })
        activityObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.updateActivityToken()
                self?.triggerPendingFillIfReady()
                self?.syncHotKeys(deferOnSwipe: true)
            })
        for name in [
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ] {
            activityObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.syncHotKeys()
                })
        }
        activityObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.updateActivityToken(asleep: true) })
        activityObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.updateActivityToken(asleep: false) })
        // Full screen by default; --windowed, or Settings > Windows > Open in full screen off, starts as a
        // window. With "Displays have separate Spaces" off, a full-screen Space would leave the stage's
        // windows on the desktop Space, out of capture's sight, so the canvas starts as a window then.
        log("start: displays have separate Spaces \(oneSpace ? "off: the canvas is a window" : "on")")
        if willFillAtLaunch {
            startStage()
        } else {
            let fillDelay = max(0.3, DisplayGate.remaining())
            DispatchQueue.main.asyncAfter(deadline: .now() + fillDelay) { [weak self] in self?.fill() }
        }
        // The jump keys are taken only while this app or Chrome is the front app; in every other app the
        // keys are theirs.
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, ev, _ in
                var k = EventHotKeyID()
                GetEventParameter(
                    ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &k)
                let id = Int(k.id)
                DispatchQueue.main.async {
                    ((NSApp.delegate as? AppDelegate)?.window.contentView as? CanvasView)?.hotKey(id)
                }
                return noErr
            }, 1, &spec, nil, nil)
        let front = { [weak self] (app: NSRunningApplication?) in
            guard let self else { return }
            let prevBid = self.prevFrontBundleID
            let nextBid = app?.bundleIdentifier
            // System authentication sheet (Touch ID / password unlock for Safari Private Browsing):
            // remember the active tile, step out of the way cleanly, and never fight the auth prompt.
            // Excludes UserNotificationCenter so clicking a web notification never snaps back to the old tile.
            if let v = self.canvas, isAuthReturnApp(app) {
                self.prevFrontBundleID = nextBid
                if let t = v.focus ?? v.inside {
                    v.authReturn = (t, CACurrentMediaTime())
                    log("auth: \(app?.localizedName ?? "system auth") activated for window \(t.id)")
                }
                self.unregisterHotKeys()
                if let t = v.inside, let p = CGEvent(source: nil)?.location {
                    v.noteDrag()
                    v.leaveForAWhile(t, p) { v.leaveTile(why: "other app") }
                }
                return
            }
            // Auth sheet just dismissed and returned focus to the browser tile: bring the canvas back to it.
            if let v = self.canvas, let pending = v.authReturn {
                v.authReturn = nil  // the next app in front decides: any other one was your own choice
                let elapsed = CACurrentMediaTime() - pending.at
                let t = pending.tile
                if elapsed < 30, let bid = app?.bundleIdentifier, bid == t.app?.bundleIdentifier,
                    !self.window.isOnActiveSpace
                {
                    log("auth: returning to unlocked window \(t.id) after \(String(format: "%.1f", elapsed)) s")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak v, weak t] in
                        guard let self, let v, let t, !self.gone, !self.leaving else { return }
                        self.back()
                        if v.tiles[t.id] === t { v.focusOn(t) }
                    }
                }
            }
            // a tile's app in front (Chrome, X): the hot keys stay, the pointer stays in the tile. Edge
            // or Brave with no tile: their keys are theirs (BREAK-IT 2)
            // The app of a window you moved out has them too: one of them brings it back.
            let ours = self.isOurFrontApp(app)
            let isInputMethod =
                app.map {
                    CanvasView.isSystemInputMethodOverlay(
                        owner: $0.localizedName ?? "", path: $0.bundleURL?.path ?? "", bundleID: $0.bundleIdentifier)
                } ?? false
            if let app, app.bundleIdentifier != "com.apple.loginwindow",
                let v = self.canvas, !v.isLockedOrSaver, !v.systemAsleep
            {
                v.lastNonLoginFrontWasOurs = ours && self.window.isOnActiveSpace
            }
            self.syncHotKeys(front: app, deferOnSwipe: true)
            let now = CACurrentMediaTime()
            if !ours {
                if !isInputMethod {
                    self.canvas?.closeNewWindowPopover(animated: false)
                    if let v = self.canvas, let t = v.inside, let p = CGEvent(source: nil)?.location {
                        v.noteDrag()
                        v.leaveForAWhile(t, p) { v.leaveTile(why: "other app") }
                    }
                }
                // The window stays yours through a visit to another app: only a click outside it or the overview ends that.
            } else if let app, isChromiumApp(app) || self.canvas?.ownsTile(app) == true,
                !self.awayFromYou, app.processIdentifier != getpid()
            {
                self.canvas?.handleInSightBrowserActivation(app, prevBundleID: prevBid)
            } else {
                self.canvas?.resumeTile()
            }  // The pointer comes back from the stage for the other app
            self.prevFrontBundleID = nextBid
            // When Chukki is hidden, minimized or on another Space and Chrome comes to the front with a
            // workbench window focused, your keys would go to a window nobody sees. So the canvas comes
            // back, asked off the main thread. Only by your hand (Command-Tab, Return in a launcher, a click in
            // the Dock or on a link in another app); your own Chrome windows leave the canvas where it is.
            if !self.gone, self.awayFromYou, isChromiumApp(app) || self.canvas?.ownsTile(app) == true,
                !NSEvent.modifierFlags.contains(.control),
                now - fingersAt > 1.5, let pid = app?.processIdentifier
            {
                if isReturnKeyDown() { self.canvas?.lastHand.noteReturn(now) }
                if self.canvas?.lastHand.changedApp(now, clickWindow: 1.5, keyWindow: 1.8) == true
                    || LastHand.told().changedApp(now, clickWindow: 1.8, keyWindow: 1.8)
                    || self.canvas?.focusSuppressor.isOAuthPopupJustClosed(now: now) == true
                {
                    self.browserFront(pid, sure: false)
                }
                // macOS's app switcher can keep the Command key you let go to itself. The system's own clock has it, half
                // a second late, and by then a window that Chrome has on another desktop is on your screen.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                    guard let self, let v = self.canvas, fingersAt < now, self.awayFromYou,
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    else { return }
                    guard
                        v.lastHand.changedApp(now, clickWindow: 1.8, keyWindow: 2.0)
                            || LastHand.told().changedApp(now, clickWindow: 1.8, keyWindow: 2.0)
                            || v.focusSuppressor.isOAuthPopupJustClosed(now: now)
                    else {
                        if CanvasView.shouldReturnAfterLidUnlock(
                            lidFront: v.lidFront,
                            onActiveSpace: self.window.isOnActiveSpace,
                            lockedOrAsleep: v.isLockedOrSaver || v.systemAsleep || screenLocked(),
                            fingersAt: fingersAt,
                            lastClickAt: v.lastHand.click,
                            unlockAt: v.unlockAt,
                            now: CACurrentMediaTime(),
                            maxAge: 10.0,
                            handsOffSinceUnlock: v.unlockAt > 0 && handsOff(since: v.unlockAt),
                            isModalOpen: v.modal != nil)
                        {
                            log("front: browser restored at unlock after lid close, returning to canvas")
                            self.back()
                            return
                        }
                        return log("front: a browser came to the front, not by your hand: the canvas stays away")
                    }
                    self.browserFront(pid, sure: true)
                }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            front(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            self?.canvas?.quitHeld()
        }  // Command-Q follows the front app
        // Attach AXObserver immediately when any enabled browser or web app launches cold so its first window is
        // intercepted directly into Chukki without waiting for the 2 s refresh poll. For non-browser apps while a
        // virtual stage exists, rescue any window that opens on the hidden display.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            guard let self, !self.gone, !self.leaving,
                let launched = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            if isChromiumApp(launched) {
                self.canvas?.onBrowserLaunched(launched)
            } else if let c = self.canvas, !c.stages.isEmpty,
                c.shouldRescueExternalApp(
                    launched,
                    isBrowserOrTile: c.ownsTile(launched)
                        || CompanionAppStore.shared.isOptedIn(launched.bundleIdentifier))
            {
                c.rescueActivatedAppStrays(pid: launched.processIdentifier, delays: [0.15, 0.6, 1.5])
            }
        }
        front(NSWorkspace.shared.frontmostApplication)
        onFront = front
        // Settings that act on the app itself; the canvas listens for its own (theme, grid, depth, battery).
        NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] n in
            guard let self, let key = n.userInfo?["settingKey"] as? SettingKey else { return }
            switch key {
            case .fullScreen:
                // A full-screen change serializes through StageTransactionCoordinator (the 2.6 s rule).
                // The setting is read again when the wait ends, so two quick flips make at most one change.
                // Always route through `toggleFullScreen` when any page full-screen state is active or unverified.
                DisplayGate.enqueue(
                    kind: .fullScreen,
                    coalesceKey: "toggleFullScreenSetting",
                    shouldRun: { [weak self] in
                        guard let self, !self.leaving else { return false }
                        return self.window.styleMask.contains(.fullScreen) != Settings.shared.bool(.fullScreen)
                    }
                ) { [weak self] in
                    guard let self else { return }
                    if self.canvas?.needsPageOutCheck == true {
                        self.window.toggleFullScreen(nil)
                    } else {
                        self.window.toggleNow(nil)
                    }
                }
            case .extensionBridge:
                ExtensionBridge.shared.syncWithSetting()
            case .debugMode: self.syncPerf()
            case .hotKeyMods:
                self.unregisterHotKeys()
                self.onFront?(NSWorkspace.shared.frontmostApplication)
                log("hot keys: now \(Settings.shared.string(.hotKeyMods))")
                func updateMenuKeys(_ items: [NSMenuItem]) {
                    for i in items {
                        if let id = i.representedObject as? String, let k = Copy.keys.first(where: { $0.id == id }) {
                            i.keyEquivalentModifierMask = Copy.mask(k)
                        }
                        if let sub = i.submenu { updateMenuKeys(sub.items) }
                    }
                }
                updateMenuKeys(NSApp.mainMenu?.items ?? [])
            case .theme, .gradient, .gridStyle, .depth, .motion, .snapGrid, .guides, .miniVideo, .newWindowProfile,
                .confirmCloseMultiTab,
                .batterySaver, .openAtLogin, .updates, .haptics, .liveWindows, .clock, .showMap, .mapOpen, .clickFocus,
                .ripple, .focusBackdrop, .finish, .glassStrength, .glassTint, .seeThrough, .halftoneAt, .halftoneCell,
                .playBar, .equalizer, .eqLook, .eqSmall,
                .eqColours,
                .saverEvery, .toolbarPlace, .topGrabber, .browserEngines, .disabledBrowsers, .switcherScope,
                .switcherTabs,
                .autoStackMedia,
                .autoStackDomain, .autoColorProfile,
                .introSeen, .firstRunHintSeen, .soundFX, .soundVolume, .bgParallax, .bgVariant, .bgLightAngle,
                .autoRescueDRM, .lastLayout,
                .captureFolder, .captureCopyClipboard, .captureVideoFPS, .captureIncludePointer, .canvasApps:
                break
            }
        }
        // After Stage Manager goes off, macOS rearranges for some seconds and can put another app or Space
        // in front (measured: 4 of 4 launches lost the front). Come back once. Not once you clicked, typed
        // or swiped: inside a window Chrome is in front by your own click, and coming back would take the
        // keyboard from it.
        if switchedStageManager {
            let up = CACurrentMediaTime()
            for delay in [3.0, 6.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.gone, !self.leaving else { return }
                    if handsOff(since: up), fingersAt < up, !NSApp.isActive || !self.window.isOnActiveSpace,
                        self.canvas?.isLockedOrSaver != true, !lidClosed(),
                        NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow"
                    {
                        log("launch: lost the front after the Stage Manager change, coming back")
                        self.back()
                    }
                }
            }
        }
        #if HOOKS
            if hooks { watchPasses() }
            if e2e, let c = canvas {
                let t = E2E(c, self)
                Thread.detachNewThread { t.run() }
            }
        #endif
    }
    /// The log showed a normal quit and not who asked. This row says it.
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        let ae = NSAppleEventManager.shared().currentAppleEvent
        let pid = ae?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
        let why =
            !quitBy.isEmpty
            ? quitBy
            : ae != nil
                ? "a quit request from \(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "process \(pid)")"
                : NSApp.currentEvent.map {
                    $0.type == .keyDown
                        ? "the key \($0.charactersIgnoringModifiers ?? "?") with modifiers \($0.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)"
                        : "event type \($0.type.rawValue)"
                } ?? "unknown"
        if quitPhase.isOver { return .terminateNow }
        // The Mac's own ask at a restart, a shutdown or a log out: it waits for this app, and a "cancel"
        // stops it. For every other ask this app goes by itself (windDown).
        let macEnds =
            ae?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
            || NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.loginwindow"
        log("quit: asked by \(why)\(macEnds ? ", the Mac ends the session" : "")")
        if !gone, quitAt == 0 { quitAt = CACurrentMediaTime() }
        let pageUp = canvas?.needsPageOutCheck == true
        let fullScreen = window.styleMask.contains(.fullScreen)
        let step = quitStep(quitPhase, .askQuit(macEnds: macEnds, pageUp: pageUp, fullScreen: fullScreen))
        quitPhase = step.phase
        if !pageUp, !gone, step.actions.isEmpty, step.reply == .now { canvas?.letGo() }
        runQuit(step.actions, why: why)
        switch step.reply {
        case .now: return .terminateNow
        case .later: return .terminateLater
        case .cancel, .none: return .terminateCancel
        }
    }
    private func runQuit(_ actions: [QuitAction], why: String = "") {
        for act in actions {
            switch act {
            case .waitPages:
                guard let c = canvas else { continue }
                quitBy = why
                log("quit: waits for a page's full screen")
                c.pagesOut { ok in
                    let step = quitStep(
                        self.quitPhase,
                        .pageOutFinished(ok: ok, fullScreen: self.window.styleMask.contains(.fullScreen))
                    )
                    self.quitPhase = step.phase
                    self.runQuit(step.actions)
                }
            case .leaveFullScreen:
                canvas?.letGo()
                canvas?.homeFirst()
                // Wait for DisplayGate (any hardware display or fullscreen transition) as well as recent stageAt,
                // re-checking when the timer fires so a mid-wait display change never overlaps full-screen exit.
                leaveFullScreenWhenQuiet()
            case .vanish:
                canvas?.letGo()
                vanish()
            case .orderOutWithoutToggle:
                leaveTimer?.invalidate()
                leaveTimer = nil
                leaveRetries = 0
                window.cancelPendingFullScreen()
                NSApp.windows.forEach { $0.orderOut(nil) }
                canvas?.clearStage()
                canvas?.takeHome()
                log("quit: ordered out without toggleFullScreen to avoid Space collision")
            case .replyTerminate(let ok):
                if ok { canvas?.letGo() }
                NSApp.reply(toApplicationShouldTerminate: ok)
            case .requit:
                RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
            case .abortPageStays:
                leaveTimer?.invalidate()
                leaveTimer = nil
                leaveRetries = 0
                quitBy = ""
                quitAt = 0
                again = false
                if Tile.quitting {
                    _ = canvas?.comeBack()
                }
                log("quit: given up, Chrome is still in full screen")
                canvas?.showToast(Copy.Toast.pageStays)
            case .startWindDown:
                canvas?.windDown {
                    let step = quitStep(self.quitPhase, .windDownDone)
                    self.quitPhase = step.phase
                    self.runQuit(step.actions)
                }
            case .revive:
                revive()
            case .finishTerminate:
                NSApp.terminate(nil)
            case .scheduleRestart:
                guard !again else { continue }
                again = true
                log("open: reopen arrived during termination, relaunching after exit")
                if terminateRelaunchChecked {
                    spawnRestartOnce()
                }
            }
        }
    }
    /// Called when `pagesOut` fails inside `CanvasWindow.toggleFullScreen` during quit so we never bypass
    /// `DisplayGate` with `toggleNow` while Chrome still owns native full screen.
    func handleFullScreenPageStaysOnQuit() {
        let step = quitStep(quitPhase, .pageOutFinished(ok: false, fullScreen: window.styleMask.contains(.fullScreen)))
        quitPhase = step.phase
        runQuit(step.actions)
    }

    /// Pure hardware & DisplayGate guard for `leaveFullScreenWhenQuiet()`.
    /// Clamshell use (shut lid with an active external monitor) is allowed to leave full screen cleanly.
    /// Does not block on `dying` because `letGo()` stops `dropStage()` during quit and `windDown` retires old
    /// displays safely after full screen exits.
    static func canLeaveFullScreenNow(
        lidClosed: Bool, hasOutsideScreen: Bool = false, systemAsleep: Bool, mainDisplayAsleep: Bool,
        displayRemaining: Double, stageRemaining: Double
    ) -> Bool {
        !(lidClosed && !hasOutsideScreen) && !systemAsleep && !mainDisplayAsleep
            && max(displayRemaining, stageRemaining) <= 0.01
    }

    /// Waits for both `DisplayGate.remaining()` and recent `stageAt`, and gates on awake display and
    /// non-clamshell-alone lid so a hardware sleep/lid transition never overlaps `toggleFullScreen(nil)` on quit.
    private func leaveFullScreenWhenQuiet(retries: Int = 0) {
        guard leaving else { return }
        let shut = lidClosed()
        let hasOutside = outsideScreen()
        let asleep = canvas?.systemAsleep == true
        let mainAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        if (shut && !hasOutside) || asleep || mainAsleep {
            if quitPhase.macWaits || retries >= 15 {
                log("quit: display asleep or lid closed without external screen, ordering out without toggleFullScreen")
                let step = quitStep(quitPhase, .pageOutFinished(ok: false, fullScreen: true))
                if quitPhase.macWaits {
                    quitPhase = step.phase
                    runQuit(step.actions)
                } else {
                    window.orderOut(nil)
                    let exitStep = quitStep(quitPhase, .fullScreenExited)
                    quitPhase = exitStep.phase
                    runQuit(exitStep.actions)
                }
                return
            }
            log("quit: deferring full-screen exit while lid is closed or display is asleep")
            RunLoop.main.add(
                Timer(timeInterval: 1.0, repeats: false) { [weak self] _ in
                    self?.leaveFullScreenWhenQuiet(retries: retries + 1)
                }, forMode: .common)
            return
        }
        let gateWait = DisplayGate.remaining()
        let stageWait = DisplayGate.quietSeconds - (CACurrentMediaTime() - (canvas?.stageAt ?? -99))
        let rawWait = max(gateWait, stageWait)
        if !Self.canLeaveFullScreenNow(
            lidClosed: shut, hasOutsideScreen: hasOutside, systemAsleep: asleep, mainDisplayAsleep: mainAsleep,
            displayRemaining: gateWait, stageRemaining: stageWait)
        {
            let wait = min(DisplayGate.quietSeconds + 0.05, rawWait + 0.05)
            log("quit: waits \(Int(wait * 1000)) ms for the hidden display's change")
            RunLoop.main.add(
                Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                    self?.leaveFullScreenWhenQuiet(retries: retries + 1)
                }, forMode: .common)
            return
        }
        leftAt = CACurrentMediaTime()
        window.toggleFullScreen(nil)
        leaveTimeout()
    }
    private func spawnRestartOnce() {
        guard !restartSpawned else { return }
        restartSpawned = true
        startAgain()
    }
    /// Gone for you at once: no window, no Dock icon, no key taken, Chrome's windows home. The hidden displays
    /// end behind it, 2.6 s apart (Quit.swift), then the process. The process sleeps through those 8 s, and
    /// macOS takes a click on the icon to the copy that still runs.
    private func vanish() {
        launchStageGen += 1
        launchStagePending = false
        reviveResumePending = false
        fillGen += 1
        fillScheduled = false
        fillPolling = false
        pendingFillOnReturn = false
        Self.deferStageForFullScreenLaunch = false
        window.cancelPendingFullScreen()
        NSApp.windows.forEach { $0.orderOut(nil) }
        updateActivityToken()
        canvas?.clearStage()
        NSApp.setActivationPolicy(.accessory)
        onFront?(nil)
        canvas?.quitHeld()
        log("quit: off your screen \(Int((CACurrentMediaTime() - quitAt) * 1000)) ms after the ask")
        canvas?.takeHome { [weak self] in
            guard let self else { return }
            let step = quitStep(self.quitPhase, .takeHomeDone)
            self.quitPhase = step.phase
            self.runQuit(step.actions)
        }
        if canvas == nil {
            quitPhase = .terminating
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
    /// Opened again before the process ended: this copy comes back as a launch does. Not while Chrome's windows
    /// are still on their way home (takeHome): right after.
    private func revive() {
        guard let c = canvas else { return }
        leaveTimer?.invalidate()
        leaveTimer = nil
        leaveRetries = 0
        fillRetried = false
        fillGen += 1
        fillScheduled = false
        fillPolling = false
        pendingFillOnReturn = false
        window.cancelPendingFullScreen()
        quitPhase = .active
        quitBy = ""
        quitAt = 0
        NSApp.setActivationPolicy(.regular)
        let wantsFullScreen = fillsAtStart && !window.styleMask.contains(.fullScreen)
        // Defer stage swaps too when reviving with an existing stage, so a display-adapt swap never resets
        // DisplayGate in front of window.toggleFullScreen.
        Self.deferStageForFullScreenLaunch = wantsFullScreen
        // Clear Tile.quitting and re-arm visibility observers BEFORE ordering the window front so any synchronous
        // occlusion notification wakes media, refresh, and timers cleanly instead of bailing on Tile.quitting.
        let has = c.comeBack(deferStageResume: wantsFullScreen)
        window.alphaValue = 1
        let preferredScreen = window.screen.flatMap { isChukkiStage($0.displayID) ? nil : $0 }
        if let fallback = preferredScreen ?? canvasScreen() ?? NSScreen.main ?? NSScreen.screens.first {
            window.setFrame(fillsAtStart ? fallback.frame : fallback.visibleFrame, display: true)
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(c)
        NSApp.activate(ignoringOtherApps: true)
        updateActivityToken(asleep: false)
        onFront?(NSRunningApplication.current)
        _ = c.syncVisibilityState()
        log("open: back before the end, \(c.stages.isEmpty ? "no" : "the") hidden display still here")
        if wantsFullScreen {
            // Mirror startStage(): enter full screen first after one run-loop turn so .regular activation settles,
            // then create or resume the hidden stage only after windowDidEnterFullScreen + DisplayGate quiet.
            launchStageGen += 1
            let gen = launchStageGen
            launchStagePending = true
            reviveResumePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.launchStageGen == gen, !self.gone, !self.leaving else { return }
                self.fill()
            }
            scheduleLaunchStageFallback(gen: gen)
        } else {
            Self.deferStageForFullScreenLaunch = false
            reviveResumePending = false
            if !has {
                let make = { [weak self, weak c] in
                    guard let self, let c, !self.gone, !self.leaving, c.stages.isEmpty, c.dying.isEmpty else { return }
                    c.makeStage()
                }
                if DisplayGate.isQuiet() { make() } else { DisplayGate.whenQuiet(make) }
            }
        }
    }
    /// Does a start go full screen? Not before the permissions (granted): System Settings opens beside the card
    /// then.
    private var fillsAtStart: Bool {
        granted && NSScreen.screensHaveSeparateSpaces && !args.contains("--windowed")
            && Settings.shared.bool(.fullScreen)
    }
    private var fillRetried = false
    /// The canvas goes full screen, if it starts so, and never within 2.6 s of another display change.
    func fill() {
        fillGen += 1
        let gen = fillGen
        fillScheduled = true
        fillPolling = false
        DisplayGate.whenQuiet { [weak self] in
            guard let self, self.fillGen == gen else { return }
            self.fillScheduled = false
            self.fillNow(gen: gen)
        }
    }
    private func triggerPendingFillIfReady() {
        guard fillsAtStart, !gone, !leaving, !window.styleMask.contains(.fullScreen),
            window.isVisible, window.isOnActiveSpace, NSApp.activationPolicy() == .regular
        else { return }
        // Wake active 50 ms fillNow polling immediately when Space/occlusion settles instead of waiting for the next tick.
        if fillPolling {
            fillPolling = false
            fillNow(tries: 0, gen: fillGen)
            return
        }
        guard pendingFillOnReturn else { return }
        pendingFillOnReturn = false
        fill()
    }
    private func fillNow(tries: Int = 0, gen: Int) {
        guard fillGen == gen else { return }
        guard fillsAtStart, !gone, !leaving, !window.styleMask.contains(.fullScreen) else {
            fillPolling = false
            pendingFillOnReturn = false
            if launchStagePending, !gone, !leaving { scheduleDeferredLaunchStage() }
            return
        }
        // Require the window to be visible, on the active Space, and promoted to .regular before asking macOS for
        // full screen: calling toggleFullScreen while off-Space or mid-promotion fails and wastes DisplayGate.
        let ready = window.isVisible && window.isOnActiveSpace && NSApp.activationPolicy() == .regular
        guard ready else {
            if tries < 40 {
                fillPolling = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.fillNow(tries: tries + 1, gen: gen)
                }
                return
            }
            fillPolling = false
            pendingFillOnReturn = true
            log(
                "full screen: deferred until canvas returns to active Space (visible=\(window.isVisible), onSpace=\(window.isOnActiveSpace), regular=\(NSApp.activationPolicy() == .regular))"
            )
            if launchStagePending {
                scheduleDeferredLaunchStage()
            }
            return
        }
        fillGen += 1
        fillPolling = false
        pendingFillOnReturn = false
        if let s = canvasScreen(), window.screen != s {
            log(
                "launch: canvas window was on \(window.screen?.localizedName ?? "no screen"), back to \(s.localizedName)"
            )
            window.setFrame(s.frame, display: true)
        }
        window.toggleFullScreen(nil)
    }
    func leaveTimeout() {
        leaveTimer?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.leaveTimer = nil
            if self.leaving {
                let waitingForPages =
                    self.canvas?.outs.isEmpty == false || CACurrentMediaTime() - self.window.toggledAt < 1.4
                if waitingForPages, self.leaveRetries < 5 {
                    self.leaveRetries += 1
                    return self.leaveTimeout()
                    // Bounded retries so a browser page that never exits full screen cannot hang quit forever.
                }
                self.leaveRetries = 0
                log("quit: full screen exit timed out at 1.5 s")
                let step = quitStep(self.quitPhase, .fullScreenExited)
                self.quitPhase = step.phase
                self.runQuit(step.actions)
            }
        }
        leaveTimer = timer
        RunLoop.main.add(timer, forMode: .common)  // a timer: the main queue may be the one waiting
    }
    /// A launch, or the permissions came while the app runs. Enter full screen immediately via custom 0.14 s
    /// animation (< 0.2 s usable), then build virtual displays after DisplayGate's 2.6 s quiet window so display and
    /// Space transitions never overlap.
    func startStage() {
        launchStageGen += 1
        let gen = launchStageGen
        launchStagePending = true
        reviveResumePending = false
        guard fillsAtStart, !window.styleMask.contains(.fullScreen) else { return scheduleDeferredLaunchStage() }
        Self.deferStageForFullScreenLaunch = true
        if granted && !hooks && !CommandLine.arguments.contains("--selfcheck")
            && ProcessInfo.processInfo.environment["STACK_OUT"] == nil
        {
            snapshotCurrentSpaceBrowserWindows(timeout: 0.25) { [weak self] _ in
                guard let self, self.launchStageGen == gen else { return }
                self.fill()
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.launchStageGen == gen else { return }
                self.fill()
            }
        }
        scheduleLaunchStageFallback(gen: gen)
    }
    private func scheduleLaunchStageFallback(gen: Int) {
        let fallbackDelay = DisplayGate.remainingForStageLaunch() + 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + fallbackDelay) { [weak self] in
            guard let self, self.launchStageGen == gen, self.launchStagePending,
                !self.window.styleMask.contains(.fullScreen)
            else { return }
            // Never race a pending fill() quiet wait, toggleWhenQuiet wait, active fillNow poll, or non-quiet gate.
            if self.window.isWaitingForFullScreen || self.fillScheduled || self.fillPolling
                || !DisplayGate.isQuietForStageLaunch()
            {
                self.scheduleLaunchStageFallback(gen: gen)
                return
            }
            self.canvas?.onLaunchFullScreenEntered()
            self.scheduleDeferredLaunchStage()
        }
    }
    private func scheduleDeferredLaunchStage() {
        guard launchStagePending else { return }
        guard !gone, !leaving, let c = canvas else {
            Self.deferStageForFullScreenLaunch = false
            launchStagePending = false
            reviveResumePending = false
            return
        }
        guard DisplayGate.isQuietForStageLaunch() else {
            return DisplayGate.whenQuietForStageLaunch { [weak self] in self?.scheduleDeferredLaunchStage() }
        }
        // Clear the deferral flag only after DisplayGate passes, right before makeStage(), so timers never
        // launch wasted refresh() scans or early stages during the post-fullscreen quiet window.
        Self.deferStageForFullScreenLaunch = false
        let wasRevive = reviveResumePending
        launchStagePending = false
        reviveResumePending = false
        if c.stages.isEmpty {
            if c.dying.isEmpty { c.makeStage() }
            if wasRevive {
                c.lookMedia()
                c.wake()
            }
        } else if wasRevive {
            c.resumeStageAfterRevive()
        }
    }

    // Custom fast full-screen enter/exit animations keep launch usable in < 0.2 s and quit snappy in 0.14 s.
    func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? {
        window === self.window ? [window] : nil
    }
    func customWindowsToEnterFullScreen(for window: NSWindow, on screen: NSScreen) -> [NSWindow]? {
        window === self.window ? [window] : nil
    }
    func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenWithDuration duration: TimeInterval) {
        guard let screen = window.screen ?? canvasScreen() ?? NSScreen.main ?? NSScreen.screens.first else { return }
        self.window(window, startCustomAnimationToEnterFullScreenOn: screen, withDuration: duration)
    }
    func window(
        _ window: NSWindow, startCustomAnimationToEnterFullScreenOn screen: NSScreen,
        withDuration duration: TimeInterval
    ) {
        // At once: every step between the two sizes laid the whole canvas out again, and a step that came late showed
        // the last one stretched. Your windows keep their place and size on the canvas, so nothing jumps.
        window.alphaValue = 1
        window.setFrame(screen.frame, display: true)
    }
    func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? {
        window === self.window ? [window] : nil
    }
    func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {
        let target =
            (window.screen ?? canvasScreen() ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? window.frame
        guard leaving else { return window.setFrame(target, display: true) }
        NSAnimationContext.runAnimationGroup {  // a quit: it only fades
            $0.duration = min(duration, calm ? 0.05 : Self.fastFullScreenDuration)
            $0.timingFunction = easeOut
            window.animator().alphaValue = 0
        }
    }

    func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions
    ) -> NSApplication.PresentationOptions {
        window === self.window ? [.fullScreen, .autoHideMenuBar, .autoHideToolbar] : proposedOptions
    }

    // A full-screen change counts from its start as well as its end: a display change during the animation
    // overlaps it.
    func windowWillEnterFullScreen(_ n: Notification) {
        canvas?.enteringFullScreen = true
        canvas?.filling = true  // its picture before macOS takes one of the window for the way
        fillGen += 1
        fillScheduled = false
        fillPolling = false
        pendingFillOnReturn = false
        DisplayGate.markFullScreenChanged(replacing: window.toggledAt)
        // Cancel the fallback timer so didEnterFullScreen/didFailToEnterFullScreen owns launching the stage.
        launchStageGen += 1
    }
    func windowWillExitFullScreen(_ n: Notification) { DisplayGate.markChanged() }
    func windowDidEnterFullScreen(_ n: Notification) {
        canvas?.enteringFullScreen = false
        canvas?.filling = false
        fillRetried = false
        fillGen += 1
        fillScheduled = false
        fillPolling = false
        pendingFillOnReturn = false
        DisplayGate.markFullScreenChanged(replacing: window.toggledAt)
        canvas?.refreshFullScreenMenuReveal(animated: false)
        canvas?.applyTheme(animated: false)
        canvas?.syncWindowBackdrop()
        canvas?.onLaunchFullScreenEntered()
        canvas?.schedulePipsHome()
        if launchStagePending {
            scheduleDeferredLaunchStage()
        } else {
            canvas?.scheduleScreenSettle()
        }
    }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) {
        canvas?.enteringFullScreen = false
        canvas?.filling = false
        let willRetry = !fillRetried && fillsAtStart && !gone && !leaving
        log("full screen: macOS refused it\(willRetry ? ", asked once more" : "")")
        DisplayGate.markFullScreenChanged(replacing: window.toggledAt)
        if willRetry {
            fillRetried = true
            if launchStagePending {
                launchStageGen += 1
                scheduleLaunchStageFallback(gen: launchStageGen)
            }
            fill()
        } else {
            canvas?.applyTheme(animated: false)
            canvas?.onLaunchFullScreenEntered()
            if launchStagePending {
                // Only launch the stage once full-screen retries are exhausted so makeStage never collides with fill().
                scheduleDeferredLaunchStage()
            }
        }
    }
    func windowDidExitFullScreen(_ n: Notification) {
        canvas?.enteringFullScreen = false
        canvas?.filling = false
        canvas?.refreshFullScreenMenuReveal(animated: false)
        DisplayGate.markChanged()
        leaveTimer?.invalidate()
        leaveTimer = nil
        leaveRetries = 0
        if !leaving {
            window.alphaValue = 1
            canvas?.scheduleScreenSettle()
        }
        if leaving {
            log("quit: out of full screen in \(Int((CACurrentMediaTime() - leftAt) * 1000)) ms")
            let step = quitStep(quitPhase, .fullScreenExited)
            quitPhase = step.phase
            runQuit(step.actions)
        }
    }
    /// Stage Manager goes off and comes back when the app ends: at launch, and from the toast when you turned
    /// it on while the app runs (watchStageManager).
    func takeStageManager() {
        UserDefaults.standard.set(true, forKey: "stageManagerWasOn")
        stageManager(on: false, asyncSync: true)
        armStageGuard()
    }
    /// Spawns the Stage Manager crash guard off the main thread so /bin/sh launch never stalls app startup.
    private func armStageGuard() {
        guard stageGuard == nil, !stageGuardStarting else { return }
        stageGuardStarting = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pipe = guardStageManager()
            DispatchQueue.main.async {
                guard let self else { return }
                self.stageGuardStarting = false
                if !self.gone, self.stageGuard == nil { self.stageGuard = pipe }
            }
        }
    }
    func applicationWillTerminate(_ n: Notification) {
        updateActivityToken(asleep: true)
        ExtensionBridge.shared.stop()
        SmartRulesStore.shared.flush()
        IssueReportSession.cleanupAllTempDirs(forceAll: true)
        defer {
            flushLog()  // coalesced repeats + quit rows reach run.log before the process ends
            if Perf.on { Perf.shared.settle() }
        }
        canvas?.windClock?.invalidate()
        if !quitPhase.isOver {
            canvas?.letGo()
            window.orderOut(nil)
            CATransaction.flush()
            canvas?.takeHome()
            canvas?.endStage()
        }  // the Mac shuts down, and waits. Quit.swift. Off your screen first: the windows go back behind it
        terminateRelaunchChecked = true
        if again || quitPhase.openedAgain { spawnRestartOnce() }  // AppStates.swift
        defer { log("quit: gone \(Int((CACurrentMediaTime() - quitAt) * 1000)) ms after the ask") }
        guard UserDefaults.standard.bool(forKey: "stageManagerWasOn") else { return }
        stageManager(on: true)
        UserDefaults.standard.removeObject(forKey: "stageManagerWasOn")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "stageManagerBack")
        log("Stage Manager: back on, read back as \(stageManagerIsOn() ? "on" : "OFF")")
    }
    @objc func openSettings() { SettingsWindow.show() }
    /// Hides every regular app except Chukki and browsers that own live tiles (standard `hideOtherApplications`
    /// would hide Chrome too and turn every tile blank).
    @objc func hideOtherApps() {
        let myPid = getpid()
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != myPid
            && !app.isHidden && canvas?.ownsTile(app) != true
        {
            app.hide()
        }
    }
    /// Debug Mode on or off (Perf.swift): at the start and when the setting changes.
    func syncPerf() {
        Perf.shared.canvasSeen = { [weak self] in self?.canvas?.outOfSight == false }
        Perf.shared.keysWindow = { [weak self] in self?.canvas?.keysTile?.id ?? 0 }
        Perf.shared.sync(Settings.shared.bool(.debugMode))
    }
    /// Hidden, in the Dock or on another desktop.
    var awayFromYou: Bool { NSApp.isHidden || window.isMiniaturized || !window.isOnActiveSpace }
    /// You brought a browser to the front with the canvas away. The window it has in front is a tile: the canvas comes. So it
    /// does when none of its windows is on your screen (sure: they had the time to come), else you would see nothing at all.
    func browserFront(_ pid: pid_t, sure: Bool) {
        let hidden = canvas?.stageBounds ?? Area()
        axQueue.async { [weak self] in
            let f = chromeFocused(pid)
            let seen =
                !sure
                || showsWindow(
                    (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]])
                        ?? [], of: pid, notOn: hidden)
            DispatchQueue.main.async {
                guard let self, !self.gone, !self.leaving, self.awayFromYou, let v = self.canvas else { return }
                v.handleAwayBrowserActivation(pid: pid, focusedID: f, seen: seen, sure: sure)
            }
        }
    }
    /// True once `back()` has brought the canvas back: either Chukki is active, or the canvas is already on the
    /// active Space and the user moved straight into a tile or its browser (so fallback timers must not steal focus).
    static func isBackSatisfied(appActive: Bool, onActiveSpace: Bool, insideTile: Bool, familyFront: Bool) -> Bool {
        appActive || (onActiveSpace && (insideTile || familyFront))
    }
    /// The canvas comes to the front. Calling activate() three times did nothing for 28 s when another app was
    /// active, so: ask; 0.15 s later, if still not active, make it frontmost by Accessibility; 0.3 s after
    /// that, open it by Launch Services, as a Dock click does. Each step that runs writes a log row.
    @objc func back() {
        guard !gone, !leaving else { return }
        backGen += 1
        let gen = backGen
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // The two stronger steps run only if you did nothing since the ask: a click or a key in between
        // means you chose another app, and that choice stands.
        let asked = CACurrentMediaTime()
        let quiet = { [weak self] in handsOff(since: asked) && self?.canvas?.lastHand.click ?? 0 < asked }
        let satisfied = { [weak self] in
            guard let self else { return true }
            return Self.isBackSatisfied(
                appActive: NSApp.isActive, onActiveSpace: self.window.isOnActiveSpace,
                insideTile: self.canvas?.inside != nil, familyFront: self.canvas?.familyFront == true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.backGen == gen, !self.gone, !self.leaving, !satisfied(), quiet() else { return }
            let r = AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(getpid()), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            log(
                "back: activate() was refused, front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"); asked by Accessibility: \(r == .success ? "ok" : "error \(r.rawValue)")"
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.backGen == gen, !self.gone, !self.leaving else { return }
                guard !satisfied() else {
                    if NSApp.isActive { self.window.makeKeyAndOrderFront(nil) }
                    return log("back: active again by Accessibility")
                }
                guard quiet() else { return log("back: you clicked or typed since, left alone") }
                log("back: still not active, opening this app by Launch Services")
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) {
                    [weak self] _, err in
                    DispatchQueue.main.async {
                        guard let self, self.backGen == gen, !self.gone, !self.leaving else { return }
                        if !satisfied() || NSApp.isActive { self.window.makeKeyAndOrderFront(nil) }
                        let detail = err.map { "failed: \($0.localizedDescription)" } ?? "opened this app"
                        log("back: Launch Services \(detail), active \(NSApp.isActive)")
                    }
                }
            }
        }
    }
    var canvas: CanvasView? { window?.contentView as? CanvasView }
    @objc func allWindows() { if let v = canvas { v.byKey ? v.goPointed() : v.overview() } }
    @objc func goTo() { canvas?.openSwitcher() }
    @objc func historyBack() { canvas?.goHistory(-1) }
    @objc func historyForward() { canvas?.goHistory(1) }
    @objc func showShortcuts() { canvas?.openShortcuts() }
    @objc func showTour() {
        back()
        canvas?.openOnboarding()
    }
    @objc func reportIssue() {
        back()
        canvas?.openIssueReporter()
    }
    /// Settings > General > Check Permissions: the first-run card again, over the canvas.
    /// Settings > General shows the answer, and the button that updates.
    @objc func checkForUpdates() {
        SettingsWindow.show(pane: 4)
        Task { await Updates.shared.check() }
    }
    func checkPermissions() {
        back()
        canvas?.openFirstRun(asked: true)
    }
    @objc func newIncognito() {
        guard let c = canvas else { return }
        let spot = c.cam.toWorld(CGPoint(x: c.bounds.midX, y: c.bounds.midY))
        let target = NewWindowPopoverView.resolveNewWindowTarget(
            browsers: BrowserRegistry.shared.installedBrowsers(),
            focusBrowserID: c.focus?.app?.bundleIdentifier,
            focusProfile: c.focus?.profile)
        let bid = target?.bundleID ?? chromeID
        c.openWindow(browserID: bid, profile: target?.profile, incognito: true, at: spot)
    }
    @objc func closeOwnWindow() {
        if let k = NSApp.keyWindow, k !== window {
            log("close: \(k.title) by Command-W")
            k.performClose(nil)
        }
    }  // ST16: Settings only, never the canvas
    @objc func closeChromeWindow() { canvas?.requestClose(subjects) }
    @objc func moveOut() { canvas?.moveOut(subjects) }
    @objc func bringBack(_ i: Any?) {
        canvas?.bringBackItem(i)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// From your desktop, with the canvas out of sight: the windows you moved out, by name, in the Dock icon's menu.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let c = canvas, !c.movedOut.isEmpty else { return nil }
        let m = NSMenu()
        for id in c.movedOut.keys.sorted() {  // also one whose card you closed
            let i = m.addItem(
                withTitle: Copy.Strip.bringBackNamed(c.outName(id)), action: #selector(bringBack(_:)), keyEquivalent: ""
            )
            i.target = self
            i.tag = Int(id)
        }
        return m
    }
    /// Every hot key: its key code, its modifiers, its id (CanvasView.hotKey). both: the modifiers of Settings
    /// > Shortcuts. tests/offscreen/ShortcutTests.swift holds it against Copy.keys.
    static func hotKeyTable(_ both: Int) -> [(Int, Int, Int)] {
        [(kVK_Tab, optionKey, 1)]
            + [
                kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8,
                kVK_ANSI_9,
            ].enumerated().map { ($1, both, 11 + $0) }
            + [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].enumerated().map { ($1, both, 21 + $0) }
            // the 5 layouts, in Layout order
            + [kVK_ANSI_G, kVK_ANSI_P, kVK_ANSI_F, kVK_ANSI_T, kVK_ANSI_R].enumerated().map { ($1, both, 30 + $0) }
            // fan out the pile, and gather it; lock the layout, and unlock it; zen mode; split focus & swap
            + [
                (kVK_ANSI_S, both, 40), (kVK_ANSI_D, both, 41), (kVK_ANSI_X, both, 42),
                (kVK_ANSI_L, both, 58), (kVK_ANSI_Z, both, 59),
                (kVK_ANSI_Backslash, both, 44),
                (kVK_ANSI_L, both | shiftKey, 45),
                (kVK_ANSI_R, both | shiftKey, 46),
                (kVK_ANSI_4, both | shiftKey, 47),
                (kVK_ANSI_5, both | shiftKey, 48),
                (kVK_ANSI_O, both | shiftKey, 49),
                (kVK_ANSI_D, both | shiftKey, 39),
            ]
            + [
                (kVK_ANSI_LeftBracket, both, 50), (kVK_ANSI_RightBracket, both, 51), (kVK_ANSI_K, both, 52),
                (kVK_ANSI_J, both, 43), (kVK_ANSI_Slash, both, 53), (kVK_ANSI_Grave, both, 54), (kVK_ANSI_V, both, 56),
                (kVK_Return, both, 57),
            ]  // back, forward, the switcher, the shortcut sheet, the last window, the playing video, focus
            + Self.menuKeys.enumerated().map { ($1.code, both, 60 + $0) }
    }
    /// Hot keys that do what their menu item does (Copy.keys has the letter each shows): from id 60 on, in this order.
    static let menuKeys: [(code: Int, id: String, act: Selector)] = [
        (kVK_ANSI_O, "moveOut", #selector(moveOut)), (kVK_ANSI_B, "bringBack", #selector(bringBack(_:))),
        (kVK_ANSI_N, "rename", #selector(renameFocus)), (kVK_ANSI_W, "closeWindow", #selector(closeChromeWindow)),
        (kVK_ANSI_E, "share", #selector(shareLink)), (kVK_ANSI_M, "stackPicks", #selector(stackPicks)),
        (kVK_ANSI_U, "unstack", #selector(unstackItem)), (kVK_ANSI_Y, "playVideo", #selector(playVideo)),
        (kVK_ANSI_C, "miniVideo", #selector(toggleMini)), (kVK_ANSI_H, "conceal", #selector(concealThis)),
    ]
    /// What a command of the menu bar acts on: the selected windows, else the one you point at (a key), else
    /// the one with the keyboard.
    var subjects: [Tile] { canvas.map { v in v.chosen.isEmpty ? v.aimed.map { [$0] } ?? [] : v.picks } ?? [] }
    @objc func reopen() { canvas?.reopenClosed() }
    @objc func copyLink() { canvas?.copyLinks(subjects) }
    @objc func concealThis() { canvas?.toggleConcealed(subjects) }
    @objc func screenshotWindow() { canvas?.captureWindowScreenshot(for: subjects.first) }
    @objc func screenshotPrimaryScreen() { canvas?.captureScreenScreenshot() }
    @objc func toggleRecordWindow() { canvas?.toggleWindowRecording(for: subjects.first) }
    @objc func ocrWindowMenuItem() { canvas?.ocrWindowText(for: subjects.first) }
    @objc func shareLink() {
        if let v = canvas {
            let s = subjects
            v.leaveTile()
            v.share(s)
        }
    }  // the pointer comes out: the menu opens on the canvas
    @objc func deselectAll() { canvas?.choose([]) }
    @objc func stackPicks() { canvas?.stackPicks() }
    @objc func goVideo() { canvas?.goVideo() }
    @objc func playVideo() { canvas?.playPauseVideo() }
    @objc func arrangeItem(_ i: NSMenuItem) {
        guard Layout.allCases.indices.contains(i.tag) else { return }
        canvas?.arrange(Layout.allCases[i.tag])
    }
    @objc func lockItem() { canvas?.toggleLock() }
    @objc func toggleZen() { canvas?.toggleZenMode() }
    @objc func splitFocusItem() { canvas?.focusSplitPair() }
    @objc func splitLastItem() { canvas?.toggleSplitWithLast() }
    @objc func swapSplitItem() { canvas?.swapSplitPair() }
    @objc func toggleLinkedScrollItem() { _ = canvas?.toggleLinkedScroll() }
    @objc func reloadBothItem() { canvas?.reloadBothSplitPanes() }
    @objc func toggleFilterLensesItem() { canvas?.toggleFilterLensBar() }
    @objc func showScenes() { canvas?.openScenes() }
    @objc func applySmartRulesItem() { canvas?.applySmartRules(interactive: true) }
    @objc func fanItem() {
        if let v = canvas {
            v.leaveTile()
            if v.fan != nil { v.gather() } else if let t = v.keyPile() { v.fanOut(t) }
        }
    }
    @objc func takeOutItem() { canvas.map { v in v.aimed.map(v.takeOut) } }
    @objc func unstackItem() {
        if let v = canvas, let t = v.keyPile() {
            v.leaveTile()
            v.unstack(t)
        }
    }
    @objc func undo(_ s: Any?) { window.undoManager?.undo() }
    @objc func redo(_ s: Any?) { window.undoManager?.redo() }
    // Off, or the theme's own grid
    @objc func toggleGrid() { Settings.shared.set(.gridStyle, Settings.shared.gridStyle == .off ? "" : "Off") }
    @objc func toggleSnap() { Settings.shared.set(.snapGrid, !Settings.shared.bool(.snapGrid)) }
    @objc func toggleMini() {
        if let p = canvas?.pip, canvas?.miniClosed.contains(p.id) == true {
            canvas?.miniClosed.remove(p.id)
            canvas?.settled = false
            canvas?.wake()
            return
        }
        let next = !Settings.shared.bool(.miniVideo)
        Settings.shared.set(.miniVideo, next)
        if next { canvas?.miniClosed.removeAll() }
        canvas?.settled = false
    }
    @objc func toggleMeter() { canvas?.toggleMeter() }
    @objc func toggleGuides() { Settings.shared.set(.guides, !Settings.shared.bool(.guides)) }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        // as hotKey: no key of the menu bar acts while you hold a window, an edge or a zone
        if let c = canvas, c.drag != nil || c.resizing != nil || c.isDraggingZone { return false }
        let s = Settings.shared
        let u = window?.undoManager
        switch i.action {
        case #selector(undo(_:)):
            i.title = u?.undoMenuItemTitle ?? Copy.key("undo").title
            return u?.canUndo == true  // "Undo Move", "Undo Arrange"
        case #selector(redo(_:)):
            i.title = u?.redoMenuItemTitle ?? Copy.key("redo").title
            return u?.canRedo == true
        case #selector(focusThis): i.title = canvas?.full != nil ? Copy.Tip.exitFocusTitle : Copy.key("focus").title
        case #selector(closeChromeWindow):
            i.title = Copy.Strip.close(max(subjects.count, 1))
            return !subjects.isEmpty
        case #selector(moveOut):
            i.title = Copy.Strip.moveOut(max(subjects.count, 1))
            return !subjects.isEmpty
        case #selector(bringBack(_:)) where i.tag != 0: return true
        case #selector(bringBack(_:)):
            let n = canvas?.movedOut.count ?? 0
            i.title = Copy.Strip.bringBack(max(n, 1))
            return n > 0
        case #selector(concealThis):
            let s = subjects
            i.title =
                canvas.map { !s.isEmpty && s.allSatisfy($0.isConcealed) } == true
                ? Copy.Strip.reveal : Copy.Strip.conceal
            return !s.isEmpty
        case #selector(copyLink):
            i.title = Copy.Strip.copyLink(max(subjects.count, 1))
            return !subjects.isEmpty
        case #selector(shareLink): return !subjects.isEmpty
        case #selector(screenshotWindow): return canvas?.targetForCapture(explicit: subjects.first) != nil
        case #selector(screenshotPrimaryScreen): return canvas != nil
        case #selector(ocrWindowMenuItem): return canvas?.targetForCapture(explicit: subjects.first) != nil
        case #selector(toggleRecordWindow):
            let recording = canvas?.isRecordingWindow == true
            i.title = recording ? Copy.Capture.stopRecording : Copy.key("recordVideo").title
            return recording || canvas?.targetForCapture(explicit: subjects.first) != nil
        case #selector(deselectAll): return canvas?.chosen.isEmpty == false
        case #selector(stackPicks): return canvas.map { $0.chosen.count > 1 && $0.pickedStack == nil } ?? false
        case #selector(goVideo): return canvas?.videoTile != nil
        case #selector(playVideo): return canvas.map { $0.mini != nil || $0.videoTrack != nil } ?? false
        case #selector(renameFocus): return !subjects.isEmpty
        case #selector(historyBack): return canvas?.canGo(-1) == true
        case #selector(historyForward): return canvas?.canGo(1) == true
        case #selector(toggleGrid): i.state = s.gridStyle != .off ? .on : .off
        case #selector(toggleSnap): i.state = s.bool(.snapGrid) ? .on : .off
        case #selector(toggleMeter):
            i.state = canvas?.fpsBox != nil ? .on : .off
            i.isHidden = !s.bool(.debugMode) && canvas?.fpsBox == nil
            return s.bool(.debugMode) || canvas?.fpsBox != nil
        case #selector(toggleMini): i.state = s.bool(.miniVideo) ? .on : .off
        case #selector(toggleGuides): i.state = s.bool(.guides) ? .on : .off
        case #selector(fanItem): return canvas.map { $0.fan != nil || $0.keyPile() != nil } ?? false
        case #selector(unstackItem):
            let t = canvas?.keyPile()
            i.title = t.flatMap { canvas?.apart($0) } ?? Copy.Strip.unstack
            return t != nil
        case #selector(takeOutItem): return canvas.map { v in v.aimed.flatMap(v.pile)?.count ?? 0 > 2 } ?? false
        case #selector(swapSplitItem): return canvas?.aimedSplit != nil
        case #selector(splitFocusItem):
            if canvas?.splitPair != nil {
                i.title = Copy.Strip.leaveSplit
            } else if canvas?.chosen.count == 2 {
                i.title =
                    canvas?.pickedStack.map { canvas?.split(of: $0) != nil } == true
                    ? Copy.Strip.openSplit : Copy.Strip.split
            } else {
                i.title = Copy.key("splitFocus").title
            }
        case #selector(splitLastItem):
            return canvas.map { $0.splitPair != nil || $0.ordered.count >= 2 } ?? false
        case #selector(toggleLinkedScrollItem):
            i.state = canvas?.linkedScrollEnabled == true ? .on : .off
            return canvas?.splitPair != nil
        case #selector(reloadBothItem):
            return canvas?.splitPair != nil
        case #selector(toggleFilterLensesItem):
            i.state = canvas?.filterLensBar != nil ? .on : .off
        case #selector(toggleZen):
            i.state = canvas?.zenActive == true ? .on : .off
        default: break
        }
        return true
    }
    @objc func newWindow() {
        guard let c = canvas else { return }
        let center = CGPoint(x: c.bounds.midX, y: c.bounds.midY)
        let spot = c.cam.toWorld(center)
        if let target = NewWindowPopoverView.resolveNewWindowTarget(
            browsers: BrowserRegistry.shared.installedBrowsers(),
            focusBrowserID: c.focus?.app?.bundleIdentifier,
            focusProfile: c.focus?.profile,
            fixedProfile: Settings.shared.string(.newWindowProfile))
        {
            c.openWindow(browserID: target.bundleID, profile: target.profile, incognito: false, at: spot)
        } else {
            c.askNewWindow(at: center)
        }
    }
    @objc func zoomIn() { canvas?.zoom(by: 1.4) }
    @objc func zoomOut() { canvas?.zoom(by: 1 / 1.4) }
    @objc func fitFocus() { canvas?.fitFocus() }
    @objc func focusThis() { canvas?.hotKey(57) }
    @objc func renameFocus() {
        if let v = canvas, let t = subjects.first {
            v.leaveTile()
            v.rename(t)
        }
    }
    @objc func jumpItem(_ i: NSMenuItem) {
        if let v = canvas, let t = v.tiles[CGWindowID(i.tag)] {
            v.leaveTile()
            v.jump(to: t)
        }
    }
    func menuNeedsUpdate(_ m: NSMenu) {
        let mods: NSEvent.ModifierFlags =
            Settings.shared.effectiveWithCommand ? [.control, .option, .command] : [.control, .option]
        switch m.title {
        case Copy.Menu.colour:
            m.removeAllItems()
            canvas.map { v in v.colourItems(for: subjects.first).forEach(m.addItem) }
        case Copy.Strip.stackWith, Copy.Strip.splitWith, Copy.Strip.swapWith:
            m.removeAllItems()
            let act =
                m.title == Copy.Strip.swapWith
                ? #selector(CanvasView.swapWithItem(_:))
                : m.title == Copy.Strip.splitWith
                    ? #selector(CanvasView.splitWithItem(_:)) : #selector(CanvasView.stackWithItem(_:))
            // no window targeted: "No Window"
            canvas.map { v in subjects.first.map { v.stackItems(for: $0, act) } ?? v.colourItems(for: nil) }?
                .forEach(m.addItem)
        default:  // Window
            let none = NSMenu(title: Copy.Strip.sizes)
            canvas?.colourItems(for: nil).forEach(none.addItem)  // no window targeted: "No Window"
            m.items.first { $0.title == Copy.Strip.sizes }?.submenu =
                canvas.flatMap { v in subjects.first.map(v.sizeMenu) } ?? none
            for i in m.items where i.action == #selector(jumpItem(_:)) { m.removeItem(i) }
            for t in canvas?.ordered ?? [] {
                let raw = (canvas?.baseName(t) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let title = raw.isEmpty ? Copy.Strip.fallback(t.number) : String(raw.prefix(70))
                let i = m.addItem(
                    withTitle: title,
                    action: #selector(jumpItem(_:)), keyEquivalent: t.number <= 9 ? "\(t.number)" : "")
                i.keyEquivalentModifierMask = mods
                i.tag = Int(t.id)
                i.target = self
            }
        }
    }
    /// Not the window list at once: a click on a title brings this app to the front, so the window server
    /// listed every window and Chrome answered for each of its own in the first frames of that zoom or drag (9
    /// late frames in one drag).
    func applicationDidBecomeActive(_ n: Notification) {
        SystemPrefsCache.refreshAsync(force: true) { [weak self] in
            self?.syncHotKeys()
        }
        syncHotKeys()
        triggerPendingFillIfReady()
        canvas?.retryAccess()
        canvas?.consumePendingHandoff()
        canvas?.resumeTile()
        restoreCanvasFocusAnchorIfFree()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.gone, !self.leaving else { return }
            self.canvas?.lookWindows()
        }
    }
    func windowDidBecomeKey(_ n: Notification) {
        guard n.object as? NSWindow === window else { return }
        restoreCanvasFocusAnchorIfFree()
    }
    func windowDidResignKey(_ n: Notification) {
        guard n.object as? NSWindow === window else { return }
        canvas?.systemPanelAt = 0
    }
    /// Restores the `away` anchor when returning from Spotlight, Raycast, or Mission Control via Escape so
    /// scrolling over a focused or Near-Full tile stays inside the page instead of panning the canvas.
    private func restoreCanvasFocusAnchorIfFree() {
        guard let v = canvas,
            CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: v.hold == .free,
                onActiveSpace: window.isOnActiveSpace,
                modalOpen: v.modal != nil,
                lockedOrSaver: v.isLockedOrSaver,
                shotCornerActive: v.shotCornerActive,
                now: CACurrentMediaTime(),
                shotGuardUntil: v.shotGuardUntil,
                systemPanelAt: v.systemPanelAt,
                systemKeysHeld: systemKeysDown(),
                shotKeysHeld: shotKeysDown())
        else { return }
        v.restoreFocusAnchorIfNeeded(reactivate: false)
    }
    /// The system can close the canvas window during a lock or display change. Only an explicit close quits;
    /// any other close leaves the app running so a Dock click reopens the canvas (keeping Settings alive would
    /// otherwise strand captures and the hidden display with no canvas window).
    func windowShouldClose(_ w: NSWindow) -> Bool {
        if quitBy.isEmpty { quitBy = "the canvas window closing" }
        NSApp.terminate(nil)
        return false
    }  // only the close button and Command-W ask this; a close by code does not
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool {
        if !Tile.quitting, !gone, !leaving {
            log("canvas window closed, not by you: the app stays, the Dock icon shows it again")
        }
        return false
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if quitPhase.isOver {
            let step = quitStep(quitPhase, .reopen(windingDown: false, restarting: again))
            quitPhase = step.phase
            runQuit(step.actions)
            return false
        }
        if leaving || gone, !quitPhase.macWaits, !again {
            let step = quitStep(quitPhase, .reopen(windingDown: canvas?.windClock != nil, restarting: again))
            quitPhase = step.phase
            runQuit(step.actions)
            return false
        }
        if !window.isVisible {
            log("canvas window shown again from the Dock")
            window.alphaValue = 1
            window.makeKeyAndOrderFront(nil)
        } else if !window.isOnActiveSpace {
            back()  // this app is in front already, so macOS changes no desktop by itself
        }
        return true
    }
}
