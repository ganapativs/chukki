// Links: the address of a window's page, to copy or to share with the Mac's own share menu, Chrome's Reopen,
// Quick Open URL launching across supported browsers, and guarded ⌘V Paste Links onto the empty canvas.
import AppKit

/// The address as a link: Chrome's field leaves https:// out. nil: an empty tab, or words you are typing.
func pageLink(_ s: String?) -> URL? {
    guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
        !s.contains(" "), s.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    if let u = URL(string: s), let k = u.scheme,
        s.hasPrefix(k + "://") || ["about", "data", "mailto", "javascript", "vbscript"].contains(k.lowercased())
    {
        return ["http", "https", "file", "chrome", "chrome-extension"].contains(k.lowercased()) ? u : nil
    }
    guard let host = s.split(separator: "/").first, host.contains(".") || host.hasPrefix("localhost") else {
        return nil
    }
    return URL(string: (host.hasPrefix("localhost") || host.hasPrefix("127.") ? "http://" : "https://") + s)
}

/// Extracts valid, deduplicated `http`/`https` URLs from pasted clipboard text (plain lines, whitespace-separated,
/// angle-bracketed `<https://...>`, or Markdown `[label](https://...)`), preserving order up to `maxCount`.
func parsePastedURLs(from text: String, maxCount: Int = 12) -> [URL] {
    guard maxCount > 0, !text.isEmpty else { return [] }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }

    // Split by whitespace/newlines preserving original order; the token trimmer handles Markdown `[label](url)`
    // (including multi-word labels and balanced parentheses such as Wikipedia URLs) cleanly in one pass.
    let rawCandidates = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }

    var seen = Set<String>()
    var out: [URL] = []
    let leadingTrim = CharacterSet(charactersIn: "<([\"'")
    let trailingTrim = CharacterSet(charactersIn: ">)]\"'.,;!?")

    for raw in rawCandidates {
        var token = raw
        // If this token is part of a markdown link like `[docs](https://example.com)`, strip up to `](`.
        if let idx = token.range(of: "](") {
            token = String(token[idx.upperBound...])
        }
        while let first = token.unicodeScalars.first, leadingTrim.contains(first) {
            token.unicodeScalars.removeFirst()
        }
        while let last = token.unicodeScalars.last, trailingTrim.contains(last) {
            // Preserve balanced closing parenthesis inside URLs such as Wikipedia links.
            if last == ")" {
                let opens = token.filter { $0 == "(" }.count
                let closes = token.filter { $0 == ")" }.count
                if opens >= closes { break }
            }
            token.unicodeScalars.removeLast()
        }
        guard !token.isEmpty, let url = pageLink(token),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty
        else { continue }
        // Require a real dot in host (or localhost) so bare punctuation-free words never pass.
        guard host.contains(".") || host.lowercased() == "localhost" else { continue }
        let key = url.absoluteString
        if seen.insert(key).inserted {
            out.append(url)
            if out.count >= maxCount { break }
        }
    }
    return out
}

/// Computes target canvas centres for pasted links: 1-2 links sit cleanly side-by-side; 3+ links group into a stack.
func planPastedLinksLayout(
    count: Int, origin: CGPoint, tileSize: CGSize = CanvasView.workSize, gap: CGFloat = Tokens.fillGap
) -> (spots: [CGPoint], shouldStack: Bool) {
    guard count > 0 else { return ([], false) }
    if count == 1 {
        return ([origin], false)
    }
    if count == 2 {
        let halfStep = (tileSize.width + gap) / 2
        return ([CGPoint(x: origin.x - halfStep, y: origin.y), CGPoint(x: origin.x + halfStep, y: origin.y)], false)
    }
    return (Array(repeating: origin, count: count), true)
}

/// How a URL should be handed to a browser so Private/Incognito and New Window flags take effect even when running.
enum BrowserURLLaunchPlan: Equatable {
    case openApplication(arguments: [String], createsNewInstance: Bool)
    case safariNewWindow
    case workspaceOpen
    case unsupportedPrivate
}

