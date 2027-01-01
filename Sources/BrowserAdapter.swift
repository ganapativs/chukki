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
    var marksAudioInTitle: Bool { get }
    func cleanTitle(_ raw: String) -> String
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String]
    func profileName(from title: String?) -> String?
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)]
    func openProfile(_ name: String, incognito: Bool, pid: pid_t, bundleID: String) -> Bool
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab]
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool
    func tabElements(in window: AXUIElement) -> [AXUIElement]
    func fastTabCount(
        windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?)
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
        // The browser's own mark only: a page about private browsing is not a private window.
        return title.range(
            of: #"(\u2014.*|, )private browsing$|^private browsing( is locked.*)?$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool { true }
    var marksAudioInTitle: Bool { false }
    func cleanTitle(_ raw: String) -> String { raw }
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String] { [] }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] { [] }
    func openProfile(_ name: String, incognito: Bool, pid: pid_t, bundleID: String) -> Bool { false }
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool {
        performSemanticFileAction(item, pid: pid, byPlace: engine == .chromium, engine: engine)
    }
    func tabElements(in window: AXUIElement) -> [AXUIElement] {
        collectTabGroupElements(in: window)
    }
    func fastTabCount(
        windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?) {
        guard let ax else { return (.unknown, nil) }
        let (res, strip) = countTabStrips(in: ax, cachedStrip: cachedStrip, deadline: deadline)
        return res == .exact(0) ? (.unknown, nil) : (res, strip)
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        axTabs(for: windowID, windowTitle: windowTitle, ax: ax)
    }
    func axTabs(for windowID: CGWindowID, ax: AXUIElement?) -> [BrowserTab] {
        axTabs(for: windowID, windowTitle: "", ax: ax)
    }
    func axTabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?) -> [BrowserTab] {
        guard let ax else { return [] }
        let els = tabElements(in: ax)
        let cleanedWin = cleanTitle(windowTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        var built: [BrowserTab] = []
        built.reserveCapacity(max(els.count, 1))
        for (i, el) in els.enumerated() {
            let vals = axValues(
                el, [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXSelectedAttribute])
            var rawTitle =
                [vals[0], vals[1]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            if rawTitle.isEmpty {
                rawTitle = axTabTitleFallback(el)
            }
            guard !rawTitle.isEmpty else { continue }
            let clean = tabWords(rawTitle)
            guard !clean.isEmpty else { continue }
            let audible =
                rawTitle.localizedCaseInsensitiveContains("audio playing")
                || rawTitle.localizedCaseInsensitiveContains("playing audio")
                || rawTitle.contains("\u{1F50A}")
            let selected =
                (vals[2] as? NSNumber)?.boolValue == true
                || (vals[3] as? Bool) == true
            built.append(
                BrowserTab(
                    id: "ax:\(windowID):\(i)", windowID: windowID, index: i, title: clean, active: selected,
                    audible: audible))
        }
        // If no tab reported selected explicitly, mark the tab matching the active window title.
        if !built.isEmpty, !built.contains(where: \.active), !cleanedWin.isEmpty,
            let matchIdx = built.firstIndex(where: { titlesMatch($0.title, cleanedWin) })
        {
            let m = built[matchIdx]
            built[matchIdx] = BrowserTab(
                id: m.id, windowID: m.windowID, index: m.index, title: m.title, url: m.url, domain: m.domain,
                active: true, audible: m.audible, muted: m.muted, favIconURL: m.favIconURL)
        }
        // Browsers like Safari and Dia hide the tab bar when only 1 tab is open: index that active tab cleanly.
        if built.isEmpty, !cleanedWin.isEmpty {
            let clean = tabWords(cleanedWin)
            let audible =
                windowTitle.localizedCaseInsensitiveContains("audio playing")
                || windowTitle.localizedCaseInsensitiveContains("playing audio")
                || windowTitle.contains("\u{1F50A}")
            return [
                BrowserTab(
                    id: "ax:\(windowID):single", windowID: windowID, index: 0, title: clean, active: true,
                    audible: audible)
            ]
        }
        return built
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool {
        axActivateTab(tab, ax: ax)
    }
    func axActivateTab(_ tab: BrowserTab, ax: AXUIElement?) -> Bool {
        if tab.id.hasSuffix(":single") { return true }
        guard let ax else { return false }
        let els = tabElements(in: ax)
        if els.indices.contains(tab.index), pressOrSelectTabElement(els[tab.index]) {
            return true
        }
        if let match = els.first(where: { el in
            let t =
                [axString(el, kAXTitleAttribute), axString(el, kAXDescriptionAttribute)]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? axTabTitleFallback(el)
            return !tab.title.isEmpty && t.localizedCaseInsensitiveContains(tab.title)
        }) {
            return pressOrSelectTabElement(match)
        }
        return false
    }
}

/// Counts tab elements inside one AXTabGroup by reading [kAXRoleAttribute, kAXSubroleAttribute] only (skipping titles
/// and fallbacks) with a hard node/tab/deadline cap so multi-tab close checks complete in a few milliseconds.
func countTabElements(in strip: AXUIElement, deadline: Double, cap: Int = 200) -> TabCountResult {
    var q = [strip]
    var qi = 0
    var seen = 0
    var count = 0
    let maxNodes = 350
    while qi < q.count, seen < maxNodes {
        if CACurrentMediaTime() >= deadline { return count >= 2 ? .atLeast(count) : .unknown }
        let el = q[qi]
        qi += 1
        for kid in axKids(el) {
            if CACurrentMediaTime() >= deadline { return count >= 2 ? .atLeast(count) : .unknown }
            seen += 1
            let v = axValues(kid, [kAXRoleAttribute, kAXSubroleAttribute])
            let role = v[0] as? String ?? ""
            let subrole = v[1] as? String ?? ""
            if role == kAXRadioButtonRole || subrole == "AXTabButton" || role == "AXTab" {
                count += 1
                if count >= cap { return .atLeast(count) }
            } else if role != kAXButtonRole, role != "AXWebArea", role != "AXMenuBar", role != "AXMenu" {
                q.append(kid)
            }
            if seen >= maxNodes {
                return count >= 2 ? .atLeast(count) : .unknown
            }
        }
    }
    return .exact(count)
}

/// Shared fast tab-strip counter: reuses a cached AXTabGroup first, then discovers strips on demand within `deadline`.
/// Returns `.exact(0)` only when no tab strips yielded tabs before `deadline` so each adapter can apply its own
/// single-tab hidden-bar vs unknown rule.
func countTabStrips(
    in ax: AXUIElement, cachedStrip: AXUIElement?, deadline: Double
) -> (count: TabCountResult, strip: AXUIElement?) {
    if CACurrentMediaTime() >= deadline { return (.unknown, cachedStrip) }
    if let strip = cachedStrip {
        let res = countTabElements(in: strip, deadline: deadline)
        switch res {
        case .exact(let n) where n >= 1: return (.exact(n), strip)
        case .atLeast(let n): return (.atLeast(n), strip)
        case .unknown:
            if CACurrentMediaTime() >= deadline { return (.unknown, strip) }
        case .exact:
            break  // stale or collapsed cached strip: rescan window strips below
        }
    }
    let strips = findTabStrips(ax, deadline: deadline)
    if CACurrentMediaTime() >= deadline { return (.unknown, nil) }
    var total = 0
    var primaryStrip: AXUIElement?
    var primaryHasTabs = false
    for strip in strips {
        let remainingCap = max(2, 200 - total)
        switch countTabElements(in: strip, deadline: deadline, cap: remainingCap) {
        case .exact(let n):
            if primaryStrip == nil || (n > 0 && !primaryHasTabs) {
                primaryStrip = strip
                if n > 0 { primaryHasTabs = true }
            }
            total += n
            if total >= 200 { return (.atLeast(total), primaryStrip) }
        case .atLeast(let n):
            if primaryStrip == nil || !primaryHasTabs {
                primaryStrip = strip
                primaryHasTabs = true
            }
            return (.atLeast(total + n), primaryStrip)
        case .unknown:
            return (total >= 2 ? .atLeast(total) : .unknown, primaryStrip ?? strip)
        }
    }
    return (.exact(total), primaryStrip)
}

/// Extracts tab elements across all AXTabGroup strips (both top horizontal and vertical sidebar tab groups).
func collectTabGroupElements(in window: AXUIElement) -> [AXUIElement] {
    let strips = findTabStrips(window)
    guard !strips.isEmpty else { return [] }
    var out: [AXUIElement] = []
    for strip in strips {
        var q = [strip]
        var seen = 0
        var groupTabs: [AXUIElement] = []
        while !q.isEmpty, seen < 350 {
            let el = q.removeFirst()
            for kid in axKids(el) {
                seen += 1
                let v = axValues(kid, [kAXRoleAttribute, kAXSubroleAttribute])
                let role = v[0] as? String ?? ""
                let subrole = v[1] as? String ?? ""
                if role == kAXRadioButtonRole || subrole == "AXTabButton" || role == "AXTab" {
                    groupTabs.append(kid)
                } else if role != kAXButtonRole, role != "AXWebArea" {
                    q.append(kid)
                }
            }
        }
        if !groupTabs.isEmpty { out += groupTabs }
    }
    return out
}

/// Reads a tab's label from child static text when an outline/sidebar tab container has no direct AXTitle.
func axTabTitleFallback(_ el: AXUIElement) -> String {
    var q: [(AXUIElement, Int)] = [(el, 0)]
    var seen = 0
    while !q.isEmpty, seen < 20 {
        let (cur, depth) = q.removeFirst()
        seen += 1
        var role = ""
        if depth > 0 {
            let v = axValues(cur, [kAXRoleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute])
            role = v[0] as? String ?? ""
            if role == kAXButtonRole {
                let bText = ((v[1] as? String) ?? (v[3] as? String) ?? "").lowercased()
                if bText.contains("close") || bText.contains("mute") { continue }
            }
            if role == kAXStaticTextRole || role == "AXCell" || role == kAXRadioButtonRole {
                let candidate =
                    ((v[1] as? String) ?? (v[2] as? String) ?? (v[3] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
        }
        if depth < 3, role != "AXWebArea" {
            for k in axKids(cur) { q.append((k, depth + 1)) }
        }
    }
    return ""
}

/// Activates a tab element across Chromium, WebKit, Gecko, and SwiftUI sidebar tab rows.
func pressOrSelectTabElement(_ el: AXUIElement) -> Bool {
    if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return true }
    if AXUIElementPerformAction(el, kAXConfirmAction as CFString) == .success { return true }
    if AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return true }
    if AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, NSNumber(value: 1)) == .success { return true }
    for kid in axKids(el).prefix(4) {
        let role = axString(kid, kAXRoleAttribute) ?? ""
        let title = (axString(kid, kAXTitleAttribute) ?? axString(kid, kAXDescriptionAttribute) ?? "").lowercased()
        if title.contains("close") || title.contains("mute") { continue }
        if (role == "AXCell" || role == kAXButtonRole || role == kAXRadioButtonRole),
            AXUIElementPerformAction(kid, kAXPressAction as CFString) == .success
        {
            return true
        }
    }
    return false
}

/// Pure, testable descriptor for locale-independent menu shortcut + identifier + title matching.
struct MenuItemDescriptor: Equatable {
    let title: String
    let identifier: String?
    let cmdChar: String?
    let cmdModifiers: Int
    let enabled: Bool

    init(title: String, identifier: String? = nil, cmdChar: String? = nil, cmdModifiers: Int = 0, enabled: Bool = true)
    {
        self.title = title
        self.identifier = identifier
        self.cmdChar = cmdChar
        self.cmdModifiers = cmdModifiers
        self.enabled = enabled
    }
}

/// Matches File/History menu items by AX shortcut (Cmd+N, Shift+Cmd+N, Shift+Cmd+P, Cmd+T, Shift+Cmd+T) and
/// kAXIdentifierAttribute first so non-English browser UIs never depend on English menu titles.
func matchSemanticFileItemIndex(
    _ item: FileItem, in items: [MenuItemDescriptor], isHistoryMenu: Bool = false, engine: BrowserEngine? = nil
) -> Int? {
    let usable = items.indices.filter { items[$0].enabled }
    guard !usable.isEmpty else { return nil }
    func charOf(_ i: Int) -> String { (items[i].cmdChar ?? "").trimmingCharacters(in: .whitespaces).uppercased() }
    func idOf(_ i: Int) -> String { (items[i].identifier ?? "").trimmingCharacters(in: .whitespaces) }
    func titleLow(_ i: Int) -> String { items[i].title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    // 1. AX shortcut attributes: kAXMenuItemModifierNone == 0 (Cmd), kAXMenuItemModifierShift == 1 (Shift+Cmd).
    switch item {
    case .newTab where !isHistoryMenu:
        if let hit = usable.first(where: { charOf($0) == "T" && items[$0].cmdModifiers == 0 }) { return hit }
    case .newWindow where !isHistoryMenu:
        if let hit = usable.first(where: { charOf($0) == "N" && items[$0].cmdModifiers == 0 }) { return hit }
    case .newIncognito where !isHistoryMenu:
        // Shift+Cmd+N covers Chrome, Brave (skipping Opt+Shift+Cmd+N Tor == 3), Edge, Dia, Safari, and Safari TP.
        if let hit = usable.first(where: { charOf($0) == "N" && items[$0].cmdModifiers == 1 }) { return hit }
        // Shift+Cmd+P covers Firefox & Zen Private Window while excluding Safari/Chromium Page Setup (runPageLayout:).
        if let hit = usable.first(where: {
            charOf($0) == "P" && items[$0].cmdModifiers == 1
                && idOf($0) != "runPageLayout:"
                && !titleLow($0).contains("page setup")
                && (engine == .gecko || engine == nil)
        }) {
            return hit
        }
    case .reopenClosed:
        if let hit = usable.first(where: { charOf($0) == "T" && items[$0].cmdModifiers == 1 }) { return hit }
        if isHistoryMenu, let hit = usable.first(where: { charOf($0) == "N" && items[$0].cmdModifiers == 1 }) {
            return hit
        }
    default:
        break
    }

    // 2. Stable AppKit/Chromium/Gecko AX identifiers.
    let knownIDs: Set<String> =
        switch item {
        case .newTab: ["commandNewTab:", "newTab:", "IDC_NEW_TAB", "menu_newNavigatorTab"]
        case .newWindow: ["commandNewWindow:", "newDocument:", "newWindow:", "IDC_NEW_WINDOW", "menu_newNavigator"]
        case .newIncognito:
            [
                "commandNewIncognitoWindow:", "newPrivateWindow:", "IDC_NEW_INCOGNITO_WINDOW",
                "menu_newPrivateWindow",
            ]
        case .reopenClosed:
            [
                "IDC_RESTORE_TAB", "reopenLastClosedWindowOrTab:", "_reopenLastClosedTab:",
                "reopenLastClosedWindow:", "commandRestoreTab:", "History:UndoCloseTab", "History:UndoCloseWindow",
            ]
        }
    if let hit = usable.first(where: { knownIDs.contains(idOf($0)) }) { return hit }

    // 3. English title fallback.
    switch item {
    case .newTab:
        return usable.first { titleLow($0) == "new tab" }
    case .newWindow:
        return usable.first {
            let t = titleLow($0)
            return t == "new window" || t == "new normal window"
        }
            ?? usable.first {
                let t = titleLow($0)
                return t.hasPrefix("new ") && t.hasSuffix(" window")
                    && !t.contains("incognito") && !t.contains("private") && !t.contains("tor")
                    && !t.contains("guest") && !t.contains("inprivate")
            }
    case .newIncognito:
        let exact: Set<String> = [
            "new incognito window", "new private window", "new inprivate window", "new private browsing window",
        ]
        return usable.first { exact.contains(titleLow($0)) }
            ?? usable.first {
                let t = titleLow($0)
                return (t.contains("incognito") || t.contains("inprivate") || t.contains("private"))
                    && t.contains("window") && !t.contains("tor")
            }
    case .reopenClosed:
        return usable.first {
            let t = titleLow($0)
            return (t.contains("reopen") || t.contains("restore")) && t.contains("closed")
        }
    }
}

/// Shared semantic File menu press with History fallback for reopen-closed.
private func performSemanticFileAction(
    _ item: FileItem, pid: pid_t, byPlace: Bool, engine: BrowserEngine? = nil
) -> Bool {
    let m = chromeMenu(pid, "File")
    if let hit = semanticFileItem(item, in: m, isHistoryMenu: false, engine: engine) {
        return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
    }
    if item == .reopenClosed {
        let hist = chromeMenu(pid, "History")
        if let hit = semanticFileItem(.reopenClosed, in: hist, isHistoryMenu: true, engine: engine) {
            return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
        }
    }
    return byPlace && m.count > item.rawValue
        && AXUIElementPerformAction(m[item.rawValue], kAXPressAction as CFString) == .success
}

/// Finds the right File or History menu item across all 7 browsers regardless of system display language.
/// Short-circuits immediately on the highest-priority tier-1 shortcut match (Cmd+N, Cmd+T, Shift+Cmd+N, Shift+Cmd+T)
/// to avoid ~20 sequential AX IPCs when opening a new window.
func semanticFileItem(
    _ item: FileItem, in items: [AXUIElement], isHistoryMenu: Bool = false, engine: BrowserEngine? = nil
) -> AXUIElement? {
    var descriptors: [MenuItemDescriptor] = []
    descriptors.reserveCapacity(items.count)
    for el in items {
        let v = axValues(
            el,
            [
                kAXTitleAttribute, kAXIdentifierAttribute, kAXMenuItemCmdCharAttribute,
                kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute,
            ])
        let title = (v[0] as? String) ?? ""
        let id = v[1] as? String
        let cmdChar = v[2] as? String
        let mods = (v[3] as? NSNumber)?.intValue ?? 0
        let enabled = (v[4] as? Bool) ?? true
        if enabled {
            let ch = (cmdChar ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            switch item {
            case .newTab where !isHistoryMenu && ch == "T" && mods == 0:
                return el
            case .newWindow where !isHistoryMenu && ch == "N" && mods == 0:
                return el
            case .newIncognito where !isHistoryMenu && ch == "N" && mods == 1:
                return el
            case .reopenClosed where ch == "T" && mods == 1:
                return el
            default:
                break
            }
        }
        descriptors.append(
            MenuItemDescriptor(
                title: title, identifier: id, cmdChar: cmdChar, cmdModifiers: mods, enabled: enabled))
    }
    guard
        let idx = matchSemanticFileItemIndex(
            item, in: descriptors, isHistoryMenu: isHistoryMenu, engine: engine)
    else { return nil }
    return items[idx]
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

/// Strips any known browser suffix (with optional profile or private tag) from a raw window title. The last one in it:
/// the page's own title can name another browser.
private func stripSuffixes(_ raw: String, markers: [String]) -> String {
    guard let end = markers.compactMap({ raw.range(of: $0, options: .backwards)?.lowerBound }).max() else { return raw }
    let head = raw[..<end].trimmingCharacters(in: .whitespaces)
    return head.isEmpty ? raw : head
}
/// Whether a line of a Profiles menu names a profile, not a command that manages them.
func isProfileName(_ line: String) -> Bool {
    let low = line.lowercased()
    let first = String(low.prefix { $0.isLetter })
    return !low.isEmpty && !low.contains("guest") && !low.hasPrefix("new profile") && !low.hasPrefix("about profiles")
        && !["edit", "add", "manage", "customize", "sync", "create"].contains(first)
}
private func menuProfile(_ el: AXUIElement) -> (item: AXUIElement, name: String, current: Bool) {
    let v = axValues(el, [kAXTitleAttribute, "AXMenuItemMarkChar"])
    return (
        el, ((v[0] as? String) ?? "").trimmingCharacters(in: .whitespaces),
        !((v[1] as? String) ?? "").isEmpty
    )
}
/// The profiles in a Profiles menu: its lines before the first separator.
private func menuProfiles(_ items: [AXUIElement]) -> [(item: AXUIElement, name: String, current: Bool)] {
    var out: [(item: AXUIElement, name: String, current: Bool)] = []
    for el in items {
        let p = menuProfile(el)
        if p.name.isEmpty { break }
        if isProfileName(p.name) { out.append(p) }
    }
    return out
}

/// Short-lived per-PID cache of Chromium profile menu items so repeated `chromeProfiles(pid)` calls
/// (e.g., `openWindow` when `profile == nil` or polling active checkmark) skip re-walking the menu bar.
private let profileMenuCacheLock = NSLock()
private var profileMenuCache: [pid_t: (items: [(item: AXUIElement, name: String)], at: Double)] = [:]

/// Dia & Arc adapter: custom SwiftUI/AppKit chrome over Chromium web views, supporting sidebar/toolbar tab
/// indexing and AX marker detection for pre-existing Private/Incognito windows that omit "Incognito" from titles.
struct DiaAdapter: BrowserAdapter {
    let id = "dia"
    let displayName = "Dia"
    let engine: BrowserEngine = .chromium
    let bundleIDs: Set<String> = ["company.thebrowser.dia", "company.thebrowser.Browser"]

    private static let cacheLock = NSLock()
    private static var privateByWindowID: [CGWindowID: (title: String, isPrivate: Bool, at: Double)] = [:]

    static func ownsBundle(_ bundleID: String) -> Bool {
        bundleID == "company.thebrowser.dia" || bundleID == "company.thebrowser.Browser"
    }

    /// Pure marker check for Dia/Arc AX window attributes and non-web chrome badge attributes.
    static func hasPrivateAXMarker(
        windowSubrole: String?, windowDescription: String?, windowRoleDescription: String?,
        windowIdentifier: String?, windowHelp: String?,
        chromeBadges: [(role: String, identifier: String?, description: String?, title: String?)]
    ) -> Bool {
        let winTokens = [
            windowSubrole, windowDescription, windowRoleDescription, windowIdentifier, windowHelp,
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        for tok in winTokens {
            if tok.contains("incognito") || tok.contains("private") || tok.contains("ephemeral")
                || tok.contains("off-the-record") || tok == "otr"
            {
                return true
            }
        }
        let actionPrefixes = ["new ", "open ", "close ", "switch "]
        for badge in chromeBadges {
            if badge.role == kAXRadioButtonRole || badge.role == "AXTab" { continue }
            if let id = badge.identifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty {
                if id.contains("incognito") || id.contains("private") || id.contains("ephemeral")
                    || id.contains("otr")
                {
                    if !actionPrefixes.contains(where: id.hasPrefix) && !id.contains("newprivate")
                        && !id.contains("newincognito")
                    {
                        return true
                    }
                }
            }
            for raw in [badge.description, badge.title] {
                guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else {
                    continue
                }
                if actionPrefixes.contains(where: s.hasPrefix) { continue }
                if s == "incognito" || s == "private" || s == "private window" || s == "incognito window"
                    || s == "private browsing" || s == "incognito mode" || s == "private mode"
                {
                    return true
                }
            }
        }
        return false
    }

    static func inspectPrivateWindow(_ ax: AXUIElement, title: String? = nil) -> Bool {
        let winVals = axValues(
            ax,
            [
                kAXTitleAttribute, kAXSubroleAttribute, kAXDescriptionAttribute, kAXRoleDescriptionAttribute,
                kAXIdentifierAttribute, kAXHelpAttribute,
            ])
        let resolvedTitle = title ?? (winVals[0] as? String)
        if ChromiumAdapter().isPrivateWindow(title: resolvedTitle) { return true }
        var q = axKids(ax)
        var seen = 0
        var badges: [(role: String, identifier: String?, description: String?, title: String?)] = []
        while !q.isEmpty, seen < 90 {
            let el = q.removeFirst()
            seen += 1
            let v = axValues(
                el,
                [
                    kAXRoleAttribute, kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute,
                    kAXChildrenAttribute,
                ])
            let role = v[0] as? String ?? ""
            if role == "AXWebArea" || role == kAXTabGroupRole || role == "AXMenuBar" || role == "AXMenu" {
                continue
            }
            badges.append((role, v[1] as? String, v[2] as? String, v[3] as? String))
            if seen < 70, let kids = v[4] as? [AXUIElement] {
                q += kids.prefix(12)
            }
        }
        return hasPrivateAXMarker(
            windowSubrole: winVals[1] as? String, windowDescription: winVals[2] as? String,
            windowRoleDescription: winVals[3] as? String, windowIdentifier: winVals[4] as? String,
            windowHelp: winVals[5] as? String, chromeBadges: badges)
    }

    static func recordWindowAX(id: CGWindowID, element: AXUIElement) {
        // Once a window, and before this look goes on (off the main thread already): a private window that is not known
        // as one yet would have its title saved.
        cacheLock.lock()
        let known = privateByWindowID[id] != nil
        cacheLock.unlock()
        guard !known else { return }
        let title = axString(element, kAXTitleAttribute) ?? ""
        let priv = inspectPrivateWindow(element, title: title)
        let now = CACurrentMediaTime()
        cacheLock.lock()
        privateByWindowID[id] = (title, priv, now)
        if privateByWindowID.count > 128 {
            privateByWindowID = privateByWindowID.filter { now - $0.value.at < 3600 }
        }
        cacheLock.unlock()
    }

    static func prune(keeping alive: Set<CGWindowID>) {
        cacheLock.lock()
        privateByWindowID = privateByWindowID.filter { alive.contains($0.key) }
        cacheLock.unlock()
    }

    static func cachedPrivate(windowID: CGWindowID, updatedTitle: String? = nil) -> Bool? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard var entry = privateByWindowID[windowID] else { return nil }
        if let updatedTitle, !updatedTitle.isEmpty, entry.title != updatedTitle {
            entry.title = updatedTitle
            privateByWindowID[windowID] = entry
        }
        return entry.isPrivate
    }

    static func cachedPrivateForTitle(_ title: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        cacheLock.lock()
        let matches = privateByWindowID.values.filter { $0.title == title }
        cacheLock.unlock()
        return !matches.isEmpty && matches.allSatisfy(\.isPrivate)
    }

    func privateLabel(for bundleID: String?) -> String { "Incognito" }
    func isPrivateWindow(title: String?) -> Bool {
        ChromiumAdapter().isPrivateWindow(title: title) || DiaAdapter.cachedPrivateForTitle(title)
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool { false }
    func cleanTitle(_ raw: String) -> String {
        stripSuffixes(raw, markers: [" - Dia", " - Arc"])
    }
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String] { [] }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        ChromiumAdapter().isBrowserWindow(title: title, bundleID: bundleID)
    }
    func profileName(from title: String?) -> String? {
        ChromiumAdapter().profileName(from: title)
    }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] {
        menuProfiles(chromeMenu(pid, "Profiles"))
    }

    /// Pure classifier for sidebar/toolbar tab items in Dia & Arc custom SwiftUI window chrome.
    static func isSidebarOrToolbarTabNode(
        role: String, subrole: String?, roleDescription: String?, identifier: String?, label: String
    ) -> Bool {
        if subrole == "AXTabButton" || role == "AXTab" || role == kAXRadioButtonRole { return true }
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLabel.isEmpty else { return false }
        let lowLabel = cleanLabel.lowercased()
        let excludedLabels: Set<String> = [
            "close", "new tab", "back", "forward", "reload", "stop", "sidebar", "toggle sidebar",
            "downloads", "extensions", "share", "more", "split", "archive", "library", "settings",
            "mute", "unmute", "search", "find",
        ]
        if excludedLabels.contains(lowLabel) || lowLabel.hasPrefix("close ") || lowLabel.hasPrefix("new ") {
            return false
        }
        if let rd = roleDescription?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), rd == "tab" {
            return true
        }
        if let id = identifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty {
            if (id.contains("tabitem") || id.contains("tab-item") || id.contains("tab_item")
                || id.contains("sidebartab") || id.contains("pinnedtab") || id.hasSuffix(".tab"))
                && !id.contains("new") && !id.contains("close")
            {
                return true
            }
        }
        return role == "AXOutlineRow" || role == "AXRow"
    }

    func tabElements(in window: AXUIElement) -> [AXUIElement] {
        let fromGroups = collectTabGroupElements(in: window)
        if !fromGroups.isEmpty { return fromGroups }
        var out: [AXUIElement] = []
        var q: [(el: AXUIElement, inListOrBar: Bool)] = [(window, false)]
        var seen = 0
        while !q.isEmpty, seen < 500 {
            let (cur, inContainer) = q.removeFirst()
            for kid in axKids(cur) {
                seen += 1
                let v = axValues(
                    kid,
                    [
                        kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute,
                        kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                    ])
                let role = v[0] as? String ?? ""
                if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
                let subrole = v[1] as? String
                let roleDesc = v[2] as? String
                let ident = v[3] as? String
                let directLabel =
                    [v[4], v[5]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                let nextContainer =
                    inContainer || role == "AXOutline" || role == kAXListRole || role == "AXToolbar"
                    || (ident?.lowercased().contains("sidebar") == true)
                    || (ident?.lowercased().contains("tabbar") == true)
                let label =
                    !directLabel.isEmpty
                    ? directLabel
                    : (nextContainer && (role == "AXOutlineRow" || role == "AXRow" || subrole == "AXTabButton"))
                        ? axTabTitleFallback(kid) : ""
                if nextContainer,
                    DiaAdapter.isSidebarOrToolbarTabNode(
                        role: role, subrole: subrole, roleDescription: roleDesc, identifier: ident, label: label)
                {
                    out.append(kid)
                } else {
                    q.append((kid, nextContainer))
                }
            }
        }
        return out
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        if let bridged = BrowserRegistry.externalTabsProvider?(windowID, windowTitle), !bridged.isEmpty {
            return bridged
        }
        return axTabs(for: windowID, windowTitle: windowTitle, ax: ax)
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool {
        if BrowserRegistry.externalTabActivator?(tab) == true { return true }
        return axActivateTab(tab, ax: ax)
    }
    func fastTabCount(
        windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?) {
        guard let ax else { return (.unknown, nil) }
        let (stripRes, strip) = countTabStrips(in: ax, cachedStrip: cachedStrip, deadline: deadline)
        if stripRes != .exact(0) { return (stripRes, strip) }
        var count = 0
        var q: [(el: AXUIElement, inContainer: Bool)] = [(ax, false)]
        var qi = 0
        var seen = 0
        let maxNodes = 350
        while qi < q.count, seen < maxNodes {
            if CACurrentMediaTime() >= deadline { return (count >= 2 ? .atLeast(count) : .unknown, nil) }
            let (cur, inContainer) = q[qi]
            qi += 1
            for kid in axKids(cur) {
                if CACurrentMediaTime() >= deadline { return (count >= 2 ? .atLeast(count) : .unknown, nil) }
                seen += 1
                let v = axValues(
                    kid,
                    [
                        kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute,
                        kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                    ])
                let role = v[0] as? String ?? ""
                if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
                let subrole = v[1] as? String
                let roleDesc = v[2] as? String
                let ident = v[3] as? String
                let directLabel =
                    [v[4], v[5]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                let nextContainer =
                    inContainer || role == "AXOutline" || role == kAXListRole || role == "AXToolbar"
                    || (ident?.lowercased().contains("sidebar") == true)
                    || (ident?.lowercased().contains("tabbar") == true)
                let label =
                    !directLabel.isEmpty
                    ? directLabel
                    : (nextContainer && (role == "AXOutlineRow" || role == "AXRow" || subrole == "AXTabButton"))
                        ? axTabTitleFallback(kid) : ""
                if nextContainer,
                    DiaAdapter.isSidebarOrToolbarTabNode(
                        role: role, subrole: subrole, roleDescription: roleDesc, identifier: ident, label: label)
                {
                    count += 1
                    if count >= 200 { return (.atLeast(count), nil) }
                } else {
                    q.append((kid, nextContainer))
                }
                if seen >= maxNodes { return (count >= 2 ? .atLeast(count) : .unknown, nil) }
            }
        }
        if count >= 1 { return (.exact(count), nil) }
        if CACurrentMediaTime() >= deadline { return (.unknown, nil) }
        // Arc collapses its sidebar while tabs stay open inside; Dia hides its horizontal tab bar when only 1 tab exists.
        if bundleID == "company.thebrowser.Browser" { return (.unknown, nil) }
        return !axKids(ax).isEmpty ? (.exact(1), nil) : (.unknown, nil)
    }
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
        // The browser's own mark, or its private new tab. The word alone can be the page's.
        return title.range(
            of:
                #"\((incognito|inprivate|private)\)(?!.* - )|\[inprivate\]|^new (incognito|inprivate|private) (tab|window)(?= - |$)"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool {
        // Dia and Arc omit "Incognito" from their AX window titles.
        bundleID != "company.thebrowser.dia" && bundleID != "company.thebrowser.Browser"
    }
    var marksAudioInTitle: Bool { true }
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
        // "About Brave" is its own small window; "About us - Brave" is a page
        if isPipTitle(title) || title.hasPrefix("About ") && !title.contains(" - ") { return false }
        return !["DevTools", "Task Manager"].contains { title.hasPrefix($0) }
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
        let now = CACurrentMediaTime()
        profileMenuCacheLock.lock()
        let cached = profileMenuCache[pid].flatMap { now - $0.at < 15 ? $0.items : nil }
        profileMenuCacheLock.unlock()
        if let cached, !cached.isEmpty {
            var valid = true
            var refreshed: [(item: AXUIElement, name: String, current: Bool)] = []
            refreshed.reserveCapacity(cached.count)
            for entry in cached {
                let v = axValues(entry.item, [kAXTitleAttribute, "AXMenuItemMarkChar"])
                guard let liveTitle = (v[0] as? String)?.trimmingCharacters(in: .whitespaces), !liveTitle.isEmpty else {
                    valid = false
                    break
                }
                refreshed.append((entry.item, liveTitle, !((v[1] as? String) ?? "").isEmpty))
            }
            if valid { return refreshed }
        }
        let items = chromeMenu(pid, "Profiles")
        let tagged = items.filter { axString($0, kAXIdentifierAttribute) == "switchToProfileFromMenu:" }
        let result = !tagged.isEmpty ? tagged.map(menuProfile) : menuProfiles(items)
        profileMenuCacheLock.lock()
        profileMenuCache = profileMenuCache.filter { kill($0.key, 0) == 0 }
        if !result.isEmpty {
            profileMenuCache[pid] = (result.map { ($0.item, $0.name) }, now)
        }
        profileMenuCacheLock.unlock()
        return result
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        if let bridged = BrowserRegistry.externalTabsProvider?(windowID, windowTitle), !bridged.isEmpty {
            return bridged
        }
        return axTabs(for: windowID, windowTitle: windowTitle, ax: ax)
    }
    /// True when an AXButton inside a Chromium tab strip describes a collapsed tab group whose hidden tabs are not
    /// exposed as AXRadioButton/AXTab nodes.
    static func indicatesCollapsedTabGroup(_ text: String) -> Bool {
        let low = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return false }
        if low.contains("collapsed") { return true }
        return low.contains("tab group") && !low.contains("expanded")
    }

    private func stripHasCollapsedTabGroup(_ strip: AXUIElement, deadline: Double) -> Bool {
        var q = [strip]
        var qi = 0
        var seen = 0
        while qi < q.count, seen < 48 {
            if CACurrentMediaTime() >= deadline { return false }
            let cur = q[qi]
            qi += 1
            for kid in axKids(cur) {
                if CACurrentMediaTime() >= deadline { return false }
                seen += 1
                let v = axValues(kid, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute])
                let role = v[0] as? String ?? ""
                if role == kAXButtonRole {
                    for raw in [v[1], v[2], v[3]] {
                        if let s = raw as? String, ChromiumAdapter.indicatesCollapsedTabGroup(s) { return true }
                    }
                } else if role != kAXRadioButtonRole, role != "AXTab", role != "AXWebArea" {
                    q.append(kid)
                }
                if seen >= 48 { break }
            }
        }
        return false
    }

    /// Pure Chromium tab-count resolution from strip discovery: collapsed tab groups with 0 or 1 visible ungrouped
    /// tab resolve to `.atLeast(2)`, a present strip with 0 visible tabs (e.g. collapsed vertical sidebar) resolves
    /// to `.unknown`, and only a strip-less responsive window resolves to `.exact(1)` (tabless popup).
    static func resolveChromiumTabCount(
        stripCount: TabCountResult, hasStrip: Bool, hasCollapsedGroup: Bool, hasWindowChildren: Bool
    ) -> TabCountResult {
        switch stripCount {
        case .exact(0):
            if hasCollapsedGroup { return .atLeast(2) }
            if hasStrip { return .unknown }
            return hasWindowChildren ? .exact(1) : .unknown
        case .exact(1):
            return hasCollapsedGroup ? .atLeast(2) : .exact(1)
        default:
            return stripCount
        }
    }

    func fastTabCount(
        windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?) {
        guard let ax else { return (.unknown, nil) }
        let (res, strip) = countTabStrips(in: ax, cachedStrip: cachedStrip, deadline: deadline)
        let needsCollapsedCheck = (res == .exact(0) || res == .exact(1)) && strip != nil
        let hasCollapsed =
            needsCollapsedCheck && strip.map { stripHasCollapsedTabGroup($0, deadline: deadline) } == true
        if res == .exact(0), strip == nil, CACurrentMediaTime() >= deadline { return (.unknown, nil) }
        let hasKids = res == .exact(0) && strip == nil ? !axKids(ax).isEmpty : false
        let resolved = Self.resolveChromiumTabCount(
            stripCount: res, hasStrip: strip != nil, hasCollapsedGroup: hasCollapsed, hasWindowChildren: hasKids)
        return (resolved, strip)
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
    func isPrivateWindow(title: String?) -> Bool {
        guard let title else { return false }
        return title.range(
            of: #"(\u2014.*|, )private browsing$|\u2014 private$|^private browsing( is locked.*)?$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }
    func cleanTitle(_ raw: String) -> String {
        stripSuffixes(
            raw,
            markers: [
                " \u{2014} Private Browsing", ", Private Browsing", " \u{2014} Safari Technology Preview",
                " \u{2014} Safari",
            ])
    }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        let excluded = [
            "Color Panel", "Fonts", "Downloads", "Activity", "General", "Tabs", "AutoFill",
            "Passwords", "Search", "Security", "Privacy", "Websites", "Profiles", "Extensions", "Advanced",
            "Developer", "Feature Flags",
        ]
        return !title.hasPrefix("Web Inspector") && !excluded.contains(title)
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
        return out.isEmpty ? menuProfiles(chromeMenu(pid, "Profiles")) : out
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
        return false
    }

    /// Pure classifier for Safari & Safari TP tab nodes across separate tab bar, compact toolbar tabs, and sidebar tabs.
    static func isSafariTabNode(role: String, subrole: String?, inSidebarOutline: Bool) -> Bool {
        if subrole == "AXTabButton" || role == "AXTab" { return true }
        if role == kAXRadioButtonRole { return true }
        return inSidebarOutline && (role == "AXOutlineRow" || role == "AXRow")
    }

    /// Strictly recognizes Safari's Tab Groups sidebar AXOutline so Bookmarks or Reading List outlines never trigger
    /// false multi-tab close confirmations.
    static func isTabSidebarOutline(role: String, identifier: String?, description: String?) -> Bool {
        guard role == "AXOutline" else { return false }
        let idLow = (identifier ?? "").lowercased()
        let descLow = (description ?? "").lowercased()
        return idLow.contains("tab") || descLow.contains("tab")
    }

    func fastTabCount(
        windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?) {
        guard let ax else { return (.unknown, nil) }
        let (stripRes, strip) = countTabStrips(in: ax, cachedStrip: cachedStrip, deadline: deadline)
        if stripRes != .exact(0) { return (stripRes, strip) }
        var compactCount = 0
        var sidebarCount = 0
        var q: [(el: AXUIElement, inToolbar: Bool, inTabSidebar: Bool)] = [(ax, false, false)]
        var qi = 0
        var seen = 0
        let maxNodes = 350
        while qi < q.count, seen < maxNodes {
            if CACurrentMediaTime() >= deadline {
                let best = max(compactCount, sidebarCount)
                return (best >= 2 ? .atLeast(best) : .unknown, nil)
            }
            let (cur, inToolbar, inTabSidebar) = q[qi]
            qi += 1
            for kid in axKids(cur) {
                if CACurrentMediaTime() >= deadline {
                    let best = max(compactCount, sidebarCount)
                    return (best >= 2 ? .atLeast(best) : .unknown, nil)
                }
                seen += 1
                let v = axValues(
                    kid, [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXDescriptionAttribute])
                let role = v[0] as? String ?? ""
                if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
                let subrole = v[1] as? String
                let ident = v[2] as? String
                let desc = v[3] as? String
                let nextToolbar = inToolbar || role == "AXToolbar"
                let nextTabSidebar =
                    inTabSidebar || SafariAdapter.isTabSidebarOutline(role: role, identifier: ident, description: desc)
                if nextToolbar, SafariAdapter.isSafariTabNode(role: role, subrole: subrole, inSidebarOutline: false) {
                    compactCount += 1
                    if compactCount >= 200 { return (.atLeast(compactCount), nil) }
                } else if inTabSidebar, (role == "AXOutlineRow" || role == "AXRow") {
                    sidebarCount += 1
                    if sidebarCount >= 200 { return (.atLeast(sidebarCount), nil) }
                } else {
                    q.append((kid, nextToolbar, nextTabSidebar))
                }
                if seen >= maxNodes {
                    let best = max(compactCount, sidebarCount)
                    return (best >= 2 ? .atLeast(best) : .unknown, nil)
                }
            }
        }
        if compactCount >= 1 { return (.exact(compactCount), nil) }
        if sidebarCount >= 1 { return (.exact(sidebarCount), nil) }
        if CACurrentMediaTime() >= deadline { return (.unknown, nil) }
        // Safari hides the tab bar completely when only 1 tab is open in a responsive window.
        return !axKids(ax).isEmpty ? (.exact(1), nil) : (.unknown, nil)
    }

    func tabElements(in window: AXUIElement) -> [AXUIElement] {
        // 1. Standard Safari / Safari TP horizontal AXTabGroup (AXRadioButton / AXTabButton items).
        let stripTabs = collectTabGroupElements(in: window)
        if !stripTabs.isEmpty { return stripTabs }
        // 2. Safari Compact Tab layout (AXTabButton / AXRadioButton inside AXToolbar) or Sidebar Tab Groups outline.
        var compactTabs: [AXUIElement] = []
        var sidebarTabs: [AXUIElement] = []
        var q: [(el: AXUIElement, inToolbar: Bool, inSidebar: Bool)] = [(window, false, false)]
        var seen = 0
        while !q.isEmpty, seen < 450 {
            let (cur, inToolbar, inSidebar) = q.removeFirst()
            for kid in axKids(cur) {
                seen += 1
                let v = axValues(kid, [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute])
                let role = v[0] as? String ?? ""
                if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
                let subrole = v[1] as? String
                let ident = (v[2] as? String ?? "").lowercased()
                let nextToolbar = inToolbar || role == "AXToolbar"
                let nextSidebar =
                    inSidebar
                    || (role == "AXOutline" && (ident.contains("tab") || ident.contains("sidebar") || !inToolbar))
                if nextToolbar, SafariAdapter.isSafariTabNode(role: role, subrole: subrole, inSidebarOutline: false) {
                    compactTabs.append(kid)
                } else if nextSidebar,
                    SafariAdapter.isSafariTabNode(role: role, subrole: subrole, inSidebarOutline: true),
                    !axTabTitleFallback(kid).isEmpty
                {
                    sidebarTabs.append(kid)
                } else {
                    q.append((kid, nextToolbar, nextSidebar))
                }
            }
        }
        return !compactTabs.isEmpty ? compactTabs : sidebarTabs
    }
}

/// Firefox, Nightly, Developer Edition, Zen Browser, and LibreWolf (Gecko) adapter.
private let geckoWakeLock = NSLock()
private var geckoWokenPIDs: Set<pid_t> = []

/// Requests Gecko's Accessibility tree (`AXManualAccessibility`) once per PID when explicitly needed.
/// Never called during quiet/focused multi-tab browsing or passive tab indexing.
@discardableResult func wakeGeckoAX(pid: pid_t) -> Bool {
    guard pid > 1 else { return false }
    geckoWakeLock.lock()
    geckoWokenPIDs = geckoWokenPIDs.filter { kill($0, 0) == 0 }
    if !geckoWokenPIDs.insert(pid).inserted {
        geckoWakeLock.unlock()
        return false
    }
    geckoWakeLock.unlock()
    let err = AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    if err != .success {
        geckoWakeLock.lock()
        geckoWokenPIDs.remove(pid)
        geckoWakeLock.unlock()
        return false
    }
    return true
}

struct FirefoxAdapter: BrowserAdapter {
    let id = "gecko"
    let displayName = "Firefox & Zen"
    let engine: BrowserEngine = .gecko
    let bundleIDs: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "app.zen-browser.zen", "io.gitlab.librewolf-community.librewolf",
    ]
    let audioBundlePrefixes: Set<String> = ["org.mozilla.plugincontainer"]
    func cleanTitle(_ raw: String) -> String {
        stripSuffixes(
            raw,
            markers: [
                " \u{2014} Private Browsing", " \u{2014} Mozilla Firefox",
                " \u{2014} Firefox Developer Edition", " \u{2014} Firefox Nightly",
                " \u{2014} Zen Browser", " \u{2014} LibreWolf",
            ])
    }
    func coldStartArguments(incognito: Bool, bundleID: String) -> [String] {
        [incognito ? "-private-window" : "-new-window"]
    }
    func isBrowserWindow(title: String?, bundleID: String?) -> Bool {
        guard let title, !title.isEmpty, !isPipTitle(title) else { return false }
        return !["Downloads", "Library", "Browser Console"].contains(title)
            && !["About Firefox", "About Mozilla", "About Zen", "About LibreWolf", "Page Info"].contains {
                title.hasPrefix($0)
            }
    }
    func profileName(from title: String?) -> String? {
        guard let title else { return nil }
        if isPrivateWindow(title: title) { return "Private" }
        return nil
    }
    /// Pure classifier for Firefox & Zen horizontal and vertical sidebar tab elements.
    static func isFirefoxTabNode(role: String, subrole: String?) -> Bool {
        role == kAXRadioButtonRole || subrole == "AXTabButton" || role == "AXTab"
    }

    func tabElements(in window: AXUIElement) -> [AXUIElement] {
        // 1. Horizontal and vertical AXTabGroup strips (skips any empty collapsed top AXTabGroup).
        let stripTabs = collectTabGroupElements(in: window)
        if !stripTabs.isEmpty { return stripTabs }
        // 2. Vertical sidebar tab list (Firefox sidebar.verticalTabs & Zen Browser vertical tab pane).
        var out: [AXUIElement] = []
        var q = [window]
        var seen = 0
        while !q.isEmpty, seen < 500 {
            let cur = q.removeFirst()
            for kid in axKids(cur) {
                seen += 1
                let v = axValues(kid, [kAXRoleAttribute, kAXSubroleAttribute])
                let role = v[0] as? String ?? ""
                if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
                let subrole = v[1] as? String
                if FirefoxAdapter.isFirefoxTabNode(role: role, subrole: subrole) {
                    out.append(kid)
                } else if role != kAXButtonRole {
                    q.append(kid)
                }
            }
        }
        return out
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t) -> [BrowserTab] {
        // Never write AXManualAccessibility on quiet/focused multi-tab Gecko processes; read exposed AX tabs directly.
        axTabs(for: windowID, windowTitle: windowTitle, ax: ax)
    }
    func fastTabCount(
        windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?) {
        guard let ax else { return (.unknown, nil) }
        // Honor the no-AXManualAccessibility invariant: read exposed AX tabs only, and return .unknown when unexposed.
        let (stripRes, strip) = countTabStrips(in: ax, cachedStrip: cachedStrip, deadline: deadline)
        if stripRes != .exact(0) { return (stripRes, strip) }
        var count = 0
        var q = [ax]
        var qi = 0
        var seen = 0
        let maxNodes = 350
        while qi < q.count, seen < maxNodes {
            if CACurrentMediaTime() >= deadline { return (count >= 2 ? .atLeast(count) : .unknown, nil) }
            let cur = q[qi]
            qi += 1
            for kid in axKids(cur) {
                if CACurrentMediaTime() >= deadline { return (count >= 2 ? .atLeast(count) : .unknown, nil) }
                seen += 1
                let v = axValues(kid, [kAXRoleAttribute, kAXSubroleAttribute])
                let role = v[0] as? String ?? ""
                if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" || role == kAXButtonRole { continue }
                let subrole = v[1] as? String
                if FirefoxAdapter.isFirefoxTabNode(role: role, subrole: subrole) {
                    count += 1
                    if count >= 200 { return (.atLeast(count), nil) }
                } else {
                    q.append(kid)
                }
                if seen >= maxNodes { return (count >= 2 ? .atLeast(count) : .unknown, nil) }
            }
        }
        return count >= 1 ? (.exact(count), nil) : (.unknown, nil)
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t) -> Bool {
        axActivateTab(tab, ax: ax)
    }
    func performFileAction(_ item: FileItem, pid: pid_t) -> Bool {
        // Gecko drops AXPress on New Window / New Private Window while inactive, and has no File item that reopens a
        // window; activate and post its native shortcut directly to Firefox's PID (Cmd+Shift+P for Private, Cmd+N
        // for New Window, Cmd+Shift+N for the window closed last). Uses non-blocking `asyncAfter` so `axQueue` is
        // never stalled by `usleep`.
        if item != .newTab {
            let key: CGKeyCode = item == .newIncognito ? 0x23 : 0x2D  // ANSI P / N
            let flags: CGEventFlags = item == .newWindow ? [.maskCommand] : [.maskCommand, .maskShift]
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
            else {
                return performSemanticFileAction(item, pid: pid, byPlace: false, engine: .gecko)
            }
            down.flags = flags
            up.flags = flags
            let app = NSRunningApplication(processIdentifier: pid)
            app?.activate()
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            let postQueue = DispatchQueue.global(qos: .userInitiated)
            func waitAndPost(_ attempt: Int) {
                if NSRunningApplication(processIdentifier: pid)?.isActive == true || attempt >= 10 {
                    down.postToPid(pid)
                    postQueue.asyncAfter(deadline: .now() + 0.015) {
                        up.postToPid(pid)
                    }
                    return
                }
                postQueue.asyncAfter(deadline: .now() + 0.025) {
                    waitAndPost(attempt + 1)
                }
            }
            waitAndPost(0)
            return true
        }
        return performSemanticFileAction(item, pid: pid, byPlace: false, engine: .gecko)
    }
    func profiles(pid: pid_t) -> [(item: AXUIElement, name: String, current: Bool)] {
        menuProfiles(chromeMenu(pid, "Profiles"))
    }
}

typealias GeckoAdapter = FirefoxAdapter

/// Central registry of browser engines. Defaults to Chromium-only for 100% compatibility; enabling Safari or
/// Firefox & Zen in Settings instantly widens window discovery, tab indexing, launcher, and activation.
final class BrowserRegistry {
    static let shared = BrowserRegistry()
    static let allAdapters: [BrowserAdapter] = [DiaAdapter(), ChromiumAdapter(), SafariAdapter(), FirefoxAdapter()]
    /// Explicit Chromium adapter fallback (never DiaAdapter even though DiaAdapter precedes it in `allAdapters`).
    static let chromiumAdapter: BrowserAdapter = ChromiumAdapter()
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
    static var externalTabDiscarder: ((BrowserTab) -> Bool)?

    var isBridgeConnected: Bool { BrowserRegistry.externalBridgeConnected?() ?? false }
    /// bundleID: the window's app. The extension runs in Chromium browsers only, and a title is its one link to a window:
    /// a Safari window with a like title got Chrome's tabs and its sound mark.
    func bridgeTabs(forWindowID windowID: CGWindowID, title: String, bundleID: String?) -> [BrowserTab] {
        if let b = bundleID, anyAdapter(for: hostBrowser(of: b) ?? b)?.engine != .chromium { return [] }
        return BrowserRegistry.externalTabsProvider?(windowID, title) ?? []
    }
    func audibleBridgeTabs() -> [BrowserTab] {
        BrowserRegistry.externalAudibleProvider?() ?? []
    }
    func closeBridgeTab(_ tab: BrowserTab) -> Bool {
        BrowserRegistry.externalTabCloser?(tab) ?? false
    }
    func discardBridgeTab(_ tab: BrowserTab) -> Bool {
        BrowserRegistry.externalTabDiscarder?(tab) ?? false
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
    /// The browser an app belongs to: itself, or the one that made this web app (`<browser>.app.*`).
    func hostBrowser(of bundleID: String?) -> String? {
        guard let id = bundleID else { return nil }
        let all = BrowserRegistry.allAdapters.flatMap(\.bundleIDs)
        return all.contains(id) ? id : all.first { id.hasPrefix($0 + ".app.") }
    }
    func shortName(_ bundleID: String) -> String {
        BrowserRegistry.curatedOrder.first { $0.bundleID == bundleID }?.shortName
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.deletingPathExtension()
            .lastPathComponent ?? "Chrome"
    }
    /// Expands browser/web-app bundle IDs with engine audio helper prefixes (WebKit GPU/WebContent, Gecko plugincontainer)
    /// and host browsers for web-app shims (`<host>.app.*`) without pulling in unrelated browsers.
    func audioBundlePrefixes(for ids: Set<String>) -> Set<String> {
        var out = ids
        for id in ids {
            if let a = anyAdapter(for: id) {
                out.formUnion(a.audioBundlePrefixes)
            }
            if let host = hostBrowser(of: id) { out.insert(host) }
        }
        return out
    }
    /// True when any actively outputting Core Audio bundle ID belongs to this exact tile's browser or its helpers.
    /// Never matches a web-app shim (`<host>.app.<id>`) against its host browser or vice versa.
    func matchesAudioOutput(tileBundleID: String?, outputBundles: Set<String>) -> Bool {
        guard let tileBundleID, !tileBundleID.isEmpty, !outputBundles.isEmpty else { return false }
        let helperPrefixes = anyAdapter(for: tileBundleID)?.audioBundlePrefixes ?? []
        return outputBundles.contains { active in
            if active == tileBundleID { return true }
            if active.hasPrefix(tileBundleID + "."), !active.hasPrefix(tileBundleID + ".app.") { return true }
            return helperPrefixes.contains { active.hasPrefix($0) }
        }
    }
    func marksAudioInTitle(for bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return anyAdapter(for: bundleID)?.marksAudioInTitle ?? false
    }
    /// Wakes a browser's Accessibility tree off-main only in explicit test hook flows (never on quiet user browsers).
    func wakeBrowserAX(bundleID: String?, pid: pid_t) {
        guard hooks, let eng = bundleID.flatMap({ anyAdapter(for: $0)?.engine }) else { return }
        switch eng {
        case .gecko: wakeGeckoAX(pid: pid)
        case .chromium: _ = askOpen(pid)
        case .webkit: break
        }
    }
    /// True when a browser or the host browser of a `<browser>.app.*` web-app shim is turned off.
    func isBundleDisabled(_ bundleID: String, disabled: Set<String>) -> Bool {
        if disabled.contains(bundleID) { return true }
        if let host = hostBrowser(of: bundleID), disabled.contains(host) { return true }
        return false
    }
    func adapter(for bundleID: String?, executable: String? = nil) -> BrowserAdapter? {
        if let bundleID, isBundleDisabled(bundleID, disabled: disabledBundleIDs) { return nil }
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
        return BrowserRegistry.chromiumAdapter.isBrowserWindow(title: title, bundleID: chromeID)
    }
    /// The adapter of a browser, also one that is off; Chromium's when it is not known.
    private func anyOrChromium(_ bundleID: String?) -> BrowserAdapter {
        bundleID.flatMap { anyAdapter(for: $0) } ?? BrowserRegistry.chromiumAdapter
    }
    func isPrivateWindow(title: String?, bundleID: String? = chromeID) -> Bool {
        anyOrChromium(bundleID).isPrivateWindow(title: title)
    }
    func marksPrivateInTitle(for bundleID: String?) -> Bool {
        anyOrChromium(bundleID).marksPrivateInTitle(for: bundleID)
    }
    func privateLabel(for bundleID: String?) -> String { anyOrChromium(bundleID).privateLabel(for: bundleID) }
    func cleanTitle(_ raw: String, bundleID: String?) -> String {
        let a = bundleID.flatMap { anyAdapter(for: $0) }
        let cleaned = a?.cleanTitle(raw) ?? raw
        // Strip Chromium/browser-injected speaker emojis so native stateMark owns audio cues without emoji noise.
        var out = cleaned
        for glyph in ["\u{1F50A}", "\u{1F509}", "\u{1F508}", "\u{1F507}", "\u{FE0F}"] {
            if out.contains(glyph) { out = out.replacingOccurrences(of: glyph, with: "") }
        }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func profileName(from title: String?, bundleID: String? = chromeID) -> String? {
        if let bid = bundleID, let a = adapter(for: bid) { return a.profileName(from: title) }
        return BrowserRegistry.chromiumAdapter.profileName(from: title)
    }
    func tabs(for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, pid: pid_t, bundleID: String?)
        -> [BrowserTab]
    {
        let a = adapter(for: bundleID) ?? BrowserRegistry.chromiumAdapter
        return a.tabs(for: windowID, windowTitle: windowTitle, ax: ax, pid: pid)
    }
    func fastTabCount(
        for windowID: CGWindowID, windowTitle: String, ax: AXUIElement?, cachedStrip: AXUIElement?, pid: pid_t,
        bundleID: String?, deadline: Double
    ) -> (count: TabCountResult, strip: AXUIElement?) {
        let a = adapter(for: bundleID) ?? anyAdapter(for: bundleID) ?? BrowserRegistry.chromiumAdapter
        return a.fastTabCount(
            windowID: windowID, windowTitle: windowTitle, ax: ax, cachedStrip: cachedStrip, pid: pid,
            bundleID: bundleID, deadline: deadline)
    }
    func activateTab(_ tab: BrowserTab, ax: AXUIElement?, pid: pid_t, bundleID: String?) -> Bool {
        let a = adapter(for: bundleID) ?? BrowserRegistry.chromiumAdapter
        return a.activateTab(tab, ax: ax, pid: pid)
    }
    private let discoveryLock = NSLock()
    private let discoveryQueue = DispatchQueue(label: "chukki.browser.discovery", qos: .utility)
    private var appURLCache: [String: URL] = [:]
    private var appURLCacheReady = false
    private var appURLCacheAt = 0.0
    private var appURLRefreshing = false
    private var webAppsCache: [URL] = []
    private var webAppsCacheReady = false
    private var webAppsCacheAt = 0.0
    private var webAppsRefreshing = false
    private var runningPIDsByBundle: [String: Set<pid_t>] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private static let discoveryTTL: Double = 300.0

    init() {
        seedRunningBrowsers()
        let nc = NSWorkspace.shared.notificationCenter
        // Launching or quitting an app never changes installed browser bundles on disk: maintain running state
        // in O(1) from workspace deltas instead of rescanning 24 LaunchServices entries and ~/Applications on
        // every unrelated app launch.
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    let bid = app.bundleIdentifier
                else { return }
                self?.noteAppLifecycle(bundleID: bid, pid: app.processIdentifier, launched: true)
            })
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    let bid = app.bundleIdentifier
                else { return }
                self?.noteAppLifecycle(bundleID: bid, pid: app.processIdentifier, launched: false)
            })
        prewarmDiscovery()
    }

    private func seedRunningBrowsers() {
        var map: [String: Set<pid_t>] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier, !app.isTerminated else { continue }
            map[bid, default: []].insert(app.processIdentifier)
        }
        discoveryLock.lock()
        runningPIDsByBundle = map
        discoveryLock.unlock()
    }

    private func noteAppLifecycle(bundleID: String, pid: pid_t, launched: Bool) {
        var needsDiscoveryRefresh = false
        discoveryLock.lock()
        if launched {
            runningPIDsByBundle[bundleID, default: []].insert(pid)
            if appURLCacheReady && appURLCache[bundleID] == nil {
                needsDiscoveryRefresh = true
            }
        } else if var pids = runningPIDsByBundle[bundleID] {
            pids.remove(pid)
            runningPIDsByBundle[bundleID] = pids.isEmpty ? nil : pids
        }
        discoveryLock.unlock()
        if needsDiscoveryRefresh, anyAdapter(for: bundleID) != nil {
            invalidateDiscoveryCache()
        }
    }

    private func livePID(for bundleID: String) -> pid_t? {
        discoveryLock.lock()
        defer { discoveryLock.unlock() }
        guard var pids = runningPIDsByBundle[bundleID], !pids.isEmpty else { return nil }
        var changed = false
        for pid in pids {
            if kill(pid, 0) == 0 || errno == EPERM {
                if changed { runningPIDsByBundle[bundleID] = pids }
                return pid
            }
            pids.remove(pid)
            changed = true
        }
        runningPIDsByBundle[bundleID] = nil
        return nil
    }

    func invalidateDiscoveryCache() {
        discoveryLock.lock()
        appURLCacheAt = 0
        webAppsCacheAt = 0
        discoveryLock.unlock()
        prewarmDiscovery()
    }

    func prewarmDiscovery() {
        refreshAppURLsAsync()
        refreshWebAppsAsync()
    }

    private func scanAllInstalledURLs() -> [String: URL] {
        let allIDs = BrowserRegistry.allAdapters.reduce(into: Set<String>()) { $0.formUnion($1.bundleIDs) }
        var found: [String: URL] = Dictionary(minimumCapacity: allIDs.count)
        for id in allIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                found[id] = url
            }
        }
        return found
    }

    private func refreshAppURLsAsync() {
        discoveryLock.lock()
        guard !appURLRefreshing else {
            discoveryLock.unlock()
            return
        }
        appURLRefreshing = true
        discoveryLock.unlock()
        discoveryQueue.async { [weak self] in
            guard let self else { return }
            let scanned = self.scanAllInstalledURLs()
            let now = CACurrentMediaTime()
            self.discoveryLock.lock()
            self.appURLCache = scanned
            self.appURLCacheReady = true
            self.appURLCacheAt = now
            self.appURLRefreshing = false
            self.discoveryLock.unlock()
        }
    }

    private func cachedAppURLs() -> [String: URL] {
        let now = CACurrentMediaTime()
        discoveryLock.lock()
        let ready = appURLCacheReady
        let stale = now - appURLCacheAt > Self.discoveryTTL
        let snapshot = appURLCache
        discoveryLock.unlock()
        if ready {
            if stale, !isCanvasMediaAway() { refreshAppURLsAsync() }
            return snapshot
        }
        let scanned = scanAllInstalledURLs()
        discoveryLock.lock()
        appURLCache = scanned
        appURLCacheReady = true
        appURLCacheAt = CACurrentMediaTime()
        discoveryLock.unlock()
        return scanned
    }

    private func scanWebAppURLs() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let shims = ((try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []).filter {
            $0.pathExtension == "localized"
        }
        .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        .filter { Bundle(url: $0)?.object(forInfoDictionaryKey: "CrAppModeShortcutID") != nil }
        return shims.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func refreshWebAppsAsync() {
        discoveryLock.lock()
        guard !webAppsRefreshing else {
            discoveryLock.unlock()
            return
        }
        webAppsRefreshing = true
        discoveryLock.unlock()
        discoveryQueue.async { [weak self] in
            guard let self else { return }
            let scanned = self.scanWebAppURLs()
            let now = CACurrentMediaTime()
            self.discoveryLock.lock()
            self.webAppsCache = scanned
            self.webAppsCacheReady = true
            self.webAppsCacheAt = now
            self.webAppsRefreshing = false
            self.discoveryLock.unlock()
        }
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
        let urlsByID = cachedAppURLs()
        var seen = Set<String>()
        var out: [BrowserDescriptor] = []
        func appendDescriptor(bundleID: String, shortName: String, fullName: String) {
            guard allowed.contains(bundleID), seen.insert(bundleID).inserted,
                let url = urlsByID[bundleID],
                let a = anyAdapter(for: bundleID)
            else { return }
            let pid = livePID(for: bundleID)
            out.append(
                BrowserDescriptor(
                    bundleID: bundleID, shortName: shortName, fullName: fullName, engine: a.engine,
                    privateLabel: a.privateLabel(for: bundleID), url: url,
                    isRunning: pid != nil, pid: pid))
        }
        for item in BrowserRegistry.curatedOrder {
            appendDescriptor(bundleID: item.bundleID, shortName: item.shortName, fullName: item.fullName)
        }
        for id in allowed.sorted() where !seen.contains(id) {
            guard let url = urlsByID[id] else { continue }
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
    /// Chromium web app shims installed under ~/Applications/<Browser> Apps.localized (cached off-main with 5 min TTL).
    func webAppURLs() -> [URL] {
        let now = CACurrentMediaTime()
        discoveryLock.lock()
        let ready = webAppsCacheReady
        let stale = now - webAppsCacheAt > Self.discoveryTTL
        let snapshot = webAppsCache
        discoveryLock.unlock()
        if ready {
            if stale, !isCanvasMediaAway() { refreshWebAppsAsync() }
            return snapshot
        }
        let scanned = scanWebAppURLs()
        discoveryLock.lock()
        webAppsCache = scanned
        webAppsCacheReady = true
        webAppsCacheAt = CACurrentMediaTime()
        discoveryLock.unlock()
        return scanned
    }
    var anyEnabledBrowserRunning: Bool {
        // Cached from NSWorkspace launch/terminate deltas so checkState() makes zero LaunchServices IPC calls.
        enabledBundleIDs.contains { livePID(for: $0) != nil }
    }
    var anyEnabledBrowserInstalled: Bool {
        let urls = cachedAppURLs()
        return enabledBundleIDs.contains { urls[$0] != nil }
    }
}
