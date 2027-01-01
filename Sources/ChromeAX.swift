// Chrome and Accessibility: find, read and move real Chrome windows, and Chrome's menus.
import AppKit
import CoreAudio

let chromeID = "com.google.Chrome"
/// A web app of a Chromium browser runs as its own process, with the id "<browser id>.app.<app id>" and
/// the executable app_mode_loader (for Chrome: com.google.Chrome.app.lodlkdfmihgonocnmddehnfgiljnadcf, measured).
/// Its windows belong to that process, not to Chrome.
/// The one rule for "its windows can be tiles": any enabled BrowserAdapter (Chromium default, plus Safari/Gecko
/// when enabled in Settings), or any Chromium web app by its executable.
func isChromium(_ bundleID: String?, exe: String?) -> Bool {
    BrowserRegistry.shared.isSupported(bundleID: bundleID, executable: exe)
}
/// A web app's own process (X): every window it has is the app, so every one is a tile. A full browser's are not
/// all yours to take (DevTools, sign-in pop-ups).
func isWebApp(_ bundleID: String?, exe: String?) -> Bool {
    BrowserRegistry.shared.isWebApp(bundleID: bundleID, executable: exe)
}
/// True for offscreen test runner bundles so they never trigger `foreignOver` or `strayPanels` against a live Chukki.
func isOffscreenTestBundle(_ bundleID: String?) -> Bool {
    guard let bid = bundleID else { return false }
    return bid.hasPrefix("app.chukki.offscreen")
}
/// True when a window above the target tile genuinely blocks a synthetic click sent into the tile.
/// Excludes system compositing/shell overlays (`Window Server`, `WindowManager`, `Dock`) and tiny same-owner
/// non-menu browser helpers (`layer != 101`, `height <= 40`).
func isForeignClickBlocker(
    ownerName: String?, ownerPID: pid_t?, selfPID: pid_t, allowedPID: pid_t?,
    tileOwnerPID: pid_t?, layer: Int, alpha: Double, frame: CGRect, at p: CGPoint,
    cursorLayer: Int, isOffscreenTest: Bool = false
) -> Bool {
    guard ownerPID != allowedPID, ownerPID != selfPID, !isOffscreenTest else { return false }
    guard (0..<cursorLayer).contains(layer), alpha > 0, frame.contains(p) else { return false }
    if ownerName == "Window Server" || ownerName == "WindowManager" || ownerName == "Dock" { return false }
    if let tileOwnerPID, ownerPID == tileOwnerPID, layer != 101, frame.height <= 40 { return false }
    return true
}

/// Dedicated `.utility` serial queue for third-party stray panel AX rescues and Quick Look clamping, isolating
/// unresponsive third-party apps from head-of-line blocking Chrome's `.userInteractive` `axQueue`.
let strayAXQueue = DispatchQueue(label: "chukki.ax.stray", qos: .utility)
/// Bounded per-element AX messaging timeout (0.25 s) for third-party stray rescues so a hung app cannot stall
/// `strayAXQueue`.
let strayAXTimeout: Float = 0.25

/// Looks up window `id` on `pid` with a bounded per-element AX messaging timeout so slow third-party apps fail
/// fast without blocking browser Accessibility operations.
func axWindowWithTimeout(_ id: CGWindowID, pid: pid_t, timeout: Float = strayAXTimeout) -> AXUIElement? {
    let appAX = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(appAX, timeout)
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appAX, kAXWindowsAttribute as CFString, &v) == .success,
        let windows = v as? [AXUIElement]
    else { return nil }
    for win in windows {
        AXUIElementSetMessagingTimeout(win, timeout)
        if axWindowID(win) == id { return win }
    }
    return nil
}

/// Another app's window over point p of window id (screen points), from the windows above it: returns both a
/// human-readable description and the blocker's `CGWindowID` (nil when the window list itself was unavailable).
func foreignOverInfo(
    _ id: CGWindowID, pid: pid_t?, tileOwnerPID: pid_t? = nil, at p: CGPoint
) -> (description: String, blockerID: CGWindowID?)? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id) as? [[String: Any]] else {
        return ("an unknown window (no window list)", nil)
    }  // no list is not "nothing over it": no click is sent
    let selfPID = getpid()
    let cursorLayer = Int(CGWindowLevelForKey(.cursorWindow))
    for w in list {
        let o = w[kCGWindowOwnerPID as String] as? pid_t
        let l = w[kCGWindowLayer as String] as? Int ?? 0
        let alpha = (w[kCGWindowAlpha as String] as? Double) ?? 1
        let ownerName = w[kCGWindowOwnerName as String] as? String
        guard let b = wsFrame(w) else { continue }
        let isTest =
            o.map { isOffscreenTestBundle(NSRunningApplication(processIdentifier: $0)?.bundleIdentifier) } ?? false
        guard
            isForeignClickBlocker(
                ownerName: ownerName, ownerPID: o, selfPID: selfPID, allowedPID: pid,
                tileOwnerPID: tileOwnerPID, layer: l, alpha: alpha, frame: b, at: p,
                cursorLayer: cursorLayer, isOffscreenTest: isTest)
        else { continue }
        let num = w[kCGWindowNumber as String] as? Int ?? 0
        let blockerID = num > 0 ? CGWindowID(num) : nil
        return ("\(ownerName ?? "another app")'s window \(num)", blockerID)
    }
    return nil
}