/// Computes the LaunchServices strategy for opening `url` in `bundleID`.
/// When a Chromium or Gecko browser is already running, LaunchServices ignores `arguments` unless
/// `createsNewApplicationInstance` is true; the short-lived process forwards the command to the existing instance and exits.
/// Private requests never downgrade to a normal window/tab.
func planBrowserURLLaunch(
    _ url: URL,
    bundleID: String,
    incognito: Bool,
    newWindow: Bool,
    isRunning: Bool,
    adapter: BrowserAdapter?
) -> BrowserURLLaunchPlan {
    if incognito || newWindow {
        let coldArgs = adapter?.coldStartArguments(incognito: incognito, bundleID: bundleID) ?? []
        if !coldArgs.isEmpty {
            return .openApplication(arguments: coldArgs + [url.absoluteString], createsNewInstance: isRunning)
        }
        if incognito {
            return .unsupportedPrivate
        }
        if bundleID == "com.apple.Safari", isRunning {
            return .safariNewWindow
        }
    }
    return .workspaceOpen
}

/// Opens `url` in `appURL` according to `planBrowserURLLaunch`.
/// Never downgrades a private request to a normal window/tab on unsupported browsers or launch errors.
/// Returns `false` if the request was refused without launching.
@discardableResult
func launchBrowserURL(
    _ url: URL,
    appURL: URL,
    bundleID: String,
    incognito: Bool,
    newWindow: Bool = true,
    onFailure: ((String) -> Void)? = nil
) -> Bool {
    let adapter = BrowserRegistry.shared.anyAdapter(for: bundleID)
    let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    switch planBrowserURLLaunch(
        url, bundleID: bundleID, incognito: incognito, newWindow: newWindow, isRunning: isRunning, adapter: adapter)
    {
    case .openApplication(let args, let createsNewInstance):
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.arguments = args
        cfg.createsNewApplicationInstance = createsNewInstance
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, err in
            if let err {
                log("links: openApplication failed (\(bundleID), incognito=\(incognito)): \(err.localizedDescription)")
                DispatchQueue.main.async {
                    if incognito {
                        onFailure?("Could not open a private window in this browser.")
                    } else {
                        let fallback = NSWorkspace.OpenConfiguration()
                        fallback.activates = false
                        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: fallback)
                    }
                }
            }
        }
        return true
    case .safariNewWindow:
        let urlStr = url.absoluteString
        axQueue.async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = [
                "-e", "on run argv",
                "-e", "tell application \"Safari\" to make new document with properties {URL:(item 1 of argv)}",
                "-e", "end run",
                "--", urlStr,
            ]
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                if proc.terminationStatus == 0 { return }
            }
            DispatchQueue.main.async {
                let fallback = NSWorkspace.OpenConfiguration()
                fallback.activates = false
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: fallback)
            }
        }
        return true
    case .unsupportedPrivate:
        log("links: private URL launch unsupported for \(bundleID)")
        onFailure?("This browser doesn't support opening links in a private window directly.")
        return false
    case .workspaceOpen:
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg)
        return true
    }
}

/// Tracks expected spots/split/stack grouping for URLs recently launched from Quick Open or Paste Links.
struct PendingLinkExpectation {
    let url: URL
    let domain: String?
    let bundleID: String
    let spot: CGPoint
    let incognito: Bool
    let stackGroupKey: String?
    let splitAnchorID: CGWindowID?
    let createdAt: Double
    let expiresAt: Double

