// Settings: the controls of DESIGN.md section 7, smart multi-browser defaults, multimodal feedback, background depth
// tuning, and Halftone's light (halftoneAt) and cell (halftoneCell) in UserDefaults, one way to change them, one
// notification when one changed.
import AppKit
import IOKit.ps
import ServiceManagement

/// Typed settings keys so listeners and callers cannot silently mismatch string names.
enum SettingKey: String, CaseIterable {
    case theme, gradient, gridStyle, depth, motion, snapGrid, guides, miniVideo, newWindowProfile,
        confirmCloseMultiTab, fullScreen
    case hotKeyMods, batterySaver, openAtLogin, updates, haptics, liveWindows, clock, showMap, mapOpen, clickFocus,
        ripple
    case focusBackdrop, finish, glassStrength, glassTint, seeThrough
    case halftoneAt, halftoneCell, playBar, equalizer, eqLook, eqSmall, eqColours, saverEvery, toolbarPlace, topGrabber
    case browserEngines, disabledBrowsers, extensionBridge, switcherScope, switcherTabs
    case autoStackMedia, autoStackDomain, autoColorProfile
    case introSeen, firstRunHintSeen, soundFX, soundVolume, bgParallax, bgVariant, bgLightAngle, autoRescueDRM
    case debugMode, lastLayout
    case captureFolder, captureCopyClipboard, captureVideoFPS, captureIncludePointer
    case canvasApps
}