/// Another app's window over point p of window id (screen points), from the windows above it: its owner's name, or
/// nil. The window's own app (its menus), this app, and the system's own layers (the cursor, the menu bar) do not
/// count.
func foreignOver(_ id: CGWindowID, pid: pid_t?, tileOwnerPID: pid_t? = nil, at p: CGPoint) -> String? {
    foreignOverInfo(id, pid: pid, tileOwnerPID: tileOwnerPID, at: p)?.description
}
func isWebApp(_ a: NSRunningApplication?) -> Bool {
    a.map { isWebApp($0.bundleIdentifier, exe: $0.executableURL?.lastPathComponent) } ?? false
}
/// Recognizes macOS authentication UI processes (Touch ID, password unlock, Passkey/WebAuthn, TCC/Keychain prompts).
func isSystemAuthOwner(name: String?, bundleID: String?) -> Bool {
    let bid = bundleID?.lowercased() ?? ""
    if bid == "com.apple.localauthentication.uiagent" || bid == "com.apple.securityagent" || bid.contains("coreautha")
        || bid == "com.apple.authenticationservicescore" || bid == "com.apple.usernotificationcenter"
    {
        return true
    }
    let low = name?.lowercased() ?? ""
    return low.contains("coreautha") || low.contains("securityagent") || low.contains("localauthentication")
        || low.contains("authenticationservicesagent") || low.contains("usernotificationcenter")
}
/// True for macOS authentication prompts that warrant `authReturn` snapback (excludes `UserNotificationCenter` so
/// clicking a web notification banner never snaps focus back to the previous tile).
func isAuthReturnOwner(name: String?, bundleID: String?) -> Bool {
    let bid = bundleID?.lowercased() ?? ""
    if bid == "com.apple.usernotificationcenter" { return false }
    let low = name?.lowercased() ?? ""
    if low == "usernotificationcenter" { return false }
    return isSystemAuthOwner(name: name, bundleID: bundleID)
}
func isAuthReturnApp(_ app: NSRunningApplication?) -> Bool {
    guard let app else { return false }
    return isAuthReturnOwner(name: app.localizedName, bundleID: app.bundleIdentifier)
        || app.executableURL?.lastPathComponent.lowercased() == "coreautha"
}
func isSystemAuthApp(_ app: NSRunningApplication?) -> Bool {
    guard let app else { return false }
    return isSystemAuthOwner(name: app.localizedName, bundleID: app.bundleIdentifier)
        || app.executableURL?.lastPathComponent.lowercased() == "coreautha"
}
func isChromiumApp(_ a: NSRunningApplication?) -> Bool {
    a.map {
        isChromium($0.bundleIdentifier, exe: $0.executableURL?.lastPathComponent)
            && !startedHeadless($0.processIdentifier)
    } ?? false
}
/// A browser that a script started with no window (--headless) to test a page or take a picture of it. macOS still lists
/// its window, and it stood on the canvas as a grey tile until the script was done.
func startedHeadless(_ pid: pid_t) -> Bool {
    var mib = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return false }
    var raw = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &raw, &size, nil, 0) == 0, size > 4 else { return false }
    // how many words, the program's path, the words; then its environment, which is not looked at
    let words = raw.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
    return raw[4..<size].split(separator: 0).prefix(max(words, 0) + 1).contains {
        String(decoding: $0, as: UTF8.self).hasPrefix("--headless")
    }
}
// Accessibility helpers (public API): find and move the real Chrome window.
func axFrame(_ e: AXUIElement) -> CGRect? {
    let v = axValues(e, [kAXPositionAttribute, kAXSizeAttribute])
    return axRect(v[0], v[1])
}
/// Several attributes in one round trip to the app: each single question is a wait on Chrome's main thread. A
/// failed one comes back as an error value, which `as? String`, `as? Bool` and axRect read as nothing.
func axValues(_ e: AXUIElement, _ attrs: [String]) -> [Any?] {
    var v: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(e, attrs as CFArray, [], &v) == .success, let a = v as? [Any],
        a.count == attrs.count
    else { return attrs.map { _ in nil } }
    return a
}
/// Safe CoreFoundation type-checked casts: avoid raw force-casts across Accessibility & CGImage boundaries.
func asAXElement(_ ref: Any?) -> AXUIElement? {
    guard let ref, CFGetTypeID(ref as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
    return unsafeBitCast(ref as CFTypeRef, to: AXUIElement.self)
}
func asAXValue(_ ref: Any?) -> AXValue? {
    guard let ref, CFGetTypeID(ref as CFTypeRef) == AXValueGetTypeID() else { return nil }
    return unsafeBitCast(ref as CFTypeRef, to: AXValue.self)
}
func asCGImage(_ ref: Any?) -> CGImage? {
    guard let ref, CFGetTypeID(ref as CFTypeRef) == CGImage.typeID else { return nil }
    return unsafeBitCast(ref as CFTypeRef, to: CGImage.self)
}

/// A frame from a position and a size value of axValues; nil when either failed.
func axRect(_ p: Any?, _ s: Any?) -> CGRect? {
    guard let p = asAXValue(p), let s = asAXValue(s) else { return nil }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(p, .cgPoint, &pt), AXValueGetValue(s, .cgSize, &sz) else {
        return nil
    }
    return CGRect(origin: pt, size: sz)
}

func axString(_ e: AXUIElement, _ attr: String) -> String? {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(e, attr as CFString, &v)
    return v as? String
}
func axBool(_ e: AXUIElement, _ attr: String) -> Bool {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(e, attr as CFString, &v)
    return (v as? Bool) ?? false
}
/// Is the window in full screen? nil: Chrome did not answer (busy with its own way in or out). No answer is never
/// "out".
func axFull(_ e: AXUIElement) -> Bool? { axValues(e, ["AXFullScreen"])[0] as? Bool }
func axWindows(_ pid: pid_t) -> [AXUIElement] {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &v)
    return v as? [AXUIElement] ?? []
}

/// All tab lists of a browser window (horizontal top bar and vertical sidebar), non-empty strips first.
/// Pass a finite `deadline` (`CACurrentMediaTime()` clock) for bounded close-confirmation probes.
func findTabStrips(_ w: AXUIElement, deadline: Double = .infinity) -> [AXUIElement] {
    var q = [w]
    var qi = 0
    var n = 0
    var strips: [AXUIElement] = []
    // Never enter AXWebArea: asking a web area for its children turns on page accessibility for every tab.
    while qi < q.count, n < 360 {
        if deadline.isFinite, CACurrentMediaTime() >= deadline { break }
        let e = q[qi]
        qi += 1
        let role = axString(e, kAXRoleAttribute)
        n += 1
        if role == kAXTabGroupRole {
            strips.append(e)
            continue
        }
        if role != "AXWebArea", role != "AXMenuBar", role != "AXMenu" { q += axKids(e) }
    }
    guard strips.count > 1, !deadline.isFinite || CACurrentMediaTime() < deadline else { return strips }
    let tagged = strips.map { ($0, !axKids($0).isEmpty) }
    return tagged.filter(\.1).map(\.0) + tagged.filter { !$0.1 }.map(\.0)
}

