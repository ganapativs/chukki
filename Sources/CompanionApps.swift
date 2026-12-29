// Opt-in companion desktop apps and temporary per-window pull onto the existing single hidden display.
// Keeps launchers, system panels, dialogs, sheets, popups, and non-opted-in apps untouched.
import AppKit

/// Metadata for a curated companion desktop app offered in Settings > General > Canvas Apps.
struct CompanionAppSpec: Equatable, Hashable {
    let bundleID: String
    let displayName: String
}

/// View model row for an opted-in or discovered companion app in Settings.
struct CompanionAppItem: Identifiable, Equatable {
    var id: String { bundleID }
    let bundleID: String
    let displayName: String
    let icon: NSImage
    let isInstalled: Bool
    let isOptedIn: Bool
    let isRunning: Bool
}

/// Snapshot of an open eligible non-browser window that can be temporarily pulled onto the canvas.
struct PullableWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let bundleID: String
    let appName: String
    let title: String
    let frame: CGRect
    let isOptedIn: Bool
    let isPulled: Bool
}

final class CompanionAppStore: ObservableObject {
    static let shared = CompanionAppStore()
    static let pulledChanged = Notification.Name("chukki.companion.pulledChanged")

    /// Minimum standard window dimensions accepted onto the canvas so popups and tiny palettes stay out.
    static let minWindowSize = CGSize(width: 300, height: 200)

    /// Launchers, system chrome, clipboard managers, and Chukki itself are always excluded even if passed manually.
    static let hardExcludedBundleIDs: Set<String> = [
        "com.apple.spotlight",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.loginwindow",
        "com.apple.finder",
        "com.wiheads.paste",
        "com.raycast.macos",
        "com.runningwithcrayons.alfred",
        "com.runningwithcrayons.alfred-3",
        "app.chukki.mac",
    ]

    /// Curated list of common dev and AI desktop apps detected locally via LaunchServices.
    static let curatedCatalog: [CompanionAppSpec] = [
        CompanionAppSpec(bundleID: "com.anthropic.claudefordesktop", displayName: "Claude"),
        CompanionAppSpec(bundleID: "com.google.antigravity", displayName: "Antigravity"),
        CompanionAppSpec(bundleID: "dev.zed.Zed", displayName: "Zed"),
        CompanionAppSpec(bundleID: "com.superlogical.rex", displayName: "Rex"),
        CompanionAppSpec(bundleID: "com.todesktop.230313mzl4w4u92", displayName: "Cursor"),
        CompanionAppSpec(bundleID: "com.mitchellh.ghostty", displayName: "Ghostty"),
        CompanionAppSpec(bundleID: "com.apple.Terminal", displayName: "Terminal"),
        CompanionAppSpec(bundleID: "com.googlecode.iterm2", displayName: "iTerm2"),
        CompanionAppSpec(bundleID: "com.linear", displayName: "Linear"),
        CompanionAppSpec(bundleID: "notion.id", displayName: "Notion"),
        CompanionAppSpec(bundleID: "com.todoist.mac.Todoist", displayName: "Todoist"),
        CompanionAppSpec(bundleID: "md.obsidian", displayName: "Obsidian"),
        CompanionAppSpec(bundleID: "com.tinyspeck.slackmacgap", displayName: "Slack"),
        CompanionAppSpec(bundleID: "com.figma.Desktop", displayName: "Figma"),
        CompanionAppSpec(bundleID: "com.microsoft.VSCode", displayName: "VS Code"),
    ]

    private let lock = NSLock()
    private var pulled = Set<CGWindowID>()
    private let iconCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    var pulledWindowIDs: Set<CGWindowID> {
        lock.lock()
        defer { lock.unlock() }
        return pulled
    }

    var optedInList: [String] {
        Self.parseBundleIDs(Settings.shared.string(.canvasApps))
    }

    var optedInBundleIDs: Set<String> {
        Set(optedInList)
    }