final class Settings: ObservableObject {
    static let changed = Notification.Name("chukki.settingsChanged")  // userInfo["key"]: which one
    static let shared = Settings(.standard)
    // gridStyle "" = the theme's own grid. newWindowProfile "" = Ask each time.
    // browserEngines defaults to "All" so Chrome, Safari, Firefox, and every installed supported browser work out of
    // the box while Chrome stays the primary default launcher choice.
    static let defaults: [String: Any] = [
        "theme": "Chukki", "gradient": Gradient.dusk.text, "gridStyle": "", "depth": true, "motion": true,
        "snapGrid": true, "guides": true, "miniVideo": true,
        "newWindowProfile": "", "confirmCloseMultiTab": true, "fullScreen": true,
        "hotKeyMods": NSWorkspace.shared.isVoiceOverEnabled ? "Control-Option-Command" : "Control-Option",
        // VoiceOver owns Control-Option. register(defaults:) fills only unset keys, so a choice made in
        // Settings stays.
        "batterySaver": "Auto", "openAtLogin": false, "updates": true,
        "haptics": "Snaps", "soundFX": "Off", "soundVolume": "70",
        "liveWindows": "2", "clock": false, "showMap": false, "mapOpen": false, "clickFocus": false,
        "focusBackdrop": "Dim", "finish": Finish.sharp.rawValue, "glassStrength": "50", "glassTint": "0",
        "seeThrough": false, "ripple": false,
        "bgParallax": "60", "bgVariant": "0", "bgLightAngle": "",
        "halftoneAt": "0,0", "halftoneCell": "Small",
        "playBar": true, "equalizer": false, "eqLook": Look.mirror.rawValue, "eqSmall": SmallLook.bars.rawValue,
        "eqColours": Inks.cover.rawValue, "saverEvery": "60", "toolbarPlace": "Top", "topGrabber": true,
        "browserEngines": "All",
        "disabledBrowsers": "",
        "extensionBridge": false, "switcherScope": "All", "switcherTabs": false,
        "autoStackMedia": false, "autoStackDomain": false, "autoColorProfile": false,
        "autoRescueDRM": false, "introSeen": false, "firstRunHintSeen": false, "debugMode": false,
        "lastLayout": Layout.fill.rawValue,
        "captureFolder": "", "captureCopyClipboard": true, "captureVideoFPS": "60", "captureIncludePointer": false,
        "canvasApps": "",
            // PlayBar.swift, Equalizer.swift, Saver.swift. halftoneAt: Halftone's light, "x,y" in 0...1 of the
            // view from its top left (no control: a click sets it)
    ]
    /// Your own colours of a theme, "#1C070C,#3E101A,#F0B08C" (Theme.colours); "" = the theme's. One key per
    /// theme, so each keeps its own.
    static let tints = "themeColours"
    static func tintKey(_ t: Theme) -> String { tints + t.name }
    static let feels = ["All", "Snaps", "Off"]  // haptics and soundFX
    static let mods = ["Control-Option", "Control-Option-Command"]
    // liveWindows: the parts of the hidden display; each costs WindowServer about 240 MB, a change takes some seconds
    // (setLive)
    static let lives = ["1", "2", "4"]
    static let everies = ["15", "30", "60"]  // saverEvery: seconds
    static let batterySaverModes = ["Auto", "On Battery", "Off"]
    static let captureFPSOptions = ["30", "60"]
    static let toolbarPlaces = ["Top", "Left"]  // Top stays clear of the macOS Dock and vertical tabs
    static let focusBackdrops = ["Blur", "Dim", "Canvas"]
    static let browserEngineOptions = ["Chromium", "Chromium+Safari", "All"]
    static let switcherScopes = ["All", "Windows", "Tabs"]
    // halftoneCell: points per cell of the dither. Small (1 pt, 2 device pixels) is the default; Large is the 3
    // points it had before the setting
    static let cells = ["Small": CGFloat(1), "Medium": 2, "Large": 3]
    static let looks: [String: [String]] = [
        "halftoneCell": ["Small", "Medium", "Large"], "eqLook": Look.allCases.map(\.rawValue),
        "eqSmall": SmallLook.allCases.map(\.rawValue), "eqColours": Inks.allCases.map(\.rawValue),
        "soundFX": feels, "haptics": feels, "toolbarPlace": toolbarPlaces, "focusBackdrop": focusBackdrops,
        "finish": Finish.allCases.map(\.rawValue),
        "browserEngines": browserEngineOptions, "switcherScope": switcherScopes, "liveWindows": lives,
        "saverEvery": everies, "hotKeyMods": mods, "batterySaver": batterySaverModes,
        "lastLayout": Layout.allCases.map(\.rawValue), "captureVideoFPS": captureFPSOptions,
    ]
    let d: UserDefaults
    @Published var loginError = ""  // the system's answer when Open at login could not be set; shown under the control
    // Desktop could not read the desktop picture and shows Graphite: said under the swatches
    @Published var deskNote = ""
    init(_ d: UserDefaults) {
        self.d = d
        d.register(defaults: Settings.defaults)
        // Glass was a theme of its own: the desktop picture, blurred, under dots
        if d.string(forKey: "theme") == "Glass" {
            if string(.gridStyle).isEmpty { d.set(GridStyle.dots.rawValue, forKey: "gridStyle") }
            d.set(Finish.frosted.rawValue, forKey: "finish")
            d.set("Desktop", forKey: "theme")
        }
        // Removed photo/3D worlds migrate cleanly to Graphite on load.
        if let rawTheme = d.string(forKey: "theme")?.lowercased(),
            let survivor = Theme.renamed[rawTheme], rawTheme != "glass"
        {
            d.set(survivor, forKey: "theme")
        }
        // Legacy boolean batterySaver migrates to "Auto" (was on) or "Off" (was explicitly off).
        if let rawBattery = d.object(forKey: "batterySaver"),
            CFGetTypeID(rawBattery as CFTypeRef) == CFBooleanGetTypeID(),
            let legacyOn = rawBattery as? Bool
        {
            d.set(legacyOn ? "Auto" : "Off", forKey: "batterySaver")
        }
    }
    // theme is read from main and background queues: guard worn cache against concurrent mutation
    private let wornLock = NSLock()
    private var worn = (key: "", theme: Theme.all[0])
    private var removingCustomID: String?