/// The primary tab list of a browser window: prefers a populated AXTabGroup when an empty collapsed bar also exists.
func findTabStrip(_ w: AXUIElement) -> AXUIElement? {
    findTabStrips(w).first
}
/// The browser's own words for sound: this is the one place that knows them. The window's title says it of the tab
/// in front, wherever the browser draws its tabs; the tab list only adds the tabs behind it.
func mediaSaid(title: String, tabs: [String]) -> Media {
    if ([title] + tabs).contains(where: axChromeCallTextIndicatesRecording)
        || tabs.contains(where: { $0.lowercased().contains("recording") })
    {
        return .recording
    }
    return soundSaid(title: title, tabs: tabs) == nil ? .quiet : .audio
}
/// The title of the tab that sounds, without the browser's words for it. "" if it says no more than that. A web
/// app's window has no tabs: its title bar ends in a speaker (YouTube Music, Spotify).
func soundSaid(title: String, tabs: [String]) -> String? {
    for s in [title] + tabs {
        if let r = s.range(of: "audio playing", options: .caseInsensitive) ?? s.range(
            of: "playing audio", options: .caseInsensitive)
            ?? s.range(of: "\u{1F50A}", options: [.anchored, .backwards])
        {
            return s[..<r.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " -\u{2013}\u{2014}"))
        }
    }
    return nil
}
/// A tab's title alone. Chrome's tab says its hover card too: "Song - Audio playing - Memory usage - 90 MB".
func tabWords(_ raw: String) -> String {
    let said = soundSaid(title: raw, tabs: []) ?? raw
    guard
        let r = said.range(of: #" - (High )?memory usage - [^-]*$"#, options: [.regularExpression, .caseInsensitive]),
        r.lowerBound > said.startIndex
    else { return said }
    return String(said[..<r.lowerBound])
}
/// What each tab says of itself. Tabs at the side lie some groups deep in the list, tabs at the top right in it.
func tabNames(_ strip: AXUIElement) -> [String] {
    var q = [strip]
    var names: [String] = []
    var n = 0
    while !q.isEmpty, n < 400 {
        for e in axKids(q.removeFirst()) {  // one round trip per tab
            let v = axValues(e, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute])
            n += 1  // value: a plain text's words
            names += v.dropFirst().compactMap { $0 as? String }
            if let r = v[0] as? String, !["AXRadioButton", "AXButton", "AXWebArea"].contains(r) { q.append(e) }
        }
    }
    return names
}
/// A browser window's address field: its first text field. Never into the page (as findTabStrip).
func addressField(_ e: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
    let role = axString(e, kAXRoleAttribute) ?? ""
    if role == "AXWebArea" || depth > 14 { return nil }
    if role == "AXTextField" { return e }
    for k in axKids(e) { if let f = addressField(k, depth + 1) { return f } }
    return nil
}
/// True when a browser chrome control label indicates active audio output (never muted/unmute or Safari's "Mute All Tabs").
func axChromeAudioTextIndicatesPlaying(_ s: String) -> Bool {
    let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !low.isEmpty else { return false }
    if low.contains("unmute") || low.contains("muted") || low.contains("mute all") { return false }
    if low == "playing" { return true }
    if low.contains("audio")
        && (low.contains("mute") || low.contains("indicator") || low.contains("playing"))
    {
        return true
    }
    return low.contains("mute this tab") || low.contains("mute tab")
        || low.contains("mute site") || low.contains("click to mute")
        || s.contains("\u{1F50A}")
}
/// The same for all the texts of one element, without the page's own titles: a page can be called "How to mute audio".
func axTextsSayPlaying(_ texts: [String], titles: [String?]) -> Bool {
    let lowers = titles.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter {
        !$0.isEmpty
    }
    return texts.contains { raw in
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let low = t.lowercased()
        if lowers.contains(where: { $0 == low || $0.contains(low) }) { return false }
        return axChromeAudioTextIndicatesPlaying(t)
    }
}
/// Walks non-web window chrome (including Safari's Smart Search Field and Firefox's tab radio buttons) for
/// browsers that expose active audio via a mute/speaker button rather than an "Audio playing" window title suffix.
func chromeWindowAudio(_ ax: AXUIElement, title: String) -> (audible: Bool, inFront: Bool, tabTitle: String?) {
    var q: [(el: AXUIElement, inTab: Bool, tabSelected: Bool, tabTitle: String?)] = [(ax, false, false, nil)]
    var seen = 0
    while !q.isEmpty, seen < 250 {
        let cur = q.removeFirst()
        seen += 1
        let v = axValues(
            cur.el,
            [
                kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute,
                kAXChildrenAttribute,
            ])
        let role = v[0] as? String ?? ""
        if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
        // Exclude AXIdentifier: Safari sets id="UnifiedField._audioIndicator" on silent windows whose description says
        // "Mute All Tabs", so checking only human-facing text avoids false positives on inactive windows.
        let texts: [String]
        if role == kAXButtonRole {
            texts = [v[1], v[2], v[3], v[4]].compactMap { $0 as? String }
        } else if role == kAXRadioButtonRole {
            texts = [v[2], v[3]].compactMap { $0 as? String }
        } else {
            texts = [v[2], v[3]].compactMap { $0 as? String }
        }
        var inTab = cur.inTab
        var tabSelected = cur.tabSelected
        var tabTitle = cur.tabTitle
        if role == kAXRadioButtonRole {
            inTab = true
            tabSelected = (v[4] as? NSNumber)?.boolValue == true
            let raw =
                [v[1], v[2]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            if !raw.isEmpty { tabTitle = tabWords(raw) }
        }
        if role == kAXButtonRole || role == kAXRadioButtonRole,
            axTextsSayPlaying(texts, titles: [title, tabTitle])
        {
            return (true, inTab ? tabSelected : true, tabTitle)
        }
        if let kids = v[5] as? [AXUIElement] {
            for k in kids { q.append((k, inTab, tabSelected, tabTitle)) }
        }
    }
    return (false, false, nil)
}
/// True when a browser chrome control label indicates active microphone or camera capture for a call.
func axChromeCallTextIndicatesRecording(_ s: String) -> Bool {
    let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !low.isEmpty else { return false }
    if low.contains("microphone") || low.contains("camera") {
        return low.contains("recording") || low.contains("in use") || low.contains("using")
            || low.contains("mute microphone") || low.contains("turn off microphone")
            || low.contains("turn off camera")
    }
    return low.contains("sharing your screen") || low.contains("presenting")
}

/// Resolves an XPC/helper audio process PID (e.g. WebKit.GPU, plugin-container, Chrome Helper) to its host app PID.
private let responsiblePIDLookup: (@convention(c) (pid_t) -> pid_t)? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
        return nil
    }
    return unsafeBitCast(sym, to: (@convention(c) (pid_t) -> pid_t).self)
}()

func parentPID(of pid: pid_t) -> pid_t {
    guard pid > 1 else { return 0 }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
    return info.kp_eproc.e_ppid
}

func responsibleHostPID(of pid: pid_t) -> pid_t {
    guard pid > 1 else { return pid }
    // Walk ancestors first so browsers/players launched from a terminal or IDE resolve to themselves,
    // not to the terminal/launcher that owns the macOS responsible-process chain.
    var cur = pid
    for _ in 0..<6 {
        let next = parentPID(of: cur)
        guard next > 1, next != cur else { break }
        if let bid = NSRunningApplication(processIdentifier: next)?.bundleIdentifier,
            BrowserRegistry.shared.anyAdapter(for: bid) != nil || NativeMusicBridge.supportedApps.contains(bid)
        {
            return next
        }
        cur = next
    }
    if let fn = responsiblePIDLookup {
        let r = fn(pid)
        if r > 1, r != pid { return r }
    }
    let ppid = parentPID(of: pid)
    if ppid > 1 { return ppid }
    return pid
}

struct BrowserAudioSnapshot {
    var output = false
    var input = false
    var outputBundles: Set<String> = []
    var inputBundles: Set<String> = []
    var outputPIDs: Set<pid_t> = []
    var inputPIDs: Set<pid_t> = []
}

/// Whether a browser process plays (output) or records (input) audio now, plus active bundle IDs and exact host PIDs.
/// Uses SoundWatch's live CoreAudio listener table when warm, falling back to direct CoreAudio process enumeration.
func isSharedAudioHelperBundle(_ bundleID: String) -> Bool {
    bundleID.hasPrefix("com.apple.WebKit.") || bundleID.hasPrefix("org.mozilla.plugincontainer")
}
func audioEntryMatchesOurs(_ entry: AudioProcessEntry, ours: Set<String>) -> (
    matches: Bool, hostMatches: Bool
) {
    let rawBid = entry.bundleID ?? ""
    let hostBid = entry.hostBundleID ?? ""
    let hostMatches = !hostBid.isEmpty && ours.contains { hostBid.hasPrefix($0) }
    // When a shared helper (WebKit.GPU, WebKit.WebContent, plugin-container) resolves to a concrete host app
    // (e.g. Mail or Paste), require the host app itself to match `ours` so non-browser WebViews never false-trigger.
    if !hostBid.isEmpty, hostBid != rawBid, rawBid.isEmpty || isSharedAudioHelperBundle(rawBid) {
        return (hostMatches, hostMatches)
    }
    // Browser-branded helpers (e.g. com.google.Chrome.helper) belong to their browser even when launched from
    // a terminal, script, or IDE whose responsible PID differs.
    let rawMatches = !rawBid.isEmpty && ours.contains { rawBid.hasPrefix($0) }
    return (rawMatches || hostMatches, hostMatches)
}
/// Known conferencing, screen-sharing, and broadcast desktop apps that legitimately trigger Auto-Hide on Screen
/// Share. Generic microphone apps (dictation, Siri, Voice Memos) must NEVER re-hide a Zone when a browser call ends.
let conferencingAppBundlePrefixes: [String] = [
    "us.zoom.", "com.microsoft.teams", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.FaceTime",
    "com.cisco.webex", "Cisco-Systems.Spark", "com.loom.desktop", "com.obsproject.obs-studio",
    "com.apple.ScreenSharing", "app.tuple.", "com.pop.pop", "com.gather.Gather", "com.skype.",
    "com.gotomeeting.", "com.logmein.GoToMeeting", "com.ringcentral.", "com.bluejeans.", "com.around.",
    "so.screen.studio", "com.timpler.screenstudio", "com.telestream.screenflow", "net.telestream.screenflow",
    "com.techsmith.camtasia",
]

