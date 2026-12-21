// Browser engine abstraction: keeps Chromium, Safari/WebKit, and Firefox/Gecko discovery, profiles, tabs, URLs, and
// File actions behind one small contract so adding a new browser is a single adapter rather than branching across
// AX and stage code.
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
    func matches(bundleID: String?, executable: String?) -> Bool
    func isWebApp(bundleID: String?, executable: String?) -> Bool
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool
    func profileName(from title: String?) -> String?
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)]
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
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] { [] }
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool {
        let m = chromeMenu(pid, "File")
        return m.count > item.rawValue
            && AXUIElementPerformAction(m[item.rawValue], kAXPressAction as CFString) == .success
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

/// Chromium-family adapter: Chrome, Beta/Dev/Canary, Chromium, Edge, Brave, Arc, Vivaldi, Opera, Opera GX, and PWAs.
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
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.operasoftware.OperaGX",
    ]
    func isWebApp(bundleID: String?, executable: String?) -> Bool {
        executable == "app_mode_loader"
            || bundleID.map { b in bundleIDs.contains { b.hasPrefix($0 + ".app.") } } == true
    }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        if title.contains(" - Google Chrome") { return true }
        guard let bundleID, bundleID != chromeID, bundleIDs.contains(bundleID) else { return false }
        return !["DevTools", "Picture in Picture"].contains { title.hasPrefix($0) }
    }
    func profileName(from title: String?) -> String? {
        guard let title, let r = title.range(of: "Google Chrome \u{2013} ", options: .backwards) else { return nil }
        return String(title[r.upperBound...])
    }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] {
        chromeMenu(pid, "Profiles").filter { axString($0, kAXIdentifierAttribute) == "switchToProfileFromMenu:" }
            .map { ($0, axString($0, kAXTitleAttribute) ?? "", !(axString($0, "AXMenuItemMarkChar") ?? "").isEmpty) }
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

/// Safari / WebKit adapter: opt-in via Settings > Canvas > Browser engines.
struct SafariAdapter: BrowserAdapter {
    let id = "safari"
    let displayName = "Safari"
    let engine: BrowserEngine = .webkit
    let bundleIDs: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        return !title.hasPrefix("Web Inspector")
    }
    func profileName(from title: String?) -> String? {
        guard let title else { return nil }
        if title.localizedCaseInsensitiveContains("Private Browsing") { return "Private" }
        guard let r = title.range(of: " \u{2014} ", options: .backwards) else { return nil }
        let name = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == "Safari" ? nil : name
    }
}

/// Firefox, Zen Browser, and LibreWolf (Gecko) adapter: opt-in via Settings > Canvas > Browser engines.
struct GeckoAdapter: BrowserAdapter {
    let id = "gecko"
    let displayName = "Firefox & Zen"
    let engine: BrowserEngine = .gecko
    let bundleIDs: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen", "io.gitlab.librewolf-community.librewolf",
    ]
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        return !["About ", "Downloads", "Library"].contains { title.hasPrefix($0) }
    }
    func profileName(from title: String?) -> String? {
        guard let title else { return nil }
        if title.localizedCaseInsensitiveContains("Private Browsing") { return "Private" }
        return nil
    }
}

/// Central registry of browser engines. Defaults to Chromium-only for 100% compatibility; enabling Safari or
/// Firefox & Zen in Settings instantly widens window discovery, tab indexing, and activation.
final class BrowserRegistry {
    static let shared = BrowserRegistry()
    static let allAdapters: [BrowserAdapter] = [ChromiumAdapter(), SafariAdapter(), GeckoAdapter()]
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

    var enabledEngines: Set<BrowserEngine> {
        switch Settings.shared.string("browserEngines") {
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
        enabledAdapters.reduce(into: Set<String>()) { $0.formUnion($1.bundleIDs) }
    }
    func adapter(for bundleID: String?, executable: String? = nil) -> BrowserAdapter? {
        enabledAdapters.first { $0.matches(bundleID: bundleID, executable: executable) }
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
}