    /// True for launchers, system UI, Chukki, offscreen test runners, and browsers owned by BrowserRegistry.
    static func isHardExcluded(bundleID: String?) -> Bool {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return true }
        let lower = raw.lowercased()
        if hardExcludedBundleIDs.contains(lower) || lower.hasPrefix("app.chukki.offscreen") { return true }
        return BrowserRegistry.shared.anyAdapter(for: raw) != nil
    }

    /// Validates a bundle identifier string for storage in `canvasApps`.
    static func isValidBundleIDFormat(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.count >= 3, s.count <= 200, s.contains("."), !s.hasPrefix("."), !s.hasSuffix(".") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        return s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isAllowedBundleID(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        return isValidBundleIDFormat(s) && !isHardExcluded(bundleID: s)
    }

    /// Parses a comma-separated `canvasApps` value, keeping order and dropping invalid or excluded IDs.
    static func parseBundleIDs(_ raw: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for token in raw.split(separator: ",") {
            let id = token.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, isAllowedBundleID(id), seen.insert(id).inserted else { continue }
            out.append(id)
        }
        return out
    }

    static func formatBundleIDs(_ ids: [String]) -> String {
        var seen = Set<String>()
        return ids.compactMap { raw in
            let id = raw.trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, isAllowedBundleID(id), seen.insert(id).inserted else { return nil }
            return id
        }.joined(separator: ",")
    }

    /// Pure eligibility gate for companion windows. Only standard normal windows at layer 0 that are not sheets,
    /// not modal, and at least 300x200 pt pass, and only when the app is explicitly opted in or the window was
    /// temporarily pulled by the user.
    static func isEligibleCompanionWindow(
        bundleID: String?,
        subrole: String?,
        layer: Int,
        frame: CGRect,
        isSheet: Bool,
        isModal: Bool,
        windowID: CGWindowID = 0,
        optedIn: Set<String> = CompanionAppStore.shared.optedInBundleIDs,
        pulled: Set<CGWindowID> = CompanionAppStore.shared.pulledWindowIDs
    ) -> Bool {
        guard let bid = bundleID?.trimmingCharacters(in: .whitespaces), !bid.isEmpty else { return false }
        guard !isHardExcluded(bundleID: bid) else { return false }
        guard layer == 0, !isSheet, !isModal else { return false }
        guard subrole == (kAXStandardWindowSubrole as String) else { return false }
        guard frame.width.isFinite, frame.height.isFinite,
            frame.width >= minWindowSize.width, frame.height >= minWindowSize.height
        else { return false }
        if optedIn.contains(bid) { return true }
        return windowID != 0 && pulled.contains(windowID)
    }

    func isOptedIn(_ bundleID: String?) -> Bool {
        guard let bid = bundleID, !bid.isEmpty, !Self.isHardExcluded(bundleID: bid) else { return false }
        return optedInBundleIDs.contains(bid)
    }

    func isPulled(_ id: CGWindowID) -> Bool {
        guard id != 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        return pulled.contains(id)
    }

    func isCompanionTile(bundleID: String?, windowID: CGWindowID) -> Bool {
        guard !Self.isHardExcluded(bundleID: bundleID) else { return false }
        return isOptedIn(bundleID) || isPulled(windowID)
    }

    func shouldDiscover(app: NSRunningApplication?, optedIn: Set<String>, pulledPIDs: Set<pid_t>) -> Bool {
        guard let app, !app.isTerminated, app.activationPolicy == .regular else { return false }
        guard let bid = app.bundleIdentifier, !Self.isHardExcluded(bundleID: bid) else { return false }
        return optedIn.contains(bid) || pulledPIDs.contains(app.processIdentifier)
    }

    /// Temporarily adopts one open eligible non-browser window onto the canvas until closed or sent back.
    @discardableResult func pullWindow(id: CGWindowID) -> Bool {
        guard id != 0 else { return false }
        lock.lock()
        let inserted = pulled.insert(id).inserted
        lock.unlock()
        if inserted {
            DispatchQueue.main.async {
                self.objectWillChange.send()
                NotificationCenter.default.post(name: Self.pulledChanged, object: self, userInfo: ["id": id])
            }
        }
        return inserted
    }

    /// Clears temporary pull state for a window (used when sending it back to the desktop or on close).
    @discardableResult func releasePulledWindow(id: CGWindowID) -> Bool {
        guard id != 0 else { return false }
        lock.lock()
        let removed = pulled.remove(id) != nil
        lock.unlock()
        if removed {
            DispatchQueue.main.async {
                self.objectWillChange.send()
                NotificationCenter.default.post(name: Self.pulledChanged, object: self, userInfo: ["id": id])
            }
        }
        return removed
    }

    func prunePulled(keeping alive: Set<CGWindowID>) {
        lock.lock()
        let before = pulled.count
        pulled.formIntersection(alive)
        let changed = pulled.count != before
        lock.unlock()
        if changed {
            DispatchQueue.main.async { self.objectWillChange.send() }
        }
    }

    @discardableResult func setOptedIn(_ bundleID: String, enabled: Bool) -> Bool {
        let id = bundleID.trimmingCharacters(in: .whitespaces)
        guard Self.isAllowedBundleID(id) else { return false }
        var list = optedInList
        if enabled {
            if !list.contains(id) { list.append(id) }
        } else {
            list.removeAll { $0 == id }
        }
        return Settings.shared.set(.canvasApps, Self.formatBundleIDs(list))
    }

    /// Validates and opts in an `.app` bundle picked by the user via NSOpenPanel.
    func addApp(url: URL) -> (added: Bool, bundleID: String?, error: String?) {
        guard let bid = Bundle(url: url)?.bundleIdentifier?.trimmingCharacters(in: .whitespaces), !bid.isEmpty else {
            return (false, nil, Copy.Companion.refusedBundle)
        }
        if BrowserRegistry.shared.anyAdapter(for: bid) != nil {
            return (false, bid, Copy.Companion.refusedBrowser)
        }
        if Self.isHardExcluded(bundleID: bid) || !Self.isValidBundleIDFormat(bid) {
            return (false, bid, Copy.Companion.refusedSystem)
        }
        let ok = setOptedIn(bid, enabled: true)
        return (ok, bid, ok ? nil : Copy.Companion.refusedSystem)
    }

    func icon(for bundleID: String) -> NSImage {
        cachedIcon(for: NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), key: bundleID)
    }

    private func cachedIcon(for url: URL?, key: String) -> NSImage {
        let nsKey = key as NSString
        if let hit = iconCache.object(forKey: nsKey) {
            return hit
        }
        let img: NSImage
        if let url {
            img = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            img =
                NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
                ?? NSWorkspace.shared.icon(for: .applicationBundle)
        }
        img.size = NSSize(width: 20, height: 20)
        iconCache.setObject(img, forKey: nsKey)
        return img
    }

    /// Returns custom opted-in apps first, followed by locally installed curated apps, with live status.
    func discoverableApps() -> [CompanionAppItem] {
        let opted = optedInList
        let optedSet = Set(opted)
        let running = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier })
        let curatedIDs = Set(Self.curatedCatalog.map(\.bundleID))
        var out: [CompanionAppItem] = []

        for id in opted where !curatedIDs.contains(id) {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let name =
                url.map { $0.deletingPathExtension().lastPathComponent }
                ?? id.split(separator: ".").last.map(String.init) ?? id
            out.append(
                CompanionAppItem(
                    bundleID: id,
                    displayName: name,
                    icon: cachedIcon(for: url, key: id),
                    isInstalled: url != nil,
                    isOptedIn: true,
                    isRunning: running.contains(id)))
        }

        for spec in Self.curatedCatalog {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec.bundleID)
            guard url != nil || optedSet.contains(spec.bundleID) else { continue }
            out.append(
                CompanionAppItem(
                    bundleID: spec.bundleID,
                    displayName: spec.displayName,
                    icon: cachedIcon(for: url, key: spec.bundleID),
                    isInstalled: url != nil,
                    isOptedIn: optedSet.contains(spec.bundleID),
                    isRunning: running.contains(spec.bundleID)))
        }
        return out
    }
}