/// True when a known non-browser conferencing or screen-sharing desktop app is actively capturing audio input.
/// Excludes our own app, tracked browsers, and generic microphone apps (dictation, Voice Memos, Siri).
func hasExternalCallInput(
    entries: [AudioProcessEntry], ownBundleID: String? = Bundle.main.bundleIdentifier,
    browserPrefixes: Set<String>
) -> Bool {
    entries.contains { entry in
        guard entry.input else { return false }
        let raw = entry.bundleID ?? ""
        let host = entry.hostBundleID ?? ""
        if let own = ownBundleID, !own.isEmpty, raw == own || host == own { return false }
        let matchesBrowser =
            (!raw.isEmpty && browserPrefixes.contains { raw.hasPrefix($0) })
            || (!host.isEmpty && browserPrefixes.contains { host.hasPrefix($0) })
        if matchesBrowser { return false }
        return conferencingAppBundlePrefixes.contains { prefix in
            (!raw.isEmpty && raw.hasPrefix(prefix)) || (!host.isEmpty && host.hasPrefix(prefix))
        }
    }
}

func chromeAudioState(_ ours: Set<String>) -> BrowserAudioSnapshot {
    guard #available(macOS 14.2, *) else { return BrowserAudioSnapshot(output: true) }
    let entries = SoundWatch.currentEntries()
    var snap = BrowserAudioSnapshot()
    for entry in entries {
        let m = audioEntryMatchesOurs(entry, ours: ours)
        guard m.matches else { continue }
        let rawBid = entry.bundleID
        let hostBid = entry.hostBundleID
        if entry.output {
            snap.output = true
            // When a shared or browser helper already resolves to a specific host app (for example a web app shim
            // playing through Chrome Helper), record only the host so the main browser stays unflagged.
            if m.hostMatches, let hostBid, !hostBid.isEmpty, hostBid != rawBid {
                snap.outputBundles.insert(hostBid)
                if entry.hostPID > 1 { snap.outputPIDs.insert(entry.hostPID) }
            } else {
                if let rawBid, !rawBid.isEmpty { snap.outputBundles.insert(rawBid) }
                if m.hostMatches, let hostBid, !hostBid.isEmpty { snap.outputBundles.insert(hostBid) }
                if entry.pid > 1 { snap.outputPIDs.insert(entry.pid) }
                if m.hostMatches, entry.hostPID > 1 { snap.outputPIDs.insert(entry.hostPID) }
            }
        }
        if entry.input {
            snap.input = true
            if m.hostMatches, let hostBid, !hostBid.isEmpty, hostBid != rawBid {
                snap.inputBundles.insert(hostBid)
                if entry.hostPID > 1 { snap.inputPIDs.insert(entry.hostPID) }
            } else {
                if let rawBid, !rawBid.isEmpty { snap.inputBundles.insert(rawBid) }
                if m.hostMatches, let hostBid, !hostBid.isEmpty { snap.inputBundles.insert(hostBid) }
                if entry.pid > 1 { snap.inputPIDs.insert(entry.pid) }
                if m.hostMatches, entry.hostPID > 1 { snap.inputPIDs.insert(entry.hostPID) }
            }
        }
    }
    return snap
}
func axKids(_ e: AXUIElement) -> [AXUIElement] {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v)
    return v as? [AXUIElement] ?? []
}
/// The window number of an Accessibility window. Private and read-only, and what Mac window managers use (yabai,
/// AltTab, Hammerspoon). The public way is to guess by frame and title, which breaks when 2 windows share a frame,
/// and under Stage Manager, which reports small frames.
@_silgen_name("_AXUIElementGetWindow") func _AXUIElementGetWindow(_ e: AXUIElement, _ id: inout CGWindowID) -> AXError
func axWindowID(_ e: AXUIElement) -> CGWindowID? {
    var id = CGWindowID(0)
    return _AXUIElementGetWindow(e, &id) == .success ? id : nil
}
/// True for Chrome/Brave/Edge/Dia ("Picture in Picture"), Firefox ("Picture-in-Picture"), and localized native video PiP windows.
func isPipTitle(_ title: String?) -> Bool {
    guard let title, !title.isEmpty else { return false }
    let markers = [
        "picture in picture", "picture-in-picture",
        "bild-in-bild", "image dans l\u{2019}image", "image dans l'image",
        "imagen en imagen", "imagen dentro de imagen", "immagine nell\u{2019}immagine", "immagine nell'immagine",
        "\u{30D4}\u{30AF}\u{30C1}\u{30E3}\u{30A4}\u{30F3}\u{30D4}\u{30AF}\u{30C1}\u{30E3}",
        "\u{30D4}\u{30AF}\u{30C1}\u{30E3}\u{30FB}\u{30A4}\u{30F3}\u{30FB}\u{30D4}\u{30AF}\u{30C1}\u{30E3}",
        "\u{753B}\u{4E2D}\u{753B}", "\u{756B}\u{4E2D}\u{756B}", "\u{D654}\u{BA74} \u{C18D} \u{D654}\u{BA74}",
    ]
    return markers.contains { title.localizedCaseInsensitiveContains($0) }
}

/// A browser window of Chrome (any profile, incognito too): its title ends in "Google Chrome" or "Google Chrome –
/// <profile>". Chrome's own process only: a web app runs as its own process, and refresh takes all of its windows
/// (isChromium).
func isBrowserWindow(_ title: String?, bundleID: String? = chromeID) -> Bool {
    BrowserRegistry.shared.isBrowserWindow(title: title, bundleID: bundleID)
}
/// Chrome's windows on your other desktops and in full screen, which the Accessibility list (current desktop only)
/// lacks. The AltTab way: an element from a remote token (process, 0, "coco", element number), numbers tried in
/// order. Private, no entitlement. Found elements are kept; a scan runs only for windows not found yet, at most
/// every 10 s, off the main thread.
@_silgen_name("_AXUIElementCreateWithRemoteToken") func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<
    AXUIElement
>?
// otherMissed: windows a full scan did not find, and when. Element numbers do not change, so a miss is not looked
// for again for 60 s (a busy Chrome can miss a window that is there). Each miss in a row doubles the wait: 60 s, 2
// min, ... 32 min. Without it, 3 windows missed by every scan cost 83 to 103 ms each.
private var otherDesktops: [CGWindowID: AXUIElement] = [:]
private var otherScanCursor: [pid_t: UInt64] = [:]
private var otherScanAt = 0.0
private var otherMissed: [CGWindowID: (at: Double, n: Int)] = [:]
private var otherFailed: Set<CGWindowID> = []
// Cooldown for floating PiP windows that failed 3 full 5,000-try scans, keyed by last seen bounds so unmoved ghost
// PiPs skip repeat storms across Space switches while moved or resized PiPs retry immediately.
private var pipBackoff: [CGWindowID: (bounds: CGRect, until: Double, checkedAt: Double)] = [:]
private var otherLastWant: Set<CGWindowID> = []
private var otherScanning = false
private let otherLock = NSLock()
private let otherDesktopQueue = DispatchQueue(label: "chukki.other.desktops", qos: .utility)
private let otherDesktopMaxToken: UInt64 = 150_000

