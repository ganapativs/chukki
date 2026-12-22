// Browser engine abstraction: keeps Chromium, Safari/WebKit, and Firefox/Gecko discovery, profiles, private modes,
// title cleaning, tabs, URLs, and File actions behind one contract so adding a browser is a single adapter rather
// than branching across AX and stage code.
import AppKit

enum BrowserEngine: String, CaseIterable, Codable {
    case chromium, webkit, gecko
    var displayName: String {
        switch self {
        case .chromium: "Chromium"
        case .webkit: "Safari"
        case .gecko: "Firefox & Zen"
        }
    }
}

/// Metadata for an installed enabled browser shown in the `+` launcher and context menus.
struct BrowserDescriptor: Equatable, Hashable {
    let bundleID: String
    let shortName: String
    let fullName: String
    let engine: BrowserEngine
    let privateLabel: String
    let url: URL
    let isRunning: Bool
    let pid: pid_t?
}

/// Normalized tab record returned by any BrowserAdapter (from the optional ExtensionBridge or AX tab strip).
struct BrowserTab: Equatable, Hashable, Codable {
    let id: String
    let windowID: CGWindowID
    let index: Int
    let title: String
    let url: String
    let domain: String
    let active: Bool
    let audible: Bool
    let muted: Bool
    let favIconURL: String?

    init(
        id: String, windowID: CGWindowID, index: Int, title: String, url: String = "", domain: String? = nil,
        active: Bool = false, audible: Bool = false, muted: Bool = false, favIconURL: String? = nil
    ) {
        self.id = id
        self.windowID = windowID
        self.index = index
        self.title = title
        self.url = url
        self.domain = domain ?? normalizedDomain(from: url.isEmpty ? title : url) ?? ""
        self.active = active
        self.audible = audible
        self.muted = muted
        self.favIconURL = favIconURL
    }
}

/// Single boundary between Chukki and any browser family. Implementations never touch CanvasView directly.
protocol BrowserAdapter {
    var id: String { get }
    var displayName: String { get }
    var engine: BrowserEngine { get }
    var bundleIDs: Set<String> { get }
    var audioBundlePrefixes: Set<String> { get }
    func matches(bundleID: String?, executable: String?) -> Bool
    func isWebApp(bundleID: String?, executable: String?) -> Bool
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool
    func privateLabel(for bundleID: String?) -> String
    func isPrivateWindow(title: String?) -> Bool
    func marksPrivateInTitle(for bundleID: String?) -> Bool
    func cleanTitle(_ raw: String) -> String
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String]
    func profileName(from title: String?) -> String?
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)]
    func openProfile(_ name: String, incognito: Bool, pid: pid_t, bundleID: String) -> Bool
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab]
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool
    func tabElements(in window: AXUIElement) -> [AXUIElement]
}

