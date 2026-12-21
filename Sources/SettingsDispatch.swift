// Exhaustive settings dispatch for CanvasView, keeping theme painting (Backgrounds.swift) separate from feature wiring.
import AppKit

extension CanvasView {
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
        // a picture that failed (Glass) is tried again when you pick a theme. The pour starts at the
        // pointer: on the swatch, when you clicked one
        case .theme:
            if picture == nil {
                picKey = nil
                picWanted = nil
            }
            // the stage's floor shows in a focused tile's clear corners (a part of the stage)
            floors.forEach { $0.backgroundColor = Tokens.placeholder(light: s.theme.light) }
            // The tile's own colour shows in a window picture's clear corners.
            for t in tiles.values { t.layer.backgroundColor = Tokens.placeholder(light: s.theme.light).cgColor }
            if s.theme.name == "Glass" {
                wallStale = true
                picKey = nil
                picWanted = nil
            }
            if SettingsWindow.window?.isKeyWindow == true, let w = window {
                let p = convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                pourAt = CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
            }
            hideBars()
            hideHead()
            applyTheme()
        case .gridStyle, .depth, .halftoneAt, .halftoneCell:
            applyTheme()
        case .gradient:
            paintShade()
            applyTheme(animated: false)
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
        case .liveWindows:
            setLive()
        case .playBar:
            layoutPlay()
        case .equalizer, .eqLook, .eqSmall, .eqColours:
            playBar?.restyle()
            if pickBar != nil { layoutPickBar() }
        case .batterySaver:
            settled = false
        case .hotKeyMods:
            toolTips()
            if coach != nil { showCoach() }
            switcher?.filter()
        // Handled by AppDelegate, read directly on demand, or applied when opening windows/panels:
        case .snapGrid, .guides, .miniVideo, .newWindowProfile, .fullScreen, .openAtLogin, .updates, .haptics,
            .clickFocus, .ripple, .saverEvery, .browserEngines, .extensionBridge, .switcherScope, .switcherTabs,
            .autoStackMedia, .autoStackDomain, .autoColorProfile:
            break
        }
    }
}