/// Progressive remote-token ranges so long-running browser processes (whose AX element IDs exceed 5,000) are
/// discovered without blocking a single pass: 0..<5k, 5k..<15k, 15k..<35k, 35k..<65k, 65k..<105k, 105k..<150k.
func nextOtherDesktopScanRange(
    cursor: UInt64, maxToken: UInt64 = otherDesktopMaxToken
) -> (range: Range<UInt64>, nextCursor: UInt64, exhausted: Bool) {
    let steps: [UInt64] = [5_000, 15_000, 35_000, 65_000, 105_000, maxToken]
    let start = min(cursor, maxToken)
    if start >= maxToken {
        return (start..<start, maxToken, true)
    }
    let end = steps.first { $0 > start && $0 <= maxToken } ?? maxToken
    return (start..<end, end, end >= maxToken)
}

/// Seeds verified AX window elements into the shared off-Space cache and clears any prior misses/failures for them.
func seedOtherDesktopWindows(_ map: [CGWindowID: AXUIElement]) {
    guard !map.isEmpty else { return }
    otherLock.lock()
    for (id, e) in map {
        otherDesktops[id] = e
        otherMissed[id] = nil
        otherFailed.remove(id)
        pipBackoff[id] = nil
    }
    otherLock.unlock()
}

/// Returns cached off-Space AX elements matching `ids` without mutating cache state or triggering scans.
func cachedOtherDesktopWindows(for ids: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
    guard !ids.isEmpty else { return [:] }
    otherLock.lock()
    var out: [CGWindowID: AXUIElement] = [:]
    for id in ids {
        if let e = otherDesktops[id] { out[id] = e }
    }
    otherLock.unlock()
    return out
}

/// Prunes closed window IDs from off-Space AX caches and clears exited PIDs from progressive scan cursors.
func pruneOtherDesktopWindows(keeping alive: Set<CGWindowID>) {
    let now = CACurrentMediaTime()
    let livePIDs = alive.isEmpty ? Set<pid_t>() : Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
    otherLock.lock()
    otherDesktops = otherDesktops.filter { alive.contains($0.key) }
    otherFailed.formIntersection(alive)
    pipBackoff = pipBackoff.filter { alive.contains($0.key) }
    otherMissed = otherMissed.filter { alive.contains($0.key) && now - $0.value.at < 60 }
    if alive.isEmpty {
        otherScanCursor.removeAll()
    } else {
        otherScanCursor = otherScanCursor.filter { livePIDs.contains($0.key) }
    }
    otherLock.unlock()
}

/// True when at least one off-Space window is still waiting to be discovered.
func hasUnfoundOtherDesktopWindows() -> Bool {
    otherLock.lock()
    defer { otherLock.unlock() }
    return !otherMissed.isEmpty || !otherFailed.isEmpty || !otherScanCursor.isEmpty
}

/// Snapshots `axMap(pid)` concurrently across running Chromium/browser apps on the currently active Space,
/// seeding `otherDesktops` immediately as each PID finishes. Calls `then` once on the main thread when complete
/// or when `timeout` expires (whichever comes first).
func snapshotCurrentSpaceBrowserWindows(
    timeout: Double = 0.25, then: @escaping ([CGWindowID: AXUIElement]) -> Void
) {
    let lock = NSLock()
    var collected: [CGWindowID: AXUIElement] = [:]
    var finished = false
    let finish = {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let snap = collected
        lock.unlock()
        DispatchQueue.main.async { then(snap) }
    }
    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + timeout) {
        finish()
    }
    DispatchQueue.global(qos: .userInteractive).async {
        let pids = NSWorkspace.shared.runningApplications.filter(isChromiumApp).map(\.processIdentifier)
        guard !pids.isEmpty else { return finish() }
        DispatchQueue.concurrentPerform(iterations: pids.count) { idx in
            let m = axMap(pids[idx])
            if !m.isEmpty {
                seedOtherDesktopWindows(m)
                lock.lock()
                for (id, e) in m { collected[id] = e }
                lock.unlock()
            }
        }
        finish()
    }
}

private let canvasAwayLock = NSLock()
private var canvasAwayFlag = false

/// Thread-safe mirror of CanvasView's out-of-sight state so background AX, CoreAudio, and MediaRemote
/// queues can pause work off the main thread without touching AppKit windows.
func setCanvasMediaAway(_ away: Bool) {
    canvasAwayLock.lock()
    canvasAwayFlag = away
    canvasAwayLock.unlock()
}

func isCanvasMediaAway() -> Bool {
    canvasAwayLock.lock()
    defer { canvasAwayLock.unlock() }
    return canvasAwayFlag
}

/// True when off-Space AX token brute-force scanning must stand down (canvas out of sight or screen locked, where
/// macOS hides AX windows and scanning would waste 15,000+ IPC tries finding nothing).
func shouldSkipOtherDesktopScan(away: Bool, locked: Bool) -> Bool { away || locked }

/// True while a failing floating PiP window stays inside its cooldown with unchanged or unavailable bounds.
func shouldSkipBackedOffPip(now: Double, until: Double, oldBounds: CGRect, liveBounds: CGRect?) -> Bool {
    now < until && (liveBounds == oldBounds || liveBounds == nil)
}