    /// The desktop picture is a light one: kept, so the text is right before the picture is there at the next start.
    static let deskLight = "desktopIsLight"
    var theme: Theme {
        let t = Theme.named(d.string(forKey: "theme"))
        if t.isDesktop { return Theme.desktop(light: d.bool(forKey: Settings.deskLight)) }
        let c = string(Settings.tintKey(t))
        let key = t.name + c
        if c.isEmpty { return t }
        wornLock.lock()
        defer { wornLock.unlock() }
        if worn.key != key { worn = (key, wear(t)) }
        return worn.theme
    }
    /// The colours in a theme's wells: yours, else its own.
    func wells(_ t: Theme) -> [NSColor] {
        let c = string(Settings.tintKey(t)).split(separator: ",").compactMap { colour(String($0)) }
        return c.count == t.colours.count ? c : t.colours
    }
    func wear(_ t: Theme) -> Theme { string(Settings.tintKey(t)).isEmpty ? t : t.wearing(wells(t)) }
    /// Sharp for a theme that shows no picture.
    var finish: Finish {
        // the setting first: it is Sharp for most, and the theme costs more to read
        guard let f = Finish(rawValue: string(.finish)), f != .sharp, theme.supportsFinish else { return .sharp }
        return f
    }
    /// How strong the glass blurs, in points, and its tint over what text needs, 0...1. Strength 50 is the finish as
    /// it is meant, 100 twice that.
    var glassBlur: CGFloat { max(1, (finish == .clear ? 12 : 48) * share(.glassStrength) * 2) }
    var glassTint: CGFloat { share(.glassTint) }
    private func share(_ k: SettingKey) -> CGFloat { CGFloat(Int(string(k)) ?? 0) / 100 }
    var gridStyle: GridStyle { theme.gridStyle(string("gridStyle").isEmpty ? nil : string("gridStyle")) }
    var gradient: Gradient { Gradient(string("gradient")) }
    var halftoneCell: CGFloat { Settings.cells[string("halftoneCell")] ?? 1 }
    var halftoneAt: CGPoint { Settings.unit(string("halftoneAt")) ?? .zero }
    var soundVolumeLevel: Float { Float(min(max(Int(string(.soundVolume)) ?? 70, 0), 100)) / 100 }
    var bgParallaxLevel: CGFloat { CGFloat(min(max(Int(string(.bgParallax)) ?? 60, 0), 100)) / 100 }
    var bgVariantIndex: Int { min(max(Int(string(.bgVariant)) ?? 0, 0), 7) }
    /// Returns the user's custom light angle when set, or the world's handcrafted default when empty.
    func bgLightAngle(for th: Theme) -> CGFloat {
        let raw = string(.bgLightAngle).trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, let deg = Double(raw), deg.isFinite else { return th.lightAngle }
        let rem = CGFloat(deg).truncatingRemainder(dividingBy: 360)
        return rem < 0 ? rem + 360 : rem
    }
    /// "x,y" as a point, each clamped to 0...1. nil: not two finite numbers.
    static func unit(_ s: String) -> CGPoint? {
        let n = s.split(separator: ",", omittingEmptySubsequences: false).map {
            Double($0.trimmingCharacters(in: .whitespaces))
        }
        guard n.count == 2, let x = n[0], let y = n[1], x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }
    var withCommand: Bool { string("hotKeyMods") == Settings.mods[1] }  // VoiceOver owns control-option
    var effectiveWithCommand: Bool { withCommand || isVoiceOverEnabledCached() }
    func bool(_ k: String) -> Bool { d.bool(forKey: k) }
    func bool(_ k: SettingKey) -> Bool { bool(k.rawValue) }
    func string(_ k: String) -> String {
        // Volatile test domains (such as UserDefaults.argumentDomain) may still supply legacy booleans.
        if k == "batterySaver", let rawObj = d.object(forKey: k),
            CFGetTypeID(rawObj as CFTypeRef) == CFBooleanGetTypeID(),
            let legacyOn = rawObj as? Bool
        {
            return legacyOn ? "On Battery" : "Off"
        }
        let raw = d.string(forKey: k) ?? ""
        let s = k == "toolbarPlace" && raw == "Center" ? "Top" : raw
        switch k {
        case "soundVolume", "bgParallax", "glassStrength", "glassTint":
            if let n = Int(s), (0...100).contains(n), s == String(n) { return s }
            return Settings.defaults[k] as? String ?? ""
        case "bgVariant":
            if let n = Int(s), (0...7).contains(n), s == String(n) { return s }
            return Settings.defaults[k] as? String ?? "0"
        case "bgLightAngle":
            if s.isEmpty { return "" }
            if let n = Int(s), (0...360).contains(n), s == String(n) { return s }
            return ""
        case "gradient":
            return Gradient.parse(s)?.text ?? (Settings.defaults[k] as? String ?? Gradient.dusk.text)
        case "halftoneAt":
            return Settings.unit(s).map { String(format: "%.3f,%.3f", $0.x, $0.y) } ?? "0,0"
        default: break
        }
        // "theme" intentionally passes through `"custom:<id>"` intact; `Theme.find` falls back to Graphite if deleted.
        guard let all = Settings.looks[k], !all.contains(s) else { return s }
        // Legacy or corrupt values fall back to the default option.
        return Settings.defaults[k] as? String ?? ""
    }
    func string(_ k: SettingKey) -> String { string(k.rawValue) }