    init(
        url: URL, domain: String?, bundleID: String, spot: CGPoint, incognito: Bool = false,
        stackGroupKey: String?, splitAnchorID: CGWindowID?, createdAt: Double, expiresAt: Double
    ) {
        self.url = url
        self.domain = domain
        self.bundleID = bundleID
        self.spot = spot
        self.incognito = incognito
        self.stackGroupKey = stackGroupKey
        self.splitAnchorID = splitAnchorID
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

private final class PendingLinkBox {
    weak var owner: CanvasView?
    var queue: [PendingLinkExpectation] = []
    var stackedIDsByGroup: [String: [CGWindowID]] = [:]
    init(owner: CanvasView) { self.owner = owner }
}

private var pendingLinkBoxes: [ObjectIdentifier: PendingLinkBox] = [:]

// a test never writes over what you copied
let linkBoard = hooks ? NSPasteboard(name: .init("app.chukki.test")) : .general

extension CanvasView {
    private func pendingLinksBox() -> PendingLinkBox {
        pendingLinkBoxes = pendingLinkBoxes.filter { $0.value.owner != nil }
        let key = ObjectIdentifier(self)
        if let box = pendingLinkBoxes[key] { return box }
        let box = PendingLinkBox(owner: self)
        pendingLinkBoxes[key] = box
        return box
    }

    /// Pending link expectations currently waiting to land (used by offscreen tests & arrival hook).
    var pendingLinkExpectations: [PendingLinkExpectation] {
        let now = CACurrentMediaTime()
        let box = pendingLinksBox()
        box.queue.removeAll { $0.expiresAt < now }
        return box.queue
    }

    /// Clears pending link expectations (e.g. test cleanup).
    func clearPendingLinks() {
        let box = pendingLinksBox()
        box.queue.removeAll()
        box.stackedIDsByGroup.removeAll()
    }

    /// Resolves the best enabled browser bundle ID for Quick Open / Paste Links across all supported browsers.
    func preferredBrowserForURL(explicit: String? = nil) -> String {
        if let explicit, !explicit.isEmpty, BrowserRegistry.shared.isBrowserEnabled(explicit) {
            return explicit
        }
        return NewWindowPopoverView.resolvedBrowserID(
            browsers: BrowserRegistry.shared.installedBrowsers(),
            focusBrowserID: focus?.app?.bundleIdentifier) ?? chromeID
    }

    /// Opens a URL as a new window/tile in the chosen (or active/remembered) browser across Chrome, Safari,
    /// Firefox, Brave, Edge, Arc, and Dia. Supports side-by-side Split and Private window modes.
    /// Returns `false` if the request was refused (for example, an unsupported private URL launch).
    @discardableResult func openURLInBrowser(
        _ url: URL,
        browserID: String? = nil,
        incognito: Bool = false,
        splitWith anchor: Tile? = nil,
        at spot: CGPoint? = nil,
        stackGroupKey: String? = nil,
        openHandler: ((URL, String, Bool) -> Void)? = nil
    ) -> Bool {
        let targetBundle = preferredBrowserForURL(explicit: browserID)
        let targetSpot =
            spot
            ?? freeSpot(
                near: cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY)),
                among: ordered.map(\.layer.position), size: CanvasView.workSize)
        let now = CACurrentMediaTime()
        let adapter = BrowserRegistry.shared.anyAdapter(for: targetBundle)
        let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: targetBundle).isEmpty
        let plan = planBrowserURLLaunch(
            url, bundleID: targetBundle, incognito: incognito, newWindow: true,
            isRunning: isRunning, adapter: adapter)
        let ttl: Double = plan == .workspaceOpen ? 4.0 : 20.0
        let exp = PendingLinkExpectation(
            url: url,
            domain: normalizedDomain(from: url.absoluteString),
            bundleID: targetBundle,
            spot: targetSpot,
            incognito: incognito,
            stackGroupKey: stackGroupKey,
            splitAnchorID: anchor?.id,
            createdAt: now,
            expiresAt: now + ttl)
        let box = pendingLinksBox()
        box.queue.removeAll { $0.expiresAt < now }
        box.queue.append(exp)
        pendingSpot = targetSpot
        pendingProfile = nil
        pendingIncognito = incognito
        pendingAfter = lastMaxID
        pendingTaken = nil
        pendingProfiles = 0
        pendingPid =
            NSRunningApplication.runningApplications(withBundleIdentifier: targetBundle).first?.processIdentifier ?? 0
        lastAsk = (targetBundle, nil, incognito, targetSpot, nil)
        pollFast = max(pollFast, now + ttl)