/// Seconds before a window missed n scans in a row is looked for again.
func missWait(_ n: Int) -> Double { 60 * Double(1 << min(max(n - 1, 0), 5)) }
/// Non-blocking cache lookup that kicks off the 5,000-token scan on an independent `.utility` queue when due,
/// calling `onFound` if any new off-Space windows are discovered so `refresh()` never stalls on the scan.
func otherDesktopWindowsAsync(
    _ wanted: [pid_t: Set<CGWindowID>], onFound: @escaping () -> Void
) -> [CGWindowID: AXUIElement] {
    let want = Set(wanted.values.joined())
    let now = CACurrentMediaTime()
    Tile.lock.lock()
    let rest = Tile.asleep
    Tile.lock.unlock()

    otherLock.lock()
    otherMissed = otherMissed.filter { want.contains($0.key) || now - $0.value.at < 60 }
    pipBackoff = pipBackoff.filter { want.contains($0.key) }
    if want != otherLastWant {
        otherFailed.removeAll()
        otherLastWant = want
    } else {
        otherFailed.formIntersection(want)
    }
    let snapshot = otherDesktops
    // Never run the remote-token AX scan while Chukki is out of sight or behind the lock screen.
    if shouldSkipOtherDesktopScan(away: isCanvasMediaAway(), locked: screenLocked()) {
        otherLock.unlock()
        return snapshot
    }
    var due = want.subtracting(otherDesktops.keys).subtracting(otherFailed).filter { m in
        otherMissed[m].map { now - $0.at >= missWait($0.n) + (rest ? 0 : 60) } ?? true
    }
    guard !due.isEmpty, !otherScanning, now - otherScanAt > 10 else {
        otherLock.unlock()
        return snapshot
    }
    let backedOff = due.compactMap { id in
        pipBackoff[id].map { (id: id, bounds: $0.bounds, until: $0.until, checkedAt: $0.checkedAt) }
    }
    if !backedOff.isEmpty {
        let toCheck = backedOff.filter { now >= $0.until || now - $0.checkedAt > 10 }
        let freshSkipped = Set(backedOff.filter { now < $0.until && now - $0.checkedAt <= 10 }.map(\.id))
        var dropped: [CGWindowID] = []
        var skipped = freshSkipped
        if !toCheck.isEmpty {
            // Hold the scan gate across WindowServer IPC so steady polls stay lock-free and never run duplicate checks.
            otherScanning = true
            otherLock.unlock()
            for c in toCheck {
                let liveBounds = now < c.until ? liveFrame(c.id) : nil
                if shouldSkipBackedOffPip(now: now, until: c.until, oldBounds: c.bounds, liveBounds: liveBounds) {
                    skipped.insert(c.id)
                } else {
                    dropped.append(c.id)
                }
            }
            otherLock.lock()
            for id in dropped { pipBackoff[id] = nil }
            for id in skipped where !freshSkipped.contains(id) {
                if var entry = pipBackoff[id] {
                    entry.checkedAt = now
                    pipBackoff[id] = entry
                }
            }
        }
        due.subtract(skipped)
        if due.isEmpty {
            otherScanning = false
            otherLock.unlock()
            return snapshot
        }
    }
    let scanDue = due
    var startCursors: [pid_t: UInt64] = [:]
    for (pid, ids) in wanted where !scanDue.intersection(ids).isEmpty {
        startCursors[pid] = otherScanCursor[pid] ?? 0
    }
    otherScanAt = now
    otherScanning = true
    otherLock.unlock()

    otherDesktopQueue.async {
        let t0 = CACurrentMediaTime()
        var tried = 0
        var found: [CGWindowID: AXUIElement] = [:]
        var notFound: [CGWindowID] = []
        var exhaustedNotFound: [CGWindowID] = []
        var updatedCursors: [pid_t: UInt64] = [:]
        var abortedAway = false
        for (pid, ids) in wanted {
            var missing = scanDue.intersection(ids)
            guard !missing.isEmpty else { continue }
            let curCursor = startCursors[pid] ?? 0
            let step = nextOtherDesktopScanRange(cursor: curCursor, maxToken: otherDesktopMaxToken)
            var lastToken = step.range.lowerBound
            var timedOut = false
            let passStart = CACurrentMediaTime()
            var token = Data(count: 20)
            token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
            token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
            let isDiaLike =
                NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(DiaAdapter.ownsBundle) == true
            for n in step.range where !missing.isEmpty {
                if n & 63 == 0 {
                    if shouldSkipOtherDesktopScan(away: isCanvasMediaAway(), locked: screenLocked()) {
                        abortedAway = true
                        break
                    }
                    if CACurrentMediaTime() - passStart >= 0.25 {
                        timedOut = true
                        break
                    }
                }
                tried += 1
                lastToken = n + 1
                token.replaceSubrange(12..<20, with: withUnsafeBytes(of: n) { Data($0) })
                guard let e = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue(),
                    axString(e, kAXRoleAttribute) == kAXWindowRole as String,
                    let id = axWindowID(e), missing.contains(id)
                else { continue }
                found[id] = e
                if isDiaLike { DiaAdapter.recordWindowAX(id: id, element: e) }
                missing.remove(id)
            }
            if abortedAway { break }
            if missing.isEmpty {
                updatedCursors[pid] = 0
            } else if timedOut {
                updatedCursors[pid] = lastToken
                notFound += missing
            } else if step.exhausted {
                updatedCursors[pid] = 0
                notFound += missing
                exhaustedNotFound += missing
            } else {
                updatedCursors[pid] = step.nextCursor
                notFound += missing
            }
        }
        let finishedAt = CACurrentMediaTime()
        var failCandidates: [CGWindowID] = []
        otherLock.lock()
        for (pid, next) in updatedCursors {
            if next == 0 {
                otherScanCursor.removeValue(forKey: pid)
            } else {
                otherScanCursor[pid] = next
            }
        }
        for (id, e) in found {
            otherDesktops[id] = e
            otherMissed[id] = nil
            otherFailed.remove(id)
            pipBackoff[id] = nil
        }
        if !abortedAway {
            // Only advance miss/fail backoff after sweeping up to `otherDesktopMaxToken`, so progressive ranges
            // continue immediately on the next pass instead of sleeping 60 s after 0..<5,000.
            for id in exhaustedNotFound {
                let misses = (otherMissed[id]?.n ?? 0) + 1
                otherMissed[id] = (finishedAt, misses)
                if misses >= 3 { failCandidates.append(id) }
            }
        }
        otherScanning = false
        let totalCount = otherDesktops.count
        otherLock.unlock()

        if !failCandidates.isEmpty {
            // Query WindowServer outside `otherLock` so main-thread `clearOtherDesktopFailures()` never blocks on IPC,
            // and never permanently suppress floating PiP windows whose Spaces can change on return.
            var permanentFails: [CGWindowID] = []
            var newPipBackoffs: [CGWindowID: CGRect] = [:]
            for id in failCandidates {
                let live = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
                if live.flatMap(pipOwner) == nil {
                    permanentFails.append(id)
                } else {
                    newPipBackoffs[id] = live.flatMap(wsFrame) ?? .zero
                }
            }
            if !permanentFails.isEmpty || !newPipBackoffs.isEmpty {
                otherLock.lock()
                for id in permanentFails where otherDesktops[id] == nil && (otherMissed[id]?.n ?? 0) >= 3 {
                    otherFailed.insert(id)
                }
                for (id, bounds) in newPipBackoffs where otherDesktops[id] == nil && (otherMissed[id]?.n ?? 0) >= 3 {
                    pipBackoff[id] = (bounds, finishedAt + 300, finishedAt)
                }
                otherLock.unlock()
            }
        }
        log(
            "chrome: \(totalCount) window(s) on other desktops found in \(tried) tries, \(Int((finishedAt - t0) * 1000)) ms\(abortedAway ? " (paused away)" : notFound.isEmpty ? "" : ", not found: \(notFound.sorted())")"
        )
        if !found.isEmpty { onFound() }
    }
    return snapshot
}
/// Clears off-Space AX lookup failures and backoff timers when returning to Chukki's Space so stranded windows
/// retry immediately, while preserving `pipBackoff` so unmoved ghost PiPs do not trigger repeat 5,000-try storms.
func clearOtherDesktopFailures() {
    otherLock.lock()
    otherFailed.removeAll()
    otherMissed.removeAll()
    otherScanAt = 0
    for (pid, cursor) in otherScanCursor where cursor >= otherDesktopMaxToken {
        otherScanCursor.removeValue(forKey: pid)
    }
    otherLock.unlock()
}
#if HOOKS
    func testSeedOtherDesktopFailure(_ id: CGWindowID, misses: Int = 3, scanAt: Double = 100) {
        otherLock.lock()
        otherMissed[id] = (CACurrentMediaTime(), misses)
        otherFailed.insert(id)
        otherScanAt = scanAt
        otherLock.unlock()
    }
    func testOtherDesktopFailureCounts() -> (failed: Int, missed: Int, scanAt: Double) {
        otherLock.lock()
        defer { otherLock.unlock() }
        return (otherFailed.count, otherMissed.count, otherScanAt)
    }
    func testSeedPipBackoff(_ id: CGWindowID, bounds: CGRect, until: Double) {
        otherLock.lock()
        pipBackoff[id] = (bounds, until, 0)
        otherLock.unlock()
    }
    func testPipBackoffCount() -> Int {
        otherLock.lock()
        defer { otherLock.unlock() }
        return pipBackoff.count
    }
    func testClearPipBackoff() {
        otherLock.lock()
        pipBackoff.removeAll()
        otherLock.unlock()
    }