    @discardableResult func set(_ k: SettingKey, _ value: Any) -> Bool { set(k.rawValue, value) }

    /// The one way in for every change: the Settings window and settings.request. A value that does not fit its
    /// key is refused with a log row.
    @discardableResult func set(_ key: String, _ value: Any) -> Bool {
        let text = (value as? String)?.trimmingCharacters(in: .whitespaces)
        var v: Any
        switch key.hasPrefix(Settings.tints) ? "" : Settings.defaults[key] {
        case is Bool:
            guard
                let b = value as? Bool
                    ?? text.flatMap({
                        [
                            "true": true, "on": true, "1": true, "yes": true, "false": false, "off": false, "0": false,
                            "no": false,
                        ][$0.lowercased()]
                    })
            else { return refuse(key, value) }
            v = b
        case is String:
            let numericText =
                (key == "soundVolume" || key == "bgParallax" || key == "glassStrength" || key == "glassTint"
                    || key == "bgVariant" || key == "bgLightAngle")
                ? (value as? Int).map(String.init) : nil
            let legacyBatteryText: String? =
                key == "batterySaver" ? (value as? Bool).map { $0 ? "On Battery" : "Off" } : nil
            guard let s = text ?? legacyBatteryText ?? numericText else { return refuse(key, value) }
            switch key {
            case "theme":
                // Accepts built-in names, legacy aliases, and existing `"custom:<id>"` keys via `Theme.find`.
                guard let t = Theme.find(s) else { return refuse(key, value) }
                v = t.name
            case "gridStyle":
                guard s.isEmpty || GridStyle.allCases.contains(where: { $0.rawValue.lowercased() == s.lowercased() })
                else { return refuse(key, value) }
                v = s.capitalized
            case "hotKeyMods":
                guard let m = Settings.mods.first(where: { $0.lowercased() == s.lowercased() }) else {
                    return refuse(key, value)
                }
                v = m
            case "saverEvery":
                guard Settings.everies.contains(s) else { return refuse(key, value) }
                v = s
            case "captureVideoFPS":
                guard Settings.captureFPSOptions.contains(s) else { return refuse(key, value) }
                v = s
            case "captureFolder":
                guard s.isEmpty || (s as NSString).expandingTildeInPath.hasPrefix("/") else {
                    return refuse(key, value)
                }
                v = s.isEmpty ? "" : (s as NSString).expandingTildeInPath
            case "toolbarPlace":
                let mapped = s.lowercased() == "center" ? "Top" : s
                guard let p = Settings.toolbarPlaces.first(where: { $0.lowercased() == mapped.lowercased() }) else {
                    return refuse(key, value)
                }
                v = p
            case "focusBackdrop":
                guard let fb = Settings.focusBackdrops.first(where: { $0.lowercased() == s.lowercased() }) else {
                    return refuse(key, value)
                }
                v = fb
            case "browserEngines":
                guard let e = Settings.browserEngineOptions.first(where: { $0.lowercased() == s.lowercased() }) else {
                    return refuse(key, value)
                }
                v = e
            case "disabledBrowsers":
                v = BrowserRegistry.formatDisabled(BrowserRegistry.parseDisabled(s))
            case "canvasApps":
                let tokens = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !tokens.isEmpty, tokens.contains(where: { !CompanionAppStore.isAllowedBundleID($0) }) {
                    return refuse(key, value)
                }
                v = CompanionAppStore.formatBundleIDs(tokens)
            case "switcherScope":
                guard let sc = Settings.switcherScopes.first(where: { $0.lowercased() == s.lowercased() }) else {
                    return refuse(key, value)
                }
                v = sc
            case "eqLook", "eqSmall", "eqColours", "halftoneCell", "finish", "lastLayout":
                guard let l = Settings.looks[key]?.first(where: { $0.lowercased() == s.lowercased() }) else {
                    return refuse(key, value)
                }
                v = l
            case "batterySaver":
                if let m = Settings.batterySaverModes.first(where: { $0.lowercased() == s.lowercased() }) {
                    v = m
                } else if let b = [
                    "true": true, "on": true, "1": true, "yes": true,
                    "false": false, "off": false, "0": false, "no": false,
                ][s.lowercased()] {
                    v = b ? "On Battery" : "Off"
                } else {
                    return refuse(key, value)
                }
            case "liveWindows":
                guard Settings.lives.contains(s) else { return refuse(key, value) }
                v = s
            case "haptics", "soundFX":
                guard let f = Settings.feels.first(where: { $0.lowercased() == s.lowercased() }) else {
                    return refuse(key, value)
                }
                v = f
            case "soundVolume", "bgParallax", "glassStrength", "glassTint":
                if let num = value as? NSNumber, !(value is Bool), !num.doubleValue.isFinite {
                    return refuse(key, value)
                }
                guard let n = Int(s), (0...100).contains(n), s == String(n) else {
                    return refuse(key, value)
                }
                v = String(n)
            case "bgVariant":
                if let num = value as? NSNumber, !(value is Bool), !num.doubleValue.isFinite {
                    return refuse(key, value)
                }
                guard let n = Int(s), (0...7).contains(n), s == String(n) else {
                    return refuse(key, value)
                }
                v = String(n)
            case "bgLightAngle":
                if let num = value as? NSNumber, !(value is Bool), !num.doubleValue.isFinite {
                    return refuse(key, value)
                }
                if s.isEmpty {
                    v = ""
                } else {
                    guard let n = Int(s), (0...360).contains(n), s == String(n) else {
                        return refuse(key, value)
                    }
                    v = String(n)
                }
            case "halftoneAt":
                guard let p = Settings.unit(s) else { return refuse(key, value) }
                v = String(format: "%.3f,%.3f", p.x, p.y)
            case _ where key.hasPrefix(Settings.tints):
                guard let t = Theme.all.first(where: { Settings.tintKey($0) == key }), !t.colours.isEmpty else {
                    return refuse(key, value)
                }
                let c = s.split(separator: ",", omittingEmptySubsequences: false).compactMap {
                    colour($0.trimmingCharacters(in: .whitespaces))
                }
                guard
                    s.isEmpty
                        || c.count == t.colours.count
                            && c.count == s.split(separator: ",", omittingEmptySubsequences: false).count
                else { return refuse(key, value) }
                v = c.map(hexText).joined(separator: ",")
            case "gradient":
                guard let g = Gradient.parse(s) else { return refuse(key, value) }
                v = g.text
            default: v = s
            }
        default: return refuse(key, value)
        }
        // No change: a click on the theme you have keeps its grid and tells the listeners once more
        // (Desktop's retry, Backgrounds.swift); any other key wakes no one.
        let same = (d.object(forKey: key) as AnyObject?)?.isEqual(v as AnyObject) == true
        if same, key != "theme" { return true }
        if !same {
            objectWillChange.send()
            d.set(v, forKey: key)
            if key == "theme" { d.set("", forKey: "gridStyle") }  // a new theme comes with its own grid
            if key == "openAtLogin", d === UserDefaults.standard, let on = v as? Bool { login(on) }
        }
        var info: [AnyHashable: Any] = ["key": key]
        if let typed = SettingKey(rawValue: key) { info["settingKey"] = typed }
        NotificationCenter.default.post(name: Settings.changed, object: self, userInfo: info)
        return true
    }
    private func refuse(_ key: String, _ value: Any) -> Bool {
        log("settings: \(key)=\(value) refused, not a known key or value")
        return false
    }