extension CanvasView {
    /// True when a tile belongs to a companion desktop app rather than a browser adapter.
    func isCompanionTile(_ t: Tile) -> Bool {
        let bid = t.app?.bundleIdentifier
        guard !CompanionAppStore.isHardExcluded(bundleID: bid) else { return false }
        return CompanionAppStore.shared.isCompanionTile(bundleID: bid, windowID: t.id)
    }

    /// True when a tile is a temporarily pulled window from an app that is not permanently opted in.
    func isPulledCompanionTile(_ t: Tile) -> Bool {
        let bid = t.app?.bundleIdentifier
        return isCompanionTile(t)
            && CompanionAppStore.shared.isPulled(t.id)
            && !CompanionAppStore.shared.isOptedIn(bid)
    }

    /// Lists currently open eligible non-browser windows so the Command Bar can offer "Pull Window Here".
    func pullableWindows() -> [PullableWindow] {
        guard
            let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }
        let opted = CompanionAppStore.shared.optedInBundleIDs
        let pulled = CompanionAppStore.shared.pulledWindowIDs
        let tiled = Set(tiles.keys)
        let myPID = getpid()
        var appByPID: [pid_t: NSRunningApplication] = [:]
        var out: [PullableWindow] = []
        var seen = Set<CGWindowID>()
        for info in list {
            guard let rawID = info[kCGWindowNumber as String] as? Int, rawID > 0 else { continue }
            let id = CGWindowID(rawID)
            guard !tiled.contains(id), seen.insert(id).inserted else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0, let frame = wsFrame(info),
                frame.width >= CompanionAppStore.minWindowSize.width,
                frame.height >= CompanionAppStore.minWindowSize.height
            else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != myPID else { continue }
            let app: NSRunningApplication?
            if let cached = appByPID[pid] {
                app = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)
                if let resolved { appByPID[pid] = resolved }
                app = resolved
            }
            guard let app, app.activationPolicy == .regular,
                let bid = app.bundleIdentifier, !CompanionAppStore.isHardExcluded(bundleID: bid)
            else { continue }
            let title =
                (info[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let appName =
                app.localizedName ?? (info[kCGWindowOwnerName as String] as? String)
                ?? bid.split(separator: ".").last.map(String.init) ?? bid
            out.append(
                PullableWindow(
                    id: id,
                    pid: pid,
                    bundleID: bid,
                    appName: appName,
                    title: title,
                    frame: frame,
                    isOptedIn: opted.contains(bid),
                    isPulled: pulled.contains(id)))
        }
        return out.sorted {
            if $0.appName != $1.appName {
                return $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
            }
            return $0.id < $1.id
        }
    }