#endif
/// Read-only lookup into the shared other-desktop AX cache without mutating it or tripping the 10 s global scan gate.
func cachedOtherDesktopWindow(_ id: CGWindowID) -> AXUIElement? {
    otherLock.lock()
    defer { otherLock.unlock() }
    return otherDesktops[id]
}
/// Browser windows on the current Space, by window number. Also snapshots Dia AX private-window markers once per ID.
func axMap(_ pid: pid_t) -> [CGWindowID: AXUIElement] {
    var m: [CGWindowID: AXUIElement] = [:]
    let isDiaLike = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(DiaAdapter.ownsBundle) == true
    for e in axWindows(pid) {
        if let id = axWindowID(e) {
            m[id] = e
            if isDiaLike, DiaAdapter.cachedPrivate(windowID: id) == nil {
                DiaAdapter.recordWindowAX(id: id, element: e)
            }
        }
    }
    return m
}
/// The Accessibility element of window `id`: the known one while it is still that window, else looked up. Any
/// thread; off the main thread it waits for Chrome there (M4, M5).
func axWindow(_ id: CGWindowID, pid: pid_t, known: AXUIElement?) -> AXUIElement? {
    known.flatMap(axWindowID) == id ? known : axMap(pid)[id]
}
/// Chrome's windows that are not tiles (menus, lists, bubbles), with their layer: 101 is the layer of an open menu.
func popupsOf(_ pid: pid_t?, not ids: Set<CGWindowID>, in list: [[String: Any]]) -> [(frame: CGRect, layer: Int)] {
    list.filter {
        ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
            && !ids.contains(($0[kCGWindowNumber as String] as? CGWindowID) ?? 0)
    }
    .compactMap { w in wsFrame(w).map { ($0, (w[kCGWindowLayer as String] as? Int) ?? 0) } }
}