    /// Deletes a user-imported custom background and, when it was the active theme, switches cleanly to a neighbor
    /// custom image or Graphite so the canvas updates immediately through `SettingsDispatch`.
    @discardableResult func removeCustomTheme(id: String) -> Bool {
        let before = CustomWallStore.list()
        let removedIndex = before.firstIndex { $0.id == id }
        let key = "custom:\(id)"
        let wasActive = string(.theme) == key
        // Suppress re-entrant `reconcileDeletedCustomTheme` during `CustomWallStore.changed` so deleting an active
        // custom image transitions straight to its neighbor without briefly flashing Graphite.
        removingCustomID = id
        defer { removingCustomID = nil }
        guard CustomWallStore.remove(id: id) else { return false }
        if wasActive {
            let remaining = CustomWallStore.list()
            let fallback: String
            if let idx = removedIndex, !remaining.isEmpty {
                fallback = "custom:\(remaining[min(idx, remaining.count - 1)].id)"
            } else {
                fallback = Theme.all[0].name
            }
            set(.theme, fallback)
        }
        return true
    }

    /// If the stored theme references a deleted custom image, persists the Graphite fallback and notifies listeners.
    func reconcileDeletedCustomTheme() {
        let raw = string(.theme)
        if let removing = removingCustomID, raw == "custom:\(removing)" { return }
        guard raw.hasPrefix("custom:"), Theme.find(raw) == nil else { return }
        set(.theme, Theme.all[0].name)
    }