    /// Temporarily adopts one open non-browser window onto the canvas and refreshes discovery immediately.
    @discardableResult func pullCompanionWindow(_ id: CGWindowID) -> Bool {
        guard CompanionAppStore.shared.pullWindow(id: id) else { return false }
        lookDue = true
        refresh()
        return true
    }

    @objc private func pullCompanionMenuItem(_ sender: NSMenuItem) {
        let id = CGWindowID(sender.tag)
        if id != 0 { pullCompanionWindow(id) }
    }

    /// Presents a native menu of eligible desktop windows (or restores moved-out windows) for Command Bar `Pull Window Here`.
    func showPullWindowMenu() {
        let candidates = pullableWindows().filter { !$0.isPulled }
        if candidates.isEmpty {
            if !movedOut.isEmpty {
                bringBackFront()
            } else {
                showToast(Copy.Companion.noPullable)
            }
            return
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !movedOut.isEmpty {
            let restore = NSMenuItem(
                title: Copy.key("bringBack").title, action: #selector(bringBackItem), keyEquivalent: "")
            restore.target = self
            restore.image = Copy.icon("bringBack")
            menu.addItem(restore)
            menu.addItem(.separator())
        }
        let apps = CompanionAppStore.shared
        for w in candidates.prefix(20) {
            let shortTitle =
                w.title.count > 48 ? String(w.title.prefix(48)) + "\u{2026}" : w.title
            let label = shortTitle.isEmpty ? w.appName : "\(w.appName) \u{00B7} \(shortTitle)"
            let item = NSMenuItem(title: label, action: #selector(pullCompanionMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(w.id)
            let icon = apps.icon(for: w.bundleID).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        let pt = NSPoint(x: bounds.midX - 120, y: bounds.midY + 60)
        menu.withIcons.popUp(positioning: nil, at: pt, in: self)
    }
}