/// A Window Server list row's frame (top-left coordinates); nil when the row has no bounds, never a crash (S6).
func wsFrame(_ w: [String: Any]) -> CGRect? {
    (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
}
/// Where the window is on the screen right now (top-left coordinates, like Accessibility).
func liveFrame(_ id: CGWindowID) -> CGRect? {
    (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first.flatMap(wsFrame)
}

/// Has this app a plain window that you can see, not one on the hidden display?
func showsWindow(_ list: [[String: Any]], of pid: pid_t, notOn hidden: Area) -> Bool {
    list.contains { w in
        (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0
            && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0
            && wsFrame(w).map {
                $0.width > 100 && $0.height > 100 && !hidden.contains(CGPoint(x: $0.midX, y: $0.midY))
            } == true
    }
}
/// A window Chrome is closing stays in the list for seconds, but on no screen.
func onScreen(_ id: CGWindowID) -> Bool {
    (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first?[
        kCGWindowIsOnscreen as String] as? Bool == true
}

/// Browser top-level menu items. Matches English title first, then AX identifier and locale-independent menu-bar
/// shortcut structure (Cmd+N/Cmd+T for File, Shift+Cmd+T/Cmd+Y for History, switchToProfileFromMenu: for Profiles)
/// so File, History, Profiles, and Window actions work in non-English browser locales.
func chromeMenu(_ pid: pid_t, _ name: String) -> [AXUIElement] {  // items in order; a separator has an empty title
    var bar: CFTypeRef?
    guard
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMenuBarAttribute as CFString, &bar)
            == .success,
        let barEl = asAXElement(bar)
    else { return [] }
    let barItems = axKids(barEl)
    guard !barItems.isEmpty else { return [] }
    if let exact = barItems.first(where: {
        (axString($0, kAXTitleAttribute) ?? "").caseInsensitiveCompare(name) == .orderedSame
    }) {
        return axKids(exact).flatMap(axKids)
    }
    let low = name.lowercased()
    if let byID = barItems.first(where: {
        (axString($0, kAXIdentifierAttribute) ?? "").lowercased().contains(low)
    }) {
        return axKids(byID).flatMap(axKids)
    }
    func items(of barItem: AXUIElement) -> [AXUIElement] { axKids(barItem).flatMap(axKids) }
    func hasShortcut(_ list: [AXUIElement], char: String, mods: Int) -> Bool {
        list.contains { el in
            let v = axValues(el, [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute])
            guard let c = (v[0] as? String)?.uppercased(), c == char else { return false }
            let m = (v[1] as? NSNumber)?.intValue ?? 0
            return m == mods
        }
    }
    switch low {
    case "file":
        // macOS HIG places File at index 2 (Apple=0, App=1, File=2); verify via Cmd+N / Cmd+T first.
        let order = (barItems.count > 2 ? [2] : []) + barItems.indices.dropFirst(2).filter { $0 != 2 }
        for idx in order {
            let sub = items(of: barItems[idx])
            if hasShortcut(sub, char: "N", mods: 0) || hasShortcut(sub, char: "T", mods: 0) { return sub }
        }
        return barItems.count > 2 ? items(of: barItems[2]) : []
    case "history":
        let preferred = (barItems.count > 5 ? [5] : []) + barItems.indices.dropFirst(3).filter { $0 != 5 }
        for idx in preferred {
            let sub = items(of: barItems[idx])
            if hasShortcut(sub, char: "T", mods: 1) || hasShortcut(sub, char: "Y", mods: 0) { return sub }
        }
        return barItems.count > 5 ? items(of: barItems[5]) : []
    case "profiles":
        for idx in barItems.indices.dropFirst(4) {
            let sub = items(of: barItems[idx])
            if sub.contains(where: { axString($0, kAXIdentifierAttribute) == "switchToProfileFromMenu:" }) {
                return sub
            }
        }
        return []
    case "window":
        return barItems.count >= 4 ? items(of: barItems[barItems.count - 2]) : []
    default:
        return []
    }
}
/// Chrome's profiles, asked from Chrome itself: the profile lines of its Profiles menu. current = the profile of
/// Chrome's active window. macOS refuses other apps any read of Chrome's data folder (errno 1, measured), so no
/// file is read.
func chromeProfiles(_ pid: pid_t, bundleID: String? = chromeID) -> [(item: AXUIElement, name: String, current: Bool)] {
    (BrowserRegistry.shared.adapter(for: bundleID) ?? ChromiumAdapter()).profiles(pid: pid)
}
/// Chrome's File menu starts with: New tab, New window, New Incognito window, Re-open closed. The order is fixed;
/// the words change with the language.
enum FileItem: Int { case newTab, newWindow, newIncognito, reopenClosed }
func chromeFocusedElement(_ pid: pid_t) -> AXUIElement? {  // the window Chrome itself calls focused
    var f: CFTypeRef?
    guard
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &f)
            == .success
    else { return nil }
    return asAXElement(f)
}
/// The app takes the front. `activate()` alone is dropped when another app is in front (macOS 14 cooperative
/// activation), while the Accessibility front flag is not. window: raised once more after that. An app that comes
/// to the front gives the keyboard to the window it had before, so a raise sent first was lost, and every click on
/// a tile waited about 300 ms for the second one. `still()` runs once on the main thread before dispatch so main
/// and `focusQueue` never bounce or deadlock; `whenFocused` guards retries with `mayFront`.
func bringFront(
    _ app: NSRunningApplication, window: AXUIElement? = nil, if still: @escaping () -> Bool = { true },
    then: @escaping () -> Void = {}
) {  // then: on the main thread, when all of it is done or was not allowed
    let runOnMain = {
        guard still() else {
            then()
            return
        }
        let pid = app.processIdentifier
        focusQueue.async {
            // NSRunningApplication.activate() is cross-process IPC; running it on focusQueue keeps goIn off main.
            app.activate()
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            if let window {
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            }
            DispatchQueue.main.async(execute: then)
        }
    }
    if Thread.isMainThread {
        runOnMain()
    } else {
        DispatchQueue.main.async(execute: runOnMain)
    }
}
func chromeFocused(_ pid: pid_t) -> CGWindowID? { chromeFocusedElement(pid).flatMap(axWindowID) }
/// The browser's main window: the one a popover or dialog that has the focus belongs to.
func chromeMainWindowID(_ pid: pid_t) -> CGWindowID? {
    var m: CFTypeRef?
    guard
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMainWindowAttribute as CFString, &m)
            == .success,
        let elem = asAXElement(m)
    else { return nil }
    return axWindowID(elem)
}
/// Chrome ends a window's title with "Google Chrome – <profile>" when it has more than one profile. This is the
/// truth: the tick in the Profiles menu is stale while Chrome is not the active app.
func profileIn(_ title: String?, bundleID: String? = chromeID) -> String? {
    BrowserRegistry.shared.profileName(from: title, bundleID: bundleID)
}
/// Is a new Chrome window the one you asked for, not one of your own (a page's pop-up, Command-N)? With more than
/// one profile: it has a title, an incognito ask wants an incognito window, a normal ask one of the asked profile
/// (profileIn) or a normal one. ponytail: with one profile nothing tells windows apart, so the first new window is
/// taken; a Chrome-made marker would close it.
func isAskedWindow(
    _ title: String?, profile: String?, incognito: Bool, profiles: Int, bundleID: String? = chromeID
) -> Bool {
    // -1: the count is asked and not here yet (openWindow). A pop-up or your own Command-N in that round trip
    // was taken as the asked window
    guard profiles >= 0 else { return false }
    guard profiles > 1 || incognito else { return true }
    if incognito {
        if !BrowserRegistry.shared.marksPrivateInTitle(for: bundleID) { return true }
        guard let title, !title.isEmpty else { return false }
        return BrowserRegistry.shared.isPrivateWindow(title: title, bundleID: bundleID)
    }
    guard let title, !title.isEmpty else { return false }  // no title yet: asked again at the next look
    return profile.map { profileIn(title, bundleID: bundleID) == $0 }
        ?? !BrowserRegistry.shared.isPrivateWindow(title: title, bundleID: bundleID)
}
@discardableResult func chromeFile(_ pid: pid_t, _ i: FileItem, bundleID: String? = chromeID) -> Bool {
    (BrowserRegistry.shared.anyAdapter(for: bundleID) ?? ChromiumAdapter()).performFileAction(i, pid: pid)
}
/// A browser window of Chrome newer than `id`, as "number WxH". Chrome's own small windows are not one (measured:
/// the toolbar strip of a full-screen window is 1728x124, bubbles are 448x144 and 1298x178). One of these once made
/// a test wait 40 s for a window that never came.
/// True when a newly created browser window is an OAuth/SSO/Passkey/extension/DevTools/dialog/small-bubble popup
/// that must remain visible and interactive on the user's screen instead of being auto-staged onto a hidden display.
func isExcludedPopupWindow(title: String?, documentURL: String?, size: CGSize, isWebApp: Bool) -> Bool {
    let minW: CGFloat = isWebApp ? 360 : 520
    let minH: CGFloat = isWebApp ? 300 : 420
    if size.width < minW || size.height < minH { return true }
    let lowTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let lowURL = (documentURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !lowURL.isEmpty {
        if lowURL.hasPrefix("chrome-extension://") || lowURL.hasPrefix("moz-extension://")
            || lowURL.hasPrefix("safari-web-extension://") || lowURL.hasPrefix("devtools://")
            || lowURL.hasPrefix("chrome://print")
        {
            return true
        }
        let popupSized = size.width < 920 && size.height < 820
        if popupSized {
            let authHosts = [
                "accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
                "auth0.com", "okta.com", "id.apple.com",
            ]
            if authHosts.contains(where: { lowURL.contains($0) }) { return true }
            let authPaths = ["/oauth", "/authorize", "/saml", "/sso/", "/signin", "/v2/signin"]
            if authPaths.contains(where: { lowURL.contains($0) }) { return true }
        }
    }
    if !lowTitle.isEmpty {
        let alwaysExcludedPrefixes = [
            "devtools", "developer tools", "web inspector", "task manager", "print", "page setup",
            "about ", "browser console",
        ]
        if alwaysExcludedPrefixes.contains(where: { lowTitle.hasPrefix($0) && !lowTitle.contains(" - ") }) {
            return true
        }
        let alwaysExcludedTitles: Set<String> = [
            "open", "save", "save as", "print", "page setup", "downloads", "library", "certificate viewer",
            "passkey", "touch id",
        ]
        if alwaysExcludedTitles.contains(lowTitle) { return true }
        let alwaysExcludedSubstrings = [
            "devtools -", "developer tools -", "web inspector", "extension:",
        ]
        if alwaysExcludedSubstrings.contains(where: { lowTitle.contains($0) }) { return true }
        let isExtensionURL =
            lowURL.hasPrefix("chrome-extension://") || lowURL.hasPrefix("moz-extension://")
            || lowURL.hasPrefix("safari-web-extension://")
        // Scope password-manager, wallet, and passkey title matches to compact or extension windows so full-size
        // regular tabs that mention those words still adopt normally.
        if size.width < 960 || size.height < 760 || isExtensionURL {
            let compactExcludedSubstrings = [
                "1password", "bitwarden", "lastpass", "dashlane", "metamask", "phantom wallet", "rabby wallet",
                "passkey", "security key",
            ]
            if compactExcludedSubstrings.contains(where: { lowTitle.contains($0) }) { return true }
        }
        // Compact OAuth / SSO popups stay on the user's screen so login flows remain immediately interactive.
        if size.width < 920 && size.height < 820 {
            let compactAuthMarkers = [
                "oauth", "sso", "authorize ", "authenticate", "single sign-on",
                "sign in - google accounts", "sign in with google", "sign in with apple",
                "sign in to your account", "choose an account",
            ]
            if compactAuthMarkers.contains(where: { lowTitle.contains($0) }) { return true }
        }
    }
    return false
}

/// Pure classifier deciding whether a newly created window (`kAXWindowCreatedNotification`) on an enabled browser
/// should be auto-staged directly into Chukki when `pendingSpot == nil`.
func shouldAutoAdoptNewBrowserWindow(
    role: String?, subrole: String?, isModal: Bool, isFullScreen: Bool, layer: Int, size: CGSize,
    title: String?, documentURL: String?, bundleID: String?, isWebApp: Bool
) -> Bool {
    guard role == kAXWindowRole as String,
        subrole == kAXStandardWindowSubrole as String,
        !isModal, !isFullScreen, layer == 0,
        !isPipTitle(title),
        !isExcludedPopupWindow(title: title, documentURL: documentURL, size: size, isWebApp: isWebApp)
    else { return false }
    if isWebApp { return true }
    guard let title, !title.isEmpty else { return false }
    return isBrowserWindow(title, bundleID: bundleID)
}

/// Pure heuristic detecting whether a new window created on `createdPID` is a tab tear-off from the active tile.
func isLikelyTabTearOff(createdPID: pid_t, activeTilePID: pid_t?, leftMouseDown: Bool, dragLeftAgo: Double) -> Bool {
    guard createdPID > 0, let activeTilePID, activeTilePID == createdPID else { return false }
    return leftMouseDown || (dragLeftAgo >= 0 && dragLeftAgo < 0.6)
}

func newChromeWindow(after id: CGWindowID, pid: pid_t) -> String? {
    for w in (CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]]) ?? [] {
        guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
            let n = w[kCGWindowNumber as String] as? CGWindowID, n > id,
            let r = wsFrame(w), r.width > 300, r.height > 300
        else { continue }
        return "\(n) \(Int(r.width))x\(Int(r.height))"
    }
    return nil
}