        if let openHandler {
            openHandler(url, targetBundle, incognito)
            return true
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundle) else {
            box.queue.removeAll { $0.url == url && $0.createdAt == now }
            if pendingSpot == targetSpot {
                pendingSpot = nil
                pendingIncognito = false
                pendingTaken = nil
            }
            if incognito {
                showToast("Could not find browser to open a private window.")
                return false
            }
            NSWorkspace.shared.open(url)
            return true
        }
        let launched = launchBrowserURL(
            url, appURL: appURL, bundleID: targetBundle, incognito: incognito, newWindow: true
        ) { [weak self] msg in
            guard let self else { return }
            self.pendingLinksBox().queue.removeAll { $0.url == url && $0.createdAt == now }
            if self.pendingSpot == targetSpot {
                self.pendingSpot = nil
                self.pendingIncognito = false
                self.pendingTaken = nil
            }
            self.showToast(msg)
        }
        if !launched {
            box.queue.removeAll { $0.url == url && $0.createdAt == now }
            if pendingSpot == targetSpot {
                pendingSpot = nil
                pendingIncognito = false
                pendingTaken = nil
            }
            return false
        }
        return true
    }

    /// Integration hook called when a newly arrived tile is adopted: places it at its expected Quick Open / Paste
    /// Links position and groups into a stack or split when requested.
    @discardableResult func applyPendingLinkIfNeeded(for tile: Tile, urlHint: String? = nil) -> Bool {
        let now = CACurrentMediaTime()
        let box = pendingLinksBox()
        box.queue.removeAll { $0.expiresAt < now }
        guard !box.queue.isEmpty else { return false }
        let tileBundle = tile.app?.bundleIdentifier
        let tileTitle = tile.tabTitle ?? tile.window?.title ?? ""
        let tileDomain = urlHint.flatMap(normalizedDomain(from:)) ?? normalizedDomain(from: tileTitle)
        guard
            let idx =
                box.queue.firstIndex(where: { e in
                    (tileBundle == nil || e.bundleID == tileBundle)
                        && e.incognito == tile.incognito
                        && (tileDomain != nil && e.domain == tileDomain)
                })
                ?? box.queue.firstIndex(where: { e in
                    (tileBundle == nil || e.bundleID == tileBundle) && e.incognito == tile.incognito
                })
        else { return false }
        let exp = box.queue.remove(at: idx)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.layer.position = exp.spot
        CATransaction.commit()
        if let anchorID = exp.splitAnchorID, let anchor = tiles[anchorID], anchor !== tile,
            page == nil, splitHasRoom(),
            let pair = makeSplit(anchor, tile, .even, mid: anchor.layer.position)
        {
            openSplit(pair, on: tile)
        } else if let groupKey = exp.stackGroupKey {
            var members = box.stackedIDsByGroup[groupKey, default: []]
            if !members.contains(tile.id) { members.append(tile.id) }
            box.stackedIDsByGroup[groupKey] = members
            if members.count >= 2 {
                // Keep all arrived tiles for this paste batch grouped in one stack.
                let memberSet = Set(members)
                piles.removeAll { !Set($0).isDisjoint(with: memberSet) }
                piles.append(members)
                settlePiles(Tokens.arrange)
            }
        }
        savePlaces()
        layoutMap()
        return true
    }

    /// Opens pasted URLs onto the canvas: 1-2 links land as neat side-by-side tiles; 3+ links group into a stack
    /// (overridable via `forceStack`). Strictly invoked only from guarded empty-canvas `⌘V` or its confirmation pill.
    @discardableResult func pasteLinksToCanvas(
        _ urls: [URL],
        at spot: CGPoint? = nil,
        browserID: String? = nil,
        forceStack: Bool? = nil,
        openHandler: ((URL, String, Bool) -> Void)? = nil
    ) -> Bool {
        let capped = Array(urls.prefix(12))
        guard !capped.isEmpty else { return false }
        let anchor =
            spot
            ?? freeSpot(
                near: cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY)),
                among: ordered.map(\.layer.position), size: CanvasView.workSize)
        let plan = planPastedLinksLayout(count: capped.count, origin: anchor, tileSize: CanvasView.workSize)
        let shouldStack = forceStack ?? plan.shouldStack
        let spots: [CGPoint]
        if shouldStack {
            spots = Array(repeating: anchor, count: capped.count)
        } else if capped.count > 2 {
            let step = CanvasView.workSize.width + Tokens.fillGap
            let startX = anchor.x - step * CGFloat(capped.count - 1) / 2
            spots = (0..<capped.count).map { CGPoint(x: startX + CGFloat($0) * step, y: anchor.y) }
        } else {
            spots = plan.spots
        }
        let groupKey = shouldStack ? "paste-\(UUID().uuidString)" : nil
        let targetBundle = preferredBrowserForURL(explicit: browserID)
        for (i, url) in capped.enumerated() {
            let tileSpot = spots.indices.contains(i) ? spots[i] : anchor
            openURLInBrowser(
                url, browserID: targetBundle, incognito: false, splitWith: nil,
                at: tileSpot, stackGroupKey: groupKey, openHandler: openHandler)
        }
        haptic(.snap)
        let msg = "Opened \(capped.count) link\(capped.count == 1 ? "" : "s")"
        showToast(msg)
        log("links: pasted \(capped.count) link(s)\(shouldStack ? " as stack" : "")")
        return true
    }

    /// Reads the pasteboard and opens a single URL immediately, or prompts with an actionable confirmation pill
    /// (`"Open N copied links?"` with `"As Stack"` / `"Side by Side"`) when 2+ URLs are pasted so accidental `⌘V`
    /// never launches a burst of windows unexpectedly.
    @discardableResult func pasteLinksFromClipboard(
        pasteboard: NSPasteboard = linkBoard,
        at spot: CGPoint? = nil,
        openHandler: ((URL, String, Bool) -> Void)? = nil
    ) -> Bool {
        guard let text = pasteboard.string(forType: .string) else { return false }
        let urls = parsePastedURLs(from: text)
        guard !urls.isEmpty else { return false }
        if urls.count == 1 {
            return pasteLinksToCanvas(urls, at: spot, openHandler: openHandler)
        }
        haptic(.change)
        showToast(
            "Open \(urls.count) copied links?",
            actions: [
                (
                    "As Stack",
                    { [weak self] in
                        self?.pasteLinksToCanvas(urls, at: spot, forceStack: true, openHandler: openHandler)
                    }
                ),
                (
                    "Side by Side",
                    { [weak self] in
                        self?.pasteLinksToCanvas(urls, at: spot, forceStack: false, openHandler: openHandler)
                    }
                ),
            ])
        return true
    }

    /// The windows' links, in their order. Chrome answers off the main thread. ponytail: a page that fills the
    /// screen has no address field and gives none.
    private func links(_ ts: [Tile], _ then: @escaping ([URL]) -> Void) {
        let asked = ts.compactMap { t in t.pid.map { (t.id, $0, t.ax) } }
        axQueue.async { [weak self] in
            let us = asked.compactMap { id, pid, ax in
                axWindow(id, pid: pid, known: ax).flatMap { w in
                    pageLink(axString(w, kAXDocumentAttribute))
                        ?? pageLink(addressField(w).flatMap { axString($0, kAXValueAttribute) })
                }
            }
            DispatchQueue.main.async {
                guard let self, !Tile.quitting else { return }
                log("links: \(us.count) of \(asked.count) windows")  // never the address itself
                if us.isEmpty { self.showToast(Copy.Toast.noLink) } else { then(us) }
            }
        }
    }
    func copyLinks(_ ts: [Tile]) {
        links(ts) { [weak self] us in
            linkBoard.clearContents()
            linkBoard.setString(us.map(\.absoluteString).joined(separator: "\n"), forType: .string)
            haptic(.press)
            self?.showToast(Copy.Toast.copied(us.count))
        }
    }
    /// The Mac's share menu, at `v` (a button) or at the window's name.
    func share(_ ts: [Tile], from v: NSView? = nil) {
        links(ts) { [weak self] us in
            guard let self else { return }
            let r = ts.first.map { self.cam.toView($0.layer.frame) } ?? .zero
            let name = CGRect(x: r.minX, y: r.maxY, width: min(r.width, 160), height: CanvasView.header).intersection(
                self.bounds)
            let here: NSView
            let at: CGRect
            if let v, v.window != nil {
                here = v
                at = v.bounds
            } else {
                here = self
                at = name.isEmpty ? CGRect(x: self.bounds.midX, y: self.bounds.midY, width: 1, height: 1) : name
            }
            NSSharingServicePicker(items: us).show(
                relativeTo: at, of: here, preferredEdge: here === self ? .minY : .maxY)
            log("share: the menu shows")
        }
    }
    @objc func copyLinkItem(_ i: NSMenuItem) { copyLinks(meant(i)) }
    @objc func shareItem(_ i: NSMenuItem) { if let t = tiles[CGWindowID(i.tag)] { share(targets(t)) } }
    /// File > Reopen Last Closed: Chrome's own, so a window comes back with its tabs. ponytail: Chrome asks the
    /// profile it used last.
    @objc func reopenClosed() {
        let bid =
            NewWindowPopoverView.resolvedBrowserID(
                browsers: BrowserRegistry.shared.installedBrowsers(),
                focusBrowserID: focus?.app?.bundleIdentifier) ?? chromeID
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.processIdentifier
        else { return }
        axQueue.async { [weak self] in
            let ok = chromeFile(pid, .reopenClosed, bundleID: bid)
            let m = ok ? [] : chromeMenu(pid, "File")
            let i = FileItem.reopenClosed.rawValue
            // greyed in Chrome's own menu; a menu that cannot be read says nothing
            let none = bid == chromeID && m.count > i && !axBool(m[i], kAXEnabledAttribute)
            log("reopen: \(ok ? "asked" : none ? "browser has nothing to reopen" : "browser did not take it")")
            if none { DispatchQueue.main.async { self?.showToast(Copy.Toast.nothingClosed) } }
        }
        pollFast = max(pollFast, CACurrentMediaTime() + 3)
    }
}
