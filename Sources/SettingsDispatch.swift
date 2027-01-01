// Exhaustive settings dispatch for CanvasView, keeping theme painting (Backgrounds.swift) separate from feature wiring.
import AppKit

private var bgDebounceWork: [ObjectIdentifier: DispatchWorkItem] = [:]

extension CanvasView {
    /// Coalesces continuous slider drags (`gradient`, `bgLightAngle`) so theme re-baking runs at ~30 Hz instead of
    /// every event step.
    private func scheduleThemeDebounced(_ wait: Double = 0.033) {
        let key = ObjectIdentifier(self)
        guard bgDebounceWork[key] == nil else { return }  // it reads the newest value when it runs
        let work = DispatchWorkItem { [weak self] in
            bgDebounceWork.removeValue(forKey: key)
            guard let self, !Tile.quitting else { return }
            self.paintShade()
            self.applyTheme(animated: false)
        }
        bgDebounceWork[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Routes a Settings notification to either a dynamic theme-tint key or an exhaustive `SettingKey` switch.
    func settingChanged(_ rawKey: String) {
        if rawKey.hasPrefix(Settings.tints) {
            paintShade()
            applyTheme(animated: false)
            return
        }
        guard let key = SettingKey(rawValue: rawKey) else { return }
        settingChanged(key)
    }

    func settingChanged(_ key: SettingKey) {
        let s = Settings.shared
        switch key {
        // a picture that failed (Desktop) is tried again when you pick a theme. The pour starts at the
        // pointer: on the swatch, when you clicked one
        case .theme:
            if picture == nil {
                picKey = nil
                picWanted = nil
            }
            if let key = picKey, key.hasPrefix("custom:"), !s.theme.isCustom || !key.hasPrefix(s.theme.name + " ") {
                picture = nil
                picKey = nil
                picWanted = nil
            }
            // the stage's floor shows in a focused tile's clear corners (a part of the stage)
            let floorColor = Tokens.placeholder(light: s.theme.light)
            floors.forEach {
                $0.backgroundColor = floorColor
                $0.contentView?.layer?.backgroundColor = floorColor.cgColor
            }
            // Only empty placeholder tiles keep a solid background colour; live tiles stay clear once a picture lands.
            for t in tiles.values
            where t.layer.contents == nil && !(bg.isHidden && (splitPair == nil ? t === focus : inSplit(t))) {
                t.layer.backgroundColor = floorColor.cgColor
            }
            if SettingsWindow.window?.isKeyWindow == true, let w = window {
                let p = convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                pourAt = CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
            }
            hideHead()
            applyTheme()
        case .depth:
            Backgrounds.syncParallaxSettings()
            applyTheme()
        case .gridStyle, .halftoneAt, .halftoneCell, .finish:
            applyTheme()
        case .seeThrough:
            layGlass()
        case .glassStrength:
            layGlass()  // real glass follows the slider at once; its picture, which you do not see then, can wait
            scheduleThemeDebounced(glassOn ? 0.5 : 0.033)
        case .bgParallax:
            Backgrounds.syncParallaxSettings()
            layoutDepth()
        case .bgVariant:
            // picKey encodes variant and light angle, so applyTheme re-bakes only when either actually changed.
            applyTheme(animated: false)
        case .gradient, .bgLightAngle, .glassTint:
            scheduleThemeDebounced()
        case .motion:
            applyTheme(animated: false)
            playBar?.hear()
        case .showMap:
            if !s.bool(.showMap) {
                map?.isHidden = true
                map?.alphaValue = 0
            } else {
                layoutMap()
                shapeMap()
                fadeBars()
            }
            layoutShelf()
        case .mapOpen:
            overMap(nil)
        case .focusBackdrop:
            updateNearShade()
        case .clock:
            layoutClock()
        case .toolbarPlace:
            layoutToolbar()
            layoutClock()
            layoutZen()
            fadeBars()
            if pickBar != nil { layoutPickBar() }
        case .topGrabber:
            syncFocusGrabber()
            splitSeam?.syncTopCapVisibility()
            layoutCaptureOverlays()
        case .liveWindows:
            setLiveNow()
        case .playBar:
            syncMediaTracking()
            if needsMediaTracking { lookMedia(force: true) }
            layoutPlay()
        case .equalizer, .eqLook, .eqSmall, .eqColours:
            if !Equalizer.isOn { playBar?.eq.end() }
            playBar?.restyle()
            if pickBar != nil { layoutPickBar() }
        case .batterySaver:
            settled = false
        case .lastLayout:
            let next = Layout(rawValue: s.string(.lastLayout)) ?? .fill
            if lastLayout != next {
                lastLayout = next
                toolTips()
            }
        case .hotKeyMods:
            toolTips()
            if coach != nil { showCoach() }
            switcher?.filter()
        case .browserEngines, .disabledBrowsers:
            // Rescue any staged windows belonging to a newly disabled browser back onto the visible screen
            // so turning a browser off never strands its real windows on a hidden display.
            let drop = tiles.values.filter { t in
                guard !isCompanionTile(t), let bid = t.app?.bundleIdentifier else { return false }
                return !BrowserRegistry.shared.isSupported(
                    bundleID: bid, executable: t.app?.executableURL?.lastPathComponent)
            }
            if !drop.isEmpty {
                let home = canvasScreen().map { flipY($0.visibleFrame) }
                for (i, t) in drop.enumerated() {
                    if t.staged, let ax = t.ax, let home {
                        let offset = CGFloat(i % 8) * 24
                        let spot = CGPoint(x: home.minX + 60 + offset, y: home.minY + 60 + offset)
                        axQueue.async { axSet(ax, at: spot) }
                    }
                    if full?.id == t.id { endFull() }
                    if focus === t { focus = nil }
                    chosen.remove(t.id)
                    forget(t)
                }
            }
            if newWindowPopover != nil { closeNewWindowPopover(animated: false) }
            lookDue = true
            soundWatch?.lookAgain()
            browserProfilesAt = 0
            askAllBrowserProfiles()
            refresh()
        case .canvasApps:
            let opted = CompanionAppStore.shared.optedInBundleIDs
            let pulled = CompanionAppStore.shared.pulledWindowIDs
            let drop = tiles.values.filter { t in
                guard let bid = t.app?.bundleIdentifier, !t.isWeb,
                    BrowserRegistry.shared.anyAdapter(
                        for: bid, executable: t.app?.executableURL?.lastPathComponent) == nil
                else { return false }
                return !opted.contains(bid) && !pulled.contains(t.id)
            }
            if !drop.isEmpty {
                let home = canvasScreen().map { flipY($0.visibleFrame) }
                for (i, t) in drop.enumerated() {
                    if t.staged, let ax = t.ax, let home {
                        let offset = CGFloat(i % 8) * 24
                        let spot = CGPoint(x: home.minX + 60 + offset, y: home.minY + 60 + offset)
                        axQueue.async { axSet(ax, at: spot) }
                    }
                    if full?.id == t.id { endFull() }
                    if focus === t { focus = nil }
                    chosen.remove(t.id)
                    forget(t)
                }
            }
            lookDue = true
            refresh()
        case .miniVideo:
            if s.bool(.miniVideo) { miniClosed.removeAll() }
            syncMediaTracking()
            if needsMediaTracking { lookMedia(force: true) }
            settled = false
            updateMini()
        case .debugMode:
            if !s.bool(.debugMode), fpsBox != nil { toggleMeter() }
        // Handled by AppDelegate, read directly on demand, or applied when opening windows/panels:
        case .snapGrid, .guides, .newWindowProfile, .confirmCloseMultiTab, .fullScreen, .openAtLogin, .updates,
            .haptics,
            .clickFocus, .ripple, .saverEvery, .extensionBridge, .switcherScope, .switcherTabs,
            .autoStackMedia, .autoStackDomain, .autoColorProfile,
            .introSeen, .firstRunHintSeen, .soundFX, .soundVolume, .autoRescueDRM,
            .captureFolder, .captureCopyClipboard, .captureVideoFPS, .captureIncludePointer:
            break
        }
    }
}