extension BrowserAdapter {
    func matches(bundleID: String?, executable: String?) -> Bool {
        bundleID.map(bundleIDs.contains) == true || isWebApp(bundleID: bundleID, executable: executable)
    }
    func isWebApp(bundleID: String?, executable: String?) -> Bool { false }
    var audioBundlePrefixes: Set<String> { [] }
    func privateLabel(for bundleID: String?) -> String { "Private" }
    func isPrivateWindow(title: String?) -> Bool {
        guard let title else { return false }
        return title.localizedCaseInsensitiveContains("private browsing")
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool { true }
    func cleanTitle(_ raw: String) -> String { raw }
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String] { [] }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] { [] }
    func openProfile(_ name: String, incognito: Bool, pid: pid_t, bundleID: String) -> Bool { false }
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool {
        performSemanticFileAction(item, pid: pid)
    }
    func tabElements(in window: AXUIElement) -> [AXUIElement] {
        guard let strip = findTabStrip(window) else { return [] }
        var out: [AXUIElement] = []
        var q = [strip]
        var seen = 0
        while !q.isEmpty, seen < 300 {
            let el = q.removeFirst()
            for kid in axKids(el) {
                seen += 1
                let role = axString(kid, kAXRoleAttribute) ?? ""
                if role == kAXRadioButtonRole {
                    out.append(kid)
                } else if role != "AXButton", role != "AXWebArea" {
                    q.append(kid)
                }
            }
        }
        return out
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        axTabs(for: windowID, ax: ax)
    }
    func axTabs(for windowID: CGWindowID, ax: AXUIElement?) -> [BrowserTab] {
        guard let ax else { return [] }
        return tabElements(in: ax).enumerated().compactMap { i, el in
            let vals = axValues(el, [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute])
            let rawTitle =
                (vals[0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (vals[1] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawTitle.isEmpty else { return nil }
            let clean = soundSaid(title: rawTitle, tabs: []) ?? rawTitle
            let audible =
                rawTitle.localizedCaseInsensitiveContains("audio playing")
                || rawTitle.localizedCaseInsensitiveContains("playing audio")
                || rawTitle.contains("\u{1F50A}")
            let selected = (vals[2] as? NSNumber)?.boolValue == true
            return BrowserTab(
                id: "ax:\(windowID):\(i)", windowID: windowID, index: i, title: clean, active: selected,
                audible: audible)
        }
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool {
        axActivateTab(tab, ax: ax)
    }
    func axActivateTab(_ tab: BrowserTab, ax: AXUIElement?) -> Bool {
        guard let ax else { return false }
        let els = tabElements(in: ax)
        if els.indices.contains(tab.index) {
            return AXUIElementPerformAction(els[tab.index], kAXPressAction as CFString) == .success
        }
        if let match = els.first(where: { el in
            let t = axString(el, kAXTitleAttribute) ?? axString(el, kAXDescriptionAttribute) ?? ""
            return !tab.title.isEmpty && t.localizedCaseInsensitiveContains(tab.title)
        }) {
            return AXUIElementPerformAction(match, kAXPressAction as CFString) == .success
        }
        return false
    }
}

/// Shared semantic File menu press with History fallback for reopen-closed.
private func performSemanticFileAction(_ item: FileItem, pid: pid_t) -> Bool {
    let m = chromeMenu(pid, "File")
    // Semantic title matching avoids clicking "New Tab" or "New Private Window with Tor" when browsers add
    // extra items above or between the classic Chrome File menu slots.
    if let hit = semanticFileItem(item, in: m) {
        return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
    }
    if item == .reopenClosed {
        let hist = chromeMenu(pid, "History")
        if let hit = hist.first(where: { el in
            let t = axString(el, kAXTitleAttribute) ?? ""
            return t.localizedCaseInsensitiveContains("reopen last closed window")
                || t.localizedCaseInsensitiveContains("restore previous")
                || t.localizedCaseInsensitiveContains("recently closed")
        }) {
            return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
        }
    }
    return m.count > item.rawValue
        && AXUIElementPerformAction(m[item.rawValue], kAXPressAction as CFString) == .success
}

/// Finds the right File menu item by title across Chrome, Brave, Edge, Dia, Safari, and Firefox.
func semanticFileItem(_ item: FileItem, in items: [AXUIElement]) -> AXUIElement? {
    func titled(_ el: AXUIElement) -> String {
        (axString(el, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func usable(_ el: AXUIElement) -> Bool {
        axBool(el, kAXEnabledAttribute) || axString(el, kAXEnabledAttribute) == nil
    }
    switch item {
    case .newTab:
        return items.first {
            let t = titled($0).lowercased(); return t == "new tab" && usable($0)
        }
    case .newWindow:
        return items.first {
            let t = titled($0).lowercased()
            return (t == "new window" || t == "new normal window") && usable($0)
        }
            ?? items.first {
                let t = titled($0).lowercased()
                return t.hasPrefix("new ") && t.hasSuffix(" window")
                    && !t.contains("incognito") && !t.contains("private") && !t.contains("tor")
                    && !t.contains("guest") && !t.contains("inprivate") && usable($0)
            }
    case .newIncognito:
        let exact = [
            "new incognito window", "new private window", "new inprivate window", "new private browsing window",
        ]
        return items.first { exact.contains(titled($0).lowercased()) && usable($0) }
            ?? items.first {
                let t = titled($0).lowercased()
                return (t.contains("incognito") || t.contains("inprivate") || t.contains("private"))
                    && t.contains("window") && !t.contains("tor") && usable($0)
            }
    case .reopenClosed:
        return items.first {
            let t = titled($0).lowercased()
            return (t.contains("reopen") || t.contains("restore")) && t.contains("closed") && usable($0)
        }
    }
}

/// Normalizes a URL string or browser title suffix into a lowercase host/domain fingerprint (e.g. "github.com").
func normalizedDomain(from urlOrTitle: String) -> String? {
    let s = urlOrTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    if let url = URL(string: s.contains("://") ? s : "https://\(s)"),
        let host = url.host?.lowercased(), host.contains("."), !host.contains(" ")
    {
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    // Check common browser-window app suffixes when only title is available.
    let low = s.lowercased()
    let known: [(String, String)] = [
        ("youtube music", "music.youtube.com"), ("spotify", "open.spotify.com"),
        ("apple music", "music.apple.com"), ("soundcloud", "soundcloud.com"),
        ("github", "github.com"), ("linear", "linear.app"), ("figma", "figma.com"),
        ("notion", "notion.so"), ("youtube", "youtube.com"),
    ]
    for (needle, domain) in known where low.contains(needle) { return domain }
    return nil
}

/// Strips any known browser suffix (with optional profile or private tag) from a raw window title.
private func stripSuffixes(_ raw: String, markers: [String]) -> String {
    for m in markers {
        if let r = raw.range(of: m, options: .backwards) {
            let head = String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { return head }
        }
    }
    return raw
}

/// Chromium-family adapter: Chrome, Beta/Dev/Canary, Chromium, Edge, Brave, Arc, Dia, Vivaldi, Opera, Opera GX, PWAs.
struct ChromiumAdapter: BrowserAdapter {
    let id = "chromium"
    let displayName = "Chromium"
    let engine: BrowserEngine = .chromium
    let bundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.operasoftware.OperaGX",
    ]
    func isWebApp(bundleID: String?, executable: String?) -> Bool {
        executable == "app_mode_loader"
            || bundleID.map { b in bundleIDs.contains { b.hasPrefix($0 + ".app.") } } == true
    }
    func privateLabel(for bundleID: String?) -> String {
        guard let b = bundleID else { return "Incognito" }
        if b.hasPrefix("com.microsoft.edgemac") { return "InPrivate" }
        if b.hasPrefix("com.brave.Browser") { return "Private" }
        return "Incognito"
    }
    func isPrivateWindow(title: String?) -> Bool {
        guard let title else { return false }
        return title.localizedCaseInsensitiveContains("incognito")
            || title.localizedCaseInsensitiveContains("inprivate")
            || title.localizedCaseInsensitiveContains("(private)")
            || title.localizedCaseInsensitiveContains("new private")
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool {
        // Dia and Arc omit "Incognito" from their AX window titles.
        bundleID != "company.thebrowser.dia" && bundleID != "company.thebrowser.Browser"
    }
    func cleanTitle(_ raw: String) -> String {
        stripSuffixes(
            raw,
            markers: [
                " - Google Chrome", " - Brave", " - Microsoft Edge", " - Dia", " - Chromium", " - Vivaldi",
            ])
    }
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String] {
        // Dia and Arc ignore or choke on Chromium's --new-window/--incognito CLI flags on cold start.
        if bundleID == "company.thebrowser.dia" || bundleID == "company.thebrowser.Browser" { return [] }
        if bundleID.hasPrefix("com.microsoft.edgemac") { return [incognito ? "--inprivate" : "--new-window"] }
        return [incognito ? "--incognito" : "--new-window"]
    }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        if title.contains(" - Google Chrome") { return true }
        guard let bundleID, bundleID != chromeID, bundleIDs.contains(bundleID) else { return false }
        if isPipTitle(title) { return false }
        return !["DevTools", "Task Manager", "About "].contains { title.hasPrefix($0) }
    }
    func profileName(from title: String?) -> String? {
        guard let title else { return nil }
        for brand in ["Google Chrome", "Brave", "Microsoft Edge", "Dia", "Chromium", "Vivaldi"] {
            for sep in [" \u{2013} ", " \u{2014} "] {
                if let r = title.range(of: "\(brand)\(sep)", options: .backwards) {
                    let name = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { return name }
                }
            }
        }
        return nil
    }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] {
        let items = chromeMenu(pid, "Profiles")
        let tagged = items.filter { axString($0, kAXIdentifierAttribute) == "switchToProfileFromMenu:" }
        if !tagged.isEmpty {
            return tagged.map {
                ($0, axString($0, kAXTitleAttribute) ?? "", !(axString($0, "AXMenuItemMarkChar") ?? "").isEmpty)
            }
        }
        // Forks like Brave/Edge/Dia omit Chrome's private menu identifier; collect profile entries before the
        // first separator or management action.
        var out: [(item: AXUIElement, name: String, current: Bool)] = []
        let skip = ["edit", "add ", "manage", "guest", "customize", "sync"]
        for el in items {
            let t = (axString(el, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespaces)
            if t.isEmpty { break }
            let low = t.lowercased()
            if skip.contains(where: { low.hasPrefix($0) || low.contains($0) }) { continue }
            out.append((el, t, !(axString(el, "AXMenuItemMarkChar") ?? "").isEmpty))
        }
        return out
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        if let bridged = BrowserRegistry.externalTabsProvider?(windowID, windowTitle), !bridged.isEmpty {
            return bridged
        }
        return axTabs(for: windowID, ax: ax)
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool {
        if BrowserRegistry.externalTabActivator?(tab) == true { return true }
        return axActivateTab(tab, ax: ax)
    }
}

/// Safari / WebKit adapter: Safari & Safari Technology Preview.
struct SafariAdapter: BrowserAdapter {
    let id = "safari"
    let displayName = "Safari"
    let engine: BrowserEngine = .webkit
    let bundleIDs: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    // macOS emits Safari and Safari TP audio from WebKit GPU/WebContent helper processes.
    let audioBundlePrefixes: Set<String> = ["com.apple.WebKit.GPU", "com.apple.WebKit.WebContent"]
    func privateLabel(for bundleID: String?) -> String { "Private" }
    func isPrivateWindow(title: String?) -> Bool {
        guard let title else { return false }
        let low = title.lowercased()
        return low.contains("private browsing") || low.hasSuffix("— private") || low.hasSuffix("- private")
            || low.contains("private browsing is locked")
    }
    func cleanTitle(_ raw: String) -> String {
        stripSuffixes(
            raw,
            markers: [
                " \u{2014} Private Browsing", " \u{2014} Safari Technology Preview", " \u{2014} Safari",
            ])
    }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        let excluded = [
            "Web Inspector", "Color Panel", "Fonts", "Downloads", "Activity", "General", "Tabs", "AutoFill",
            "Passwords", "Search", "Security", "Privacy", "Websites", "Profiles", "Extensions", "Advanced",
            "Developer", "Feature Flags",
        ]
        if excluded.contains(where: { title == $0 || title.hasPrefix("Web Inspector") }) { return false }
        return true
    }
    func profileName(from title: String?) -> String? {
        guard let title else { return nil }
        if isPrivateWindow(title: title) { return "Private" }
        guard let r = title.range(of: " \u{2014} ", options: .backwards) else { return nil }
        let name = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == "Safari" || name == "Safari Technology Preview" ? nil : name
    }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] {
        // Safari lists named profiles in File as "New <Profile> Window" (or in a Profiles menu on newer builds).
        var out: [(item: AXUIElement, name: String, current: Bool)] = []
        var seen = Set<String>()
        for el in chromeMenu(pid, "File") {
            let t = (axString(el, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("New "), t.hasSuffix(" Window") else { continue }
            let mid = String(t.dropFirst(4).dropLast(7)).trimmingCharacters(in: .whitespaces)
            let low = mid.lowercased()
            if mid.isEmpty || low == "private" || low == "empty" || low == "guest" { continue }
            if seen.insert(mid).inserted {
                out.append((el, mid, !(axString(el, "AXMenuItemMarkChar") ?? "").isEmpty))
            }
        }
        if out.isEmpty {
            let skip = ["manage", "create", "add ", "edit"]
            for el in chromeMenu(pid, "Profiles") {
                let t = (axString(el, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                let low = t.lowercased()
                if skip.contains(where: { low.contains($0) }) { continue }
                if seen.insert(t).inserted {
                    out.append((el, t, !(axString(el, "AXMenuItemMarkChar") ?? "").isEmpty))
                }
            }
        }
        return out
    }
    func openProfile(_ name: String, incognito: Bool, pid: pid_t, bundleID: String) -> Bool {
        let items = chromeMenu(pid, "File")
        let want = incognito ? "New \(name) Private Window" : "New \(name) Window"
        if let el = items.first(where: { (axString($0, kAXTitleAttribute) ?? "") == want }) {
            return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
        }
        if incognito {
            return performFileAction(.newIncognito, pid: pid)
        }
        if let el = items.first(where: { (axString($0, kAXTitleAttribute) ?? "") == "New \(name) Window" }) {
            return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
        }
        return false
    }
}

/// Firefox, Nightly, Developer Edition, Zen Browser, and LibreWolf (Gecko) adapter.
private let geckoWakeLock = NSLock()
private var geckoWokenPIDs: Set<pid_t> = []

/// Requests Gecko's Accessibility tree (`AXManualAccessibility`) once per PID so Firefox exposes its toolbar, tab
/// strip, address field, and web page without triggering window-move animations.
func wakeGeckoAX(pid: pid_t) {
    geckoWakeLock.lock()
    let fresh = geckoWokenPIDs.insert(pid).inserted
    geckoWakeLock.unlock()
    guard fresh else { return }
    AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
}

struct GeckoAdapter: BrowserAdapter {
    let id = "gecko"
    let displayName = "Firefox & Zen"
    let engine: BrowserEngine = .gecko
    let bundleIDs: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "app.zen-browser.zen", "io.gitlab.librewolf-community.librewolf",
    ]
    let audioBundlePrefixes: Set<String> = ["org.mozilla.plugincontainer"]
    func privateLabel(for bundleID: String?) -> String { "Private" }
    func isPrivateWindow(title: String?) -> Bool {
        guard let title else { return false }
        return title.localizedCaseInsensitiveContains("private browsing")
    }
    func cleanTitle(_ raw: String) -> String {
        stripSuffixes(
            raw,
            markers: [
                " \u{2014} Mozilla Firefox Private Browsing", " \u{2014} Mozilla Firefox",
                " \u{2014} Firefox Developer Edition", " \u{2014} Firefox Nightly",
                " \u{2014} Zen Browser", " \u{2014} LibreWolf",
            ])
    }
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String] {
        [incognito ? "-private-window" : "-new-window"]
    }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty, !isPipTitle(title) else { return false }
        return !["About ", "Downloads", "Library", "Page Info", "Browser Console"].contains { title.hasPrefix($0) }
    }
    func profileName(from title: String?) -> String? {
        guard let title else { return nil }
        if isPrivateWindow(title: title) { return "Private" }
        return nil
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        wakeGeckoAX(pid: pid)
        return axTabs(for: windowID, ax: ax)
    }
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool {
        // Gecko drops AXPress on New Window / New Private Window while inactive; activate and post its native
        // shortcut directly to Firefox's PID (Cmd+Shift+P for Private, Cmd+N for New Window).
        if item == .newWindow || item == .newIncognito {
            let app = NSRunningApplication(processIdentifier: pid)
            app?.activate()
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<10 where NSRunningApplication(processIdentifier: pid)?.isActive != true {
                usleep(25_000)
            }
            let key: CGKeyCode = item == .newIncognito ? 0x23 : 0x2D  // ANSI P / N
            let flags: CGEventFlags = item == .newIncognito ? [.maskCommand, .maskShift] : [.maskCommand]
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
            else {
                return performSemanticFileAction(item, pid: pid)
            }
            down.flags = flags
            up.flags = flags
            down.postToPid(pid)
            usleep(15_000)
            up.postToPid(pid)
            return true
        }
        return performSemanticFileAction(item, pid: pid)
    }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] {
        let skip = ["manage profiles", "new profile", "about profiles", "edit profiles"]
        var out: [(item: AXUIElement, name: String, current: Bool)] = []
        for el in chromeMenu(pid, "Profiles") {
            let t = (axString(el, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespaces)
            if t.isEmpty { break }
            let low = t.lowercased()
            if skip.contains(where: { low.hasPrefix($0) }) { continue }
            out.append((el, t, !(axString(el, "AXMenuItemMarkChar") ?? "").isEmpty))
        }
        return out
    }
}

/// Central registry of browser engines. Defaults to Chromium-only for 100% compatibility; enabling Safari or
/// Firefox & Zen in Settings instantly widens window discovery, tab indexing, launcher, and activation.
final class BrowserRegistry {
    static let shared = BrowserRegistry()
    static let allAdapters: [BrowserAdapter] = [ChromiumAdapter(), SafariAdapter(), GeckoAdapter()]
    /// Curated display order for the `+` launcher and context menus.
    static let curatedOrder: [(bundleID: String, shortName: String, fullName: String)] = [
        ("com.google.Chrome", "Chrome", "Google Chrome"),
        ("com.apple.Safari", "Safari", "Safari"),
        ("com.apple.SafariTechnologyPreview", "Safari TP", "Safari Technology Preview"),
        ("org.mozilla.firefox", "Firefox", "Firefox"),
        ("com.brave.Browser", "Brave", "Brave Browser"),
        ("com.microsoft.edgemac", "Edge", "Microsoft Edge"),
        ("company.thebrowser.dia", "Dia", "Dia"),
        ("company.thebrowser.Browser", "Arc", "Arc"),
        ("app.zen-browser.zen", "Zen", "Zen Browser"),
    ]
    /// Optional fast-path hooks wired by ExtensionBridge when enabled and connected.
    static var externalTabsProvider: ((CGWindowID, String) -> [BrowserTab])?
    static var externalTabActivator: ((BrowserTab) -> Bool)?
    static var externalAudibleProvider: (() -> [BrowserTab])?
    static var externalBridgeConnected: (() -> Bool)?
    static var externalTabCloser: ((BrowserTab) -> Bool)?

    var isBridgeConnected: Bool { BrowserRegistry.externalBridgeConnected?() ?? false }
    func bridgeTabs(forWindowID windowID: CGWindowID, title: String) -> [BrowserTab] {
        BrowserRegistry.externalTabsProvider?(windowID, title) ?? []
    }
    func audibleBridgeTabs() -> [BrowserTab] {
        BrowserRegistry.externalAudibleProvider?() ?? []
    }
    func closeBridgeTab(_ tab: BrowserTab) -> Bool {
        BrowserRegistry.externalTabCloser?(tab) ?? false
    }

    static func parseDisabled(_ raw: String) -> Set<String> {
        Set(
            raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
                !$0.isEmpty
            })
    }
    static func formatDisabled(_ ids: Set<String>) -> String {
        ids.filter { !$0.isEmpty }.sorted().joined(separator: ",")
    }
    var disabledBundleIDs: Set<String> {
        BrowserRegistry.parseDisabled(Settings.shared.string(.disabledBrowsers))
    }
    var enabledEngines: Set<BrowserEngine> {
        switch Settings.shared.string(.browserEngines) {
        case "Chromium+Safari": [.chromium, .webkit]
        case "All": Set(BrowserEngine.allCases)
        default: [.chromium]
        }
    }
    var enabledAdapters: [BrowserAdapter] {
        let engines = enabledEngines
        return BrowserRegistry.allAdapters.filter { engines.contains($0.engine) }
    }
    var enabledBundleIDs: Set<String> {
        enabledAdapters.reduce(into: Set<String>()) { $0.formUnion($1.bundleIDs) }.subtracting(disabledBundleIDs)
    }
    /// Expands browser/web-app bundle IDs with engine audio helper prefixes (WebKit GPU/WebContent, Gecko plugincontainer)
    /// and host browsers for web-app shims (`<host>.app.*`) without pulling in unrelated browsers.
    func audioBundlePrefixes(for ids: Set<String>) -> Set<String> {
        var out = ids
        for id in ids {
            if let a = anyAdapter(for: id) {
                out.formUnion(a.audioBundlePrefixes)
            }
            for a in BrowserRegistry.allAdapters {
                for host in a.bundleIDs where id.hasPrefix(host + ".app.") {
                    out.insert(host)
                    out.formUnion(a.audioBundlePrefixes)
                }
            }
        }
        return out
    }
    /// True when any actively outputting Core Audio bundle ID belongs to this tile's browser or its engine helpers.
    func matchesAudioOutput(tileBundleID: String?, outputBundles: Set<String>) -> Bool {
        guard let tileBundleID, !tileBundleID.isEmpty, !outputBundles.isEmpty else { return false }
        let prefixes = audioBundlePrefixes(for: [tileBundleID])
        return outputBundles.contains { active in prefixes.contains { active.hasPrefix($0) } }
    }
    /// Wakes a browser's Accessibility tree off-main when its toolbar/page is still asleep.
    func wakeBrowserAX(bundleID: String?, pid: pid_t) {
        guard let eng = bundleID.flatMap({ anyAdapter(for: $0)?.engine }) else { return }
        switch eng {
        case .gecko: wakeGeckoAX(pid: pid)
        case .chromium: _ = askOpen(pid)
        case .webkit: break
        }
    }
    func adapter(for bundleID: String?, executable: String? = nil) -> BrowserAdapter? {
        if let bundleID, disabledBundleIDs.contains(bundleID) { return nil }
        return enabledAdapters.first { $0.matches(bundleID: bundleID, executable: executable) }
    }
    func anyAdapter(for bundleID: String?, executable: String? = nil) -> BrowserAdapter? {
        BrowserRegistry.allAdapters.first { $0.matches(bundleID: bundleID, executable: executable) }
    }
    func adapter(for app: NSRunningApplication?) -> BrowserAdapter? {
        adapter(for: app?.bundleIdentifier, executable: app?.executableURL?.lastPathComponent)
    }
    func isSupported(bundleID: String?, executable: String?) -> Bool {
        adapter(for: bundleID, executable: executable) != nil
    }
    func isWebApp(bundleID: String?, executable: String?) -> Bool {
        BrowserRegistry.allAdapters.contains { $0.isWebApp(bundleID: bundleID, executable: executable) }
    }
    func isBrowserWindow(title: String?, bundleID: String? = chromeID) -> Bool {
        guard let title else { return false }
        if let bid = bundleID, let a = adapter(for: bid) { return a.isBrowserWindow(title: title, bundleID: bid) }
        return BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })?
            .isBrowserWindow(title: title, bundleID: chromeID) ?? false
    }
    func isPrivateWindow(title: String?, bundleID: String? = chromeID) -> Bool {
        guard let title else { return false }
        let a =
            bundleID.flatMap { anyAdapter(for: $0) }
            ?? BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })
        return a?.isPrivateWindow(title: title) ?? false
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool {
        let a =
            bundleID.flatMap { anyAdapter(for: $0) }
            ?? BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })
        return a?.marksPrivateInTitle(for: bundleID) ?? true
    }
    func privateLabel(for bundleID: String?) -> String {
        let a =
            bundleID.flatMap { anyAdapter(for: $0) }
            ?? BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })
        return a?.privateLabel(for: bundleID) ?? "Private"
    }
    func cleanTitle(_ raw: String, bundleID: String?) -> String {
        let a = bundleID.flatMap { anyAdapter(for: $0) }
        return a?.cleanTitle(raw) ?? raw
    }
    func profileName(from title: String?, bundleID: String? = chromeID) -> String? {
        if let bid = bundleID, let a = adapter(for: bid) { return a.profileName(from: title) }
        return BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })?.profileName(from: title)
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t, bundleID: String?)
        -> [BrowserTab]
    {
        guard let a = adapter(for: bundleID) ?? BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })
        else { return [] }
        return a.tabs(for: windowID, windowTitle: windowTitle, ax: ax, pid: pid)
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t, bundleID: String?) -> Bool {
        guard let a = adapter(for: bundleID) ?? BrowserRegistry.allAdapters.first(where: { $0.engine == .chromium })
        else { return false }
        return a.activateTab(tab, ax: ax, pid: pid)
    }
    /// Every installed enabled browser in curated order, with live running state.
    func installedBrowsers() -> [BrowserDescriptor] {
        installedBrowsers(matching: enabledBundleIDs)
    }
    /// Every installed supported browser across all adapters (enabled or disabled), in curated order.
    func allInstalledBrowsers() -> [BrowserDescriptor] {
        let allIDs = BrowserRegistry.allAdapters.reduce(into: Set<String>()) { $0.formUnion($1.bundleIDs) }
        return installedBrowsers(matching: allIDs)
    }
    private func installedBrowsers(matching allowed: Set<String>) -> [BrowserDescriptor] {
        let runningByID = Dictionary(
            NSWorkspace.shared.runningApplications.compactMap { app -> (String, NSRunningApplication)? in
                guard let id = app.bundleIdentifier, allowed.contains(id) else { return nil }
                return (id, app)
            },
            uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var out: [BrowserDescriptor] = []
        func appendDescriptor(bundleID: String, shortName: String, fullName: String) {
            guard allowed.contains(bundleID), seen.insert(bundleID).inserted,
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
                let a = anyAdapter(for: bundleID)
            else { return }
            let app = runningByID[bundleID]
            out.append(
                BrowserDescriptor(
                    bundleID: bundleID, shortName: shortName, fullName: fullName, engine: a.engine,
                    privateLabel: a.privateLabel(for: bundleID), url: url,
                    isRunning: app != nil, pid: app?.processIdentifier))
        }
        for item in BrowserRegistry.curatedOrder {
            appendDescriptor(bundleID: item.bundleID, shortName: item.shortName, fullName: item.fullName)
        }
        for id in allowed.sorted() where !seen.contains(id) {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            appendDescriptor(bundleID: id, shortName: name, fullName: name)
        }
        return out
    }
    func isBrowserEnabled(_ bundleID: String) -> Bool {
        enabledBundleIDs.contains(bundleID)
    }
    /// Toggles one browser individually. Never leaves zero enabled browsers, and automatically promotes
    /// `browserEngines` to `"All"` (while keeping previously off browsers off) so turning on Safari or
    /// Firefox works in one click without unexpectedly enabling other browsers.
    @discardableResult func setBrowserEnabled(_ bundleID: String, enabled: Bool) -> Bool {
        let installed = allInstalledBrowsers()
        let enabledSet = enabledBundleIDs
        var disabled = disabledBundleIDs
        if !enabled {
            let activeInstalled = installed.filter { enabledSet.contains($0.bundleID) }
            if activeInstalled.count <= 1, enabledSet.contains(bundleID) {
                return false
            }
            disabled.insert(bundleID)
            Settings.shared.set(.disabledBrowsers, BrowserRegistry.formatDisabled(disabled))
            return true
        }
        guard let target = anyAdapter(for: bundleID) else { return false }
        if !enabledEngines.contains(target.engine) {
            for b in installed where !enabledSet.contains(b.bundleID) && b.bundleID != bundleID {
                disabled.insert(b.bundleID)
            }
            disabled.remove(bundleID)
            Settings.shared.set(.disabledBrowsers, BrowserRegistry.formatDisabled(disabled))
            Settings.shared.set(.browserEngines, "All")
        } else {
            disabled.remove(bundleID)
            Settings.shared.set(.disabledBrowsers, BrowserRegistry.formatDisabled(disabled))
        }
        return true
    }
    func enableAllInstalledBrowsers() {
        Settings.shared.set(.disabledBrowsers, "")
        Settings.shared.set(.browserEngines, "All")
    }
    /// Chromium web app shims installed under ~/Applications/<Browser> Apps.localized.
    func webAppURLs() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let shims = ((try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []).filter {
            $0.pathExtension == "localized"
        }
        .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        .filter { Bundle(url: $0)?.object(forInfoDictionaryKey: "CrAppModeShortcutID") != nil }
        return shims.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    var anyEnabledBrowserRunning: Bool {
        let ids = enabledBundleIDs
        return NSWorkspace.shared.runningApplications.contains { app in
            app.bundleIdentifier.map(ids.contains) == true
        }
    }
    var anyEnabledBrowserInstalled: Bool {
        enabledBundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }
}