    /// One line of settings.request: key=value. openAtLogin is refused here: a login item is a lasting change
    /// to the Mac, set in the Settings window only.
    @discardableResult func apply(line: String) -> Bool {
        let p = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        return p.count == 2 && p[0] != "openAtLogin" && set(p[0], p[1])
    }

    /// macOS's own list of login items says what the switch shows: you can remove Chukki there too, and the
    /// switch would otherwise say "on" for good.
    static func loginShown(_ s: SMAppService.Status) -> (on: Bool, says: String) {
        (s == .enabled || s == .requiresApproval, s == .requiresApproval ? Copy.Pref.loginApproval : "")
    }
    func readLogin() {
        let now = Settings.loginShown(SMAppService.mainApp.status)
        if loginError != now.says { loginError = now.says }
        if now.on != bool("openAtLogin") {
            objectWillChange.send()
            d.set(now.on, forKey: "openAtLogin")
        }
    }
    /// Open at login with the system's own login items. If the system refuses, the switch goes back and the
    /// reason shows under it.
    private func login(_ on: Bool) {
        let s = SMAppService.mainApp
        do {
            try on ? s.register() : s.unregister()
            loginError = on && s.status == .requiresApproval ? Copy.Pref.loginApproval : ""
        } catch {
            loginError = error.localizedDescription
            objectWillChange.send()
            d.set(!on, forKey: "openAtLogin")
            log("settings: open at login \(on ? "on" : "off") refused: \(error.localizedDescription)")
        }
    }
}

/// The Mac runs on its battery now. Asked once per level-of-detail pass at rest, never per frame.
func onBattery() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
    else { return false }
    return type as String == kIOPMBatteryPowerKey
}

/// Pure decision for Smart Battery Saver:
/// - "Off": always full speed.
/// - "On Battery": saves power whenever unplugged.
/// - "Auto" (default): saves power in Low Power Mode or at 20% battery and below while unplugged.
func batterySaverActive(mode: String, onBattery: Bool, batteryPercent: Int?, lowPowerMode: Bool) -> Bool {
    switch mode.lowercased() {
    case "off":
        return false
    case "on battery":
        return onBattery
    default:
        return lowPowerMode || (onBattery && (batteryPercent.map { $0 <= 20 } ?? false))
    }
}

/// Current internal battery percentage (0...100), or nil on desktops / when unavailable.
/// Read only when Smart Battery Saver is in "Auto" mode on battery, never per frame.
func batteryPercent() -> Int? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for src in list {
        guard let desc = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
            let cur = desc[kIOPSCurrentCapacityKey] as? Int,
            let maxCap = desc[kIOPSMaxCapacityKey] as? Int,
            maxCap > 0
        else { continue }
        return min(max(Int((Double(cur) * 100.0 / Double(maxCap)).rounded()), 0), 100)
    }
    return nil
}

/// Whether Smart Battery Saver should throttle idle windows right now.
/// Reads battery percentage only when mode is "Auto" and the Mac is unplugged.
func isBatterySaverActive(_ settings: Settings = .shared) -> Bool {
    let mode = settings.string(.batterySaver)
    if mode == "Off" { return false }
    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    if mode == "Auto", lowPower { return true }
    let unplugged = onBattery()
    if mode == "On Battery" { return unplugged }
    guard unplugged else { return false }
    return batterySaverActive(mode: mode, onBattery: true, batteryPercent: batteryPercent(), lowPowerMode: false)
}
