// CrossBrowser: switch a tile's page into another installed browser (or private window) in place, preserving its
// exact canvas frame, zoom, colour, custom name, stack slot, and split side. Zero live blur inside `world` and
// zero repeating timers (one cancellable 8 s timeout DispatchWorkItem only).
import AppKit

/// Metadata captured before opening the target browser window so the arriving window drops into the exact slot.
struct PendingBrowserSwap: Equatable {
    let sourceID: CGWindowID
    let targetBundleID: String
    let targetName: String
    let incognito: Bool
    let url: URL
    let centre: CGPoint
    let size: CGSize
    let zoom: CGFloat
    let colour: String?
    let customName: String?
    let stackIndex: Int?
    let stackDepth: Int?
    let splitPair: SplitPair?
    let splitIsLeft: Bool?
    let wasSplitOpen: Bool
    let createdAt: Double
    let existingTargetWindowIDs: Set<CGWindowID>

    static let timeoutSeconds: TimeInterval = 8.0
}

/// Pure helpers for CrossBrowser target lists, URL normalization, and menu eligibility.
enum CrossBrowserPolicy {
    static func canOfferSwitch(isWeb: Bool, isConcealed: Bool) -> Bool {
        !isWeb && !isConcealed
    }

    /// Eligible browser targets from installed enabled browsers. Current browser is retained only so menus can
    /// mark it checked & disabled; pass `excludeCurrent: true` to omit it completely.
    static func targets(
        currentBundleID: String?, installed: [BrowserDescriptor], excludeCurrent: Bool = false
    ) -> [(descriptor: BrowserDescriptor, isCurrent: Bool)] {
        let host = currentBundleID.flatMap { BrowserRegistry.shared.hostBrowser(of: $0) } ?? currentBundleID
        return installed.compactMap { b in
            let current = host != nil && b.bundleID == host
            if excludeCurrent && current { return nil }
            return (b, current)
        }
    }

    /// Validates an address string suitable for opening in another browser. Rejects non-web internal schemes
    /// like `javascript:` or `data:` while accepting http, https, and file URLs.
    static func validatedSwitchURL(_ raw: String?) -> URL? {
        guard let url = pageLink(raw), let scheme = url.scheme?.lowercased() else { return nil }
        guard ["http", "https", "file"].contains(scheme) else { return nil }
        return url
    }

    /// Updates a pile array after replacing `sourceID` with `newID`, preserving exact index and depth.
    static func replacingInPiles(
        _ piles: [[CGWindowID]], sourceID: CGWindowID, newID: CGWindowID
    ) -> [[CGWindowID]] {
        piles.map { pile in
            pile.map { $0 == sourceID ? newID : $0 }
        }
    }

    /// Updates a split pair after replacing `sourceID` with `newID`, preserving left/right side and ratio.
    static func replacingInSplits(
        _ splits: [SplitPair], sourceID: CGWindowID, newID: CGWindowID
    ) -> [SplitPair] {
        splits.map { sp in
            guard sp.has(sourceID) else { return sp }
            return SplitPair(
                left: sp.left == sourceID ? newID : sp.left,
                right: sp.right == sourceID ? newID : sp.right,
                leftWas: sp.leftWas, rightWas: sp.rightWas,
                leftZoom: sp.leftZoom, rightZoom: sp.rightZoom,
                ratio: sp.ratio)
        }
    }

    /// Returns a resized 16×16 copy of a browser's application icon for crisp NSMenu display.
    static func menuIcon(forAppURL url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

/// Lightweight CALayer-only transition HUD mounted inside `tile.layer` (zero live blur inside `world`).
/// Displays a solid pill (`Tokens.solid(light:)`), a waking veil (`Tokens.wakingVeil(light:)`), and a bottom
/// `Tokens.WakeLine` accent sweep (skipped in `calm`).
final class SwitchBrowserOverlay {
    let veil = CALayer()
    let wakeTrack = CALayer()
    let pill = CALayer()
    let iconLayer = CALayer()
    let labelLayer = CATextLayer()
    private var sweepLayer: CAGradientLayer?
    private let targetName: String
    private let light: Bool

    init(bounds: CGRect, targetName: String, icon: NSImage?, scale: CGFloat) {
        self.targetName = targetName
        self.light = Settings.shared.theme.light
        let ink = Settings.shared.theme.ink

        veil.frame = bounds
        veil.zPosition = 6
        veil.backgroundColor = (light ? NSColor.white : NSColor.black).cgColor
        veil.opacity = Float(Tokens.wakingVeil(light: light))
        veil.actions = Chrome.still("position", "bounds", "backgroundColor")

        wakeTrack.zPosition = 7
        wakeTrack.masksToBounds = true
        wakeTrack.actions = Chrome.still("position", "bounds")
        wakeTrack.backgroundColor =
            calm
            ? Tokens.accent.withAlphaComponent(0.55).cgColor
            : NSColor(white: light ? 0 : 1, alpha: Tokens.WakeLine.track).cgColor

        pill.zPosition = 8
        pill.cornerRadius = 16
        pill.cornerCurve = .continuous
        pill.backgroundColor = Tokens.solid(light: light).cgColor
        pill.borderWidth = highContrast ? 1 : Tokens.hairline
        pill.borderColor =
            highContrast
            ? ink.withAlphaComponent(0.50).cgColor
            : ink.withAlphaComponent(light ? 0.14 : 0.18).cgColor
        pill.actions = Chrome.still("position", "bounds")

        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contents = icon
        pill.addSublayer(iconLayer)

        labelLayer.string = "Switching to \(targetName)…"
        labelLayer.font = Tokens.font((12, .medium, 0))
        labelLayer.fontSize = 12
        labelLayer.foregroundColor = ink.withAlphaComponent(Tokens.inkPrimary).cgColor
        labelLayer.alignmentMode = .left
        labelLayer.truncationMode = .end
        labelLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        labelLayer.actions = Chrome.still("position", "bounds")
        pill.addSublayer(labelLayer)

        layout(in: bounds, scale: scale)
        if !calm { startSweep(width: bounds.width) }
    }

    func attach(to layer: CALayer) {
        layer.addSublayer(veil)
        layer.addSublayer(wakeTrack)
        layer.addSublayer(pill)
    }

    func layout(in bounds: CGRect, scale: CGFloat) {
        let s = max(scale, 0.05)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.frame = bounds
        let trackH = Tokens.WakeLine.height / s
        wakeTrack.frame = CGRect(x: 0, y: 0, width: bounds.width, height: trackH)

        let text = "Switching to \(targetName)…" as NSString
        let textW = text.size(withAttributes: [.font: Tokens.font((12, .medium, 0))]).width.rounded(.up)
        let pillH: CGFloat = 32
        let pillW = min(max(textW + 12 + 16 + 6 + 14, 120), max(120, bounds.width * s - 24))
        let invScale = 1 / s
        pill.bounds = CGRect(x: 0, y: 0, width: pillW, height: pillH)
        pill.position = CGPoint(x: bounds.midX, y: bounds.midY)
        pill.transform = CATransform3DMakeScale(invScale, invScale, 1)
        iconLayer.frame = CGRect(x: 12, y: (pillH - 16) / 2, width: 16, height: 16)
        labelLayer.frame = CGRect(x: 34, y: (pillH - 16) / 2, width: max(20, pillW - 46), height: 16)
        CATransaction.commit()
    }

    private func startSweep(width: CGFloat) {
        let g = CAGradientLayer()
        let period = Tokens.Skeleton.sweepPeriod
        g.colors = [0, Tokens.Skeleton.sweep, 0].map { Tokens.accent.withAlphaComponent($0).cgColor }
        g.startPoint = CGPoint(x: 0, y: 0.5)
        g.endPoint = CGPoint(x: 1, y: 0.5)
        g.actions = Chrome.still("position", "bounds")
        let bandW = max(24, width * 0.3)
        g.bounds = CGRect(x: 0, y: 0, width: bandW, height: 200)
        g.position = CGPoint(x: -bandW / 2, y: 0)
        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -bandW / 2
        anim.toValue = width + bandW / 2
        anim.duration = period
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        g.add(anim, forKey: "switchSweep")
        wakeTrack.addSublayer(g)
        sweepLayer = g
    }

    func remove(animated: Bool, fadeDuration: Double = Tokens.wakeFade, liftDuration: Double = Tokens.wakeLift) {
        let layers: [CALayer] = [veil, wakeTrack, pill]
        guard animated else {
            sweepLayer?.removeAllAnimations()
            layers.forEach {
                $0.removeAllAnimations()
                $0.removeFromSuperlayer()
            }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            self?.sweepLayer?.removeAllAnimations()
            layers.forEach { $0.removeFromSuperlayer() }
        }
        for (l, d) in [
            (wakeTrack, Tokens.time(fadeDuration)), (pill, Tokens.time(fadeDuration)),
            (veil, Tokens.time(liftDuration)),
        ] {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = l.presentation()?.opacity ?? l.opacity
            a.toValue = 0
            a.duration = d
            a.timingFunction = easeOut
            l.add(a, forKey: "switchOut")
            l.opacity = 0
        }
        CATransaction.commit()
    }
}

private final class SwitchBrowserStoreEntry {
    weak var owner: CanvasView?
    var pendingBySource: [CGWindowID: PendingBrowserSwap] = [:]
    var overlaysBySource: [CGWindowID: SwitchBrowserOverlay] = [:]
    var timeoutsBySource: [CGWindowID: DispatchWorkItem] = [:]
    init(owner: CanvasView) { self.owner = owner }
}

private var switchBrowserStore: [ObjectIdentifier: SwitchBrowserStoreEntry] = [:]

private func switchStore(for view: CanvasView) -> SwitchBrowserStoreEntry {
    let key = ObjectIdentifier(view)
    if let hit = switchBrowserStore[key], hit.owner === view { return hit }
    switchBrowserStore = switchBrowserStore.filter { $0.value.owner != nil }
    let fresh = SwitchBrowserStoreEntry(owner: view)
    switchBrowserStore[key] = fresh
    return fresh
}

extension CanvasView {
    /// Active pending browser swap for a tile, if one is in flight.
    func pendingBrowserSwap(for sourceID: CGWindowID) -> PendingBrowserSwap? {
        switchStore(for: self).pendingBySource[sourceID]
    }

    /// All currently pending browser swaps on this canvas.
    var pendingBrowserSwaps: [CGWindowID: PendingBrowserSwap] {
        switchStore(for: self).pendingBySource
    }

    /// Builds the native `"Open in Another Browser"` submenu for a tile strip or More (`⋯`) menu.
    /// Returns `nil` for standalone web apps or concealed windows so callers simply omit the item.
    func switchBrowserMenu(
        for tile: Tile, installed: [BrowserDescriptor]? = nil, urlAvailable: Bool = true
    ) -> NSMenu? {
        guard CrossBrowserPolicy.canOfferSwitch(isWeb: tile.isWeb, isConcealed: isConcealed(tile)) else {
            return nil
        }
        let browsers = installed ?? BrowserRegistry.shared.installedBrowsers()
        guard !browsers.isEmpty else { return nil }
        let currentBundle = tile.app?.bundleIdentifier
        let entries = CrossBrowserPolicy.targets(currentBundleID: currentBundle, installed: browsers)
        let menu = NSMenu(title: "Open in Another Browser")
        menu.autoenablesItems = false

        if !urlAvailable {
            let note = NSMenuItem(title: "Page address unavailable", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            return menu
        }

        for (desc, isCurrent) in entries {
            let item = NSMenuItem(title: desc.shortName, action: nil, keyEquivalent: "")
            item.image = CrossBrowserPolicy.menuIcon(forAppURL: desc.url)
            if isCurrent {
                item.state = .on
                item.isEnabled = false
            } else {
                let box = MenuActionBox { [weak self, weak tile] in
                    guard let self, let tile else { return }
                    self.switchTileBrowser(tile: tile, to: desc, incognito: false)
                }
                item.representedObject = box
                item.target = box
                item.action = #selector(MenuActionBox.run)
                item.isEnabled = true
            }
            menu.addItem(item)
        }

        let currentHost = currentBundle.flatMap { BrowserRegistry.shared.hostBrowser(of: $0) } ?? currentBundle
        let privateTarget =
            browsers.first { $0.bundleID == currentHost } ?? browsers.first
        if let privateTarget {
            menu.addItem(.separator())
            let privItem = NSMenuItem(title: "Private Window", action: nil, keyEquivalent: "")
            privItem.image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: "Private Window")
            let box = MenuActionBox { [weak self, weak tile] in
                guard let self, let tile else { return }
                self.switchTileBrowser(tile: tile, to: privateTarget, incognito: true)
            }
            privItem.representedObject = box
            privItem.target = box
            privItem.action = #selector(MenuActionBox.run)
            privItem.isEnabled = true
            menu.addItem(privItem)
        }
        return menu
    }

    /// Captures exact geometry & metadata for a tile about to move to another browser.
    func capturePendingBrowserSwap(
        for tile: Tile, to target: BrowserDescriptor, url: URL, incognito: Bool,
        existingTargetWindowIDs: Set<CGWindowID> = []
    ) -> PendingBrowserSwap {
        var stackIndex: Int?
        var stackDepth: Int?
        for (pi, p) in piles.enumerated() {
            if let di = p.firstIndex(of: tile.id) {
                stackIndex = pi
                stackDepth = di
                break
            }
        }
        let sp = split(of: tile)
        return PendingBrowserSwap(
            sourceID: tile.id,
            targetBundleID: target.bundleID,
            targetName: incognito ? "\(target.shortName) (Private)" : target.shortName,
            incognito: incognito,
            url: url,
            centre: tile.layer.position,
            size: tile.want ?? tile.size,
            zoom: ownZoom(tile),
            colour: tileColours[String(tile.id)],
            customName: tileNames[String(tile.id)],
            stackIndex: stackIndex,
            stackDepth: stackDepth,
            splitPair: sp,
            splitIsLeft: sp.map { $0.left == tile.id },
            wasSplitOpen: splitPair?.has(tile.id) == true,
            createdAt: CACurrentMediaTime(),
            existingTargetWindowIDs: existingTargetWindowIDs)
    }

    /// Switches `tile` to `target` browser (or private window) in place with a solid HUD pill + wake-line sweep,
    /// preserving exact geometry, metadata, stack index, and split side. Uses one cancellable 8 s timeout timer.
    func switchTileBrowser(
        tile: Tile, to target: BrowserDescriptor, incognito: Bool = false, customURL: URL? = nil,
        timeout: TimeInterval = PendingBrowserSwap.timeoutSeconds
    ) {
        guard CrossBrowserPolicy.canOfferSwitch(isWeb: tile.isWeb, isConcealed: isConcealed(tile)) else { return }
        let store = switchStore(for: self)
        // Cancel any prior swap on this tile before starting a new one.
        store.timeoutsBySource[tile.id]?.cancel()
        store.overlaysBySource[tile.id]?.remove(animated: false)

        let labelName = incognito ? "\(target.shortName) Private" : target.shortName
        let icon = CrossBrowserPolicy.menuIcon(forAppURL: target.url)
        let overlay = SwitchBrowserOverlay(
            bounds: tile.layer.bounds, targetName: labelName, icon: icon, scale: cam.scale)
        overlay.attach(to: tile.layer)
        store.overlaysBySource[tile.id] = overlay

        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [
                .announcement: "Switching window to \(labelName)",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])

        let armTimeout: (URL?) -> Void = { [weak self, weak tile] retryURL in
            guard let self else { return }
            let work = DispatchWorkItem { [weak self, weak tile] in
                guard let self else { return }
                self.restorePendingBrowserSwap(sourceID: tile?.id ?? 0, targetName: labelName) {
                    if let tile {
                        self.switchTileBrowser(tile: tile, to: target, incognito: incognito, customURL: retryURL)
                    }
                }
            }
            let key = tile?.id ?? 0
            switchStore(for: self).timeoutsBySource[key] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        }

        if let customURL {
            let pending = capturePendingBrowserSwap(for: tile, to: target, url: customURL, incognito: incognito)
            store.pendingBySource[tile.id] = pending
            armTimeout(customURL)
            openSwappedURL(customURL, in: target, incognito: incognito)
            return
        }

        let sourceID = tile.id
        let pid = tile.pid
        let knownAX = tile.ax
        let titleHint = tile.tabTitle ?? ""
        let bundleID = tile.app?.bundleIdentifier

        axQueue.async { [weak self, weak tile] in
            var resolved: URL?
            let bridgeTabs = BrowserRegistry.shared.bridgeTabs(
                forWindowID: sourceID, title: titleHint, bundleID: bundleID)
            if let activeTab = bridgeTabs.first(where: \.active) ?? bridgeTabs.first {
                resolved = CrossBrowserPolicy.validatedSwitchURL(activeTab.url)
            }
            if resolved == nil, let pid, let w = axWindow(sourceID, pid: pid, known: knownAX) {
                resolved =
                    CrossBrowserPolicy.validatedSwitchURL(axString(w, kAXDocumentAttribute))
                    ?? CrossBrowserPolicy.validatedSwitchURL(
                        addressField(w).flatMap { axString($0, kAXValueAttribute) })
            }

            DispatchQueue.main.async {
                guard let self, !Tile.quitting else { return }
                guard let tile, self.tiles[sourceID] === tile else {
                    self.clearSwitchBrowserState(for: sourceID)
                    return
                }
                guard let url = resolved else {
                    self.clearSwitchBrowserState(for: sourceID)
                    self.showToast("Page address unavailable")
                    return
                }
                let existingIDs = Set(
                    self.tiles.values
                        .filter { $0.app?.bundleIdentifier == target.bundleID }
                        .map(\.id))
                let pending = self.capturePendingBrowserSwap(
                    for: tile, to: target, url: url, incognito: incognito, existingTargetWindowIDs: existingIDs)
                switchStore(for: self).pendingBySource[sourceID] = pending
                armTimeout(url)
                self.openSwappedURL(url, in: target, incognito: incognito)
            }
        }
    }

    private func openSwappedURL(_ url: URL, in target: BrowserDescriptor, incognito: Bool) {
        let adapter = BrowserRegistry.shared.anyAdapter(for: target.bundleID)
        let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).isEmpty
        if incognito {
            var args = adapter?.coldStartArguments(incognito: true, bundleID: target.bundleID) ?? []
            if args.isEmpty {
                switch adapter?.engine {
                case .gecko: args = ["-private-window", url.absoluteString]
                case .chromium: args = ["--incognito", url.absoluteString]
                default: args = [url.absoluteString]
                }
            } else {
                args.append(url.absoluteString)
            }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.arguments = args
            cfg.createsNewApplicationInstance = false
            cfg.activates = false
            NSWorkspace.shared.openApplication(at: target.url, configuration: cfg) { _, err in
                if let err { log("crossbrowser: open incognito failed \(err.localizedDescription)") }
            }
            return
        }
        // When a browser is already running, request a brand-new window rather than a tab inside an existing window
        // so the arriving window drops into the exact swap slot instead of hitting the 8 s timeout.
        if isRunning {
            let newWinArgs = adapter?.coldStartArguments(incognito: false, bundleID: target.bundleID) ?? []
            if !newWinArgs.isEmpty {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.arguments = newWinArgs + [url.absoluteString]
                cfg.createsNewApplicationInstance = false
                cfg.activates = false
                NSWorkspace.shared.openApplication(at: target.url, configuration: cfg) { _, err in
                    if let err { log("crossbrowser: open new window failed \(err.localizedDescription)") }
                }
                return
            }
            if target.bundleID == "com.apple.Safari" {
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
                        let cfg = NSWorkspace.OpenConfiguration()
                        cfg.activates = false
                        NSWorkspace.shared.open([url], withApplicationAt: target.url, configuration: cfg)
                    }
                }
                return
            }
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.open([url], withApplicationAt: target.url, configuration: cfg) { _, err in
            if let err { log("crossbrowser: open url failed \(err.localizedDescription)") }
        }
    }

    /// Adopts an arriving browser window into the exact slot saved in `PendingBrowserSwap`, crossfades in
    /// `Tokens.unveil` (`180 ms`), lifts the veil in `Tokens.wakeLift` (`320 ms`), fires `.land` haptic,
    /// announces completion, and requests closing the old window (respecting multi-tab confirmations).
    @discardableResult
    func completeBrowserSwap(
        sourceID: CGWindowID, arrivedTile: Tile, closeSource: Bool = true
    ) -> Bool {
        let store = switchStore(for: self)
        guard let pending = store.pendingBySource.removeValue(forKey: sourceID) else { return false }
        store.timeoutsBySource.removeValue(forKey: sourceID)?.cancel()
        let overlay = store.overlaysBySource.removeValue(forKey: sourceID)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setSize(arrivedTile, size: pending.size, zoom: pending.zoom, centre: pending.centre)
        arrivedTile.incognito = pending.incognito
        if let colour = pending.colour {
            tileColours[String(arrivedTile.id)] = colour
            tileColours[String(sourceID)] = nil
        }
        if let customName = pending.customName {
            tileNames[String(arrivedTile.id)] = customName
            tileNames[String(sourceID)] = nil
        }
        // Preserve exact stack index and depth.
        piles = CrossBrowserPolicy.replacingInPiles(piles, sourceID: sourceID, newID: arrivedTile.id)
        // Preserve exact split pair & side.
        splits = CrossBrowserPolicy.replacingInSplits(splits, sourceID: sourceID, newID: arrivedTile.id)
        if let active = splitPair, active.has(sourceID) {
            splitPair = CrossBrowserPolicy.replacingInSplits([active], sourceID: sourceID, newID: arrivedTile.id).first
        }
        CATransaction.commit()

        // Crossfade arriving tile over the slot in Tokens.unveil (180 ms easeOut; 1 ms in calm).
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = Tokens.unveil
        fade.timingFunction = easeOut
        arrivedTile.layer.add(fade, forKey: "switchUnveil")
        arrivedTile.layer.opacity = 1

        overlay?.remove(animated: true, fadeDuration: Tokens.wakeFade, liftDuration: Tokens.wakeLift)
        if let oldTile = tiles[sourceID], oldTile !== arrivedTile {
            if closeSource {
                requestClose([oldTile])
            }
        }
        if focus?.id == sourceID { focus = arrivedTile }
        if pending.wasSplitOpen, let active = splitPair { layoutSplitPair(active, animated: false) }
        layPiles()
        dressStrips()
        savePlaces()
        haptic(.land)
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [
                .announcement: "Opened in \(pending.targetName)",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        return true
    }

    /// Cancels a pending swap, lifts the transition veil cleanly, leaves the original tile live and untouched,
    /// and shows a retry toast (`"Couldn't open page in <Browser>."`).
    func restorePendingBrowserSwap(
        sourceID: CGWindowID, targetName: String? = nil, retry: (() -> Void)? = nil
    ) {
        let store = switchStore(for: self)
        let pending = store.pendingBySource.removeValue(forKey: sourceID)
        store.timeoutsBySource.removeValue(forKey: sourceID)?.cancel()
        let overlay = store.overlaysBySource.removeValue(forKey: sourceID)
        overlay?.remove(animated: true, fadeDuration: Tokens.wakeFade, liftDuration: Tokens.wakeFade)
        guard pending != nil || overlay != nil else { return }
        let name = targetName ?? pending?.targetName ?? "browser"
        if let tile = tiles[sourceID] {
            tile.layer.opacity = 1
            tile.strip.opacity = 1
            tile.shadow.opacity = 1
        }
        showToast("Couldn't open page in \(name).", action: retry != nil ? "Try Again" : nil, retry)
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [
                .announcement: "Couldn't open page in \(name).",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    func clearSwitchBrowserState(for sourceID: CGWindowID) {
        let store = switchStore(for: self)
        store.pendingBySource.removeValue(forKey: sourceID)
        store.timeoutsBySource.removeValue(forKey: sourceID)?.cancel()
        store.overlaysBySource.removeValue(forKey: sourceID)?.remove(animated: false)
    }

    /// Checks whether a newly arrived tile satisfies any in-flight `PendingBrowserSwap`.
    /// Intended to be called by `CanvasView` when adding a new browser window.
    @discardableResult
    func adoptPendingBrowserSwapIfMatching(_ tile: Tile) -> Bool {
        let bid = tile.app?.bundleIdentifier
        guard let bid else { return false }
        let store = switchStore(for: self)
        guard
            let match = store.pendingBySource.values.first(where: {
                $0.targetBundleID == bid && !$0.existingTargetWindowIDs.contains(tile.id)
                    && tile.id != $0.sourceID
            })
        else { return false }
        return completeBrowserSwap(sourceID: match.sourceID, arrivedTile: tile, closeSource: true)
    }

    #if HOOKS
        func testOverlayCount(for sourceID: CGWindowID) -> Int {
            switchStore(for: self).overlaysBySource[sourceID] == nil ? 0 : 1
        }
        func testBeginPendingSwap(
            tile: Tile, target: BrowserDescriptor, url: URL, incognito: Bool = false, timeout: TimeInterval = 8.0
        ) {
            let store = switchStore(for: self)
            store.timeoutsBySource[tile.id]?.cancel()
            store.overlaysBySource[tile.id]?.remove(animated: false)
            let pending = capturePendingBrowserSwap(for: tile, to: target, url: url, incognito: incognito)
            store.pendingBySource[tile.id] = pending
            let overlay = SwitchBrowserOverlay(
                bounds: tile.layer.bounds, targetName: target.shortName, icon: nil, scale: cam.scale)
            overlay.attach(to: tile.layer)
            store.overlaysBySource[tile.id] = overlay
            let work = DispatchWorkItem { [weak self] in
                self?.restorePendingBrowserSwap(sourceID: tile.id, targetName: target.shortName)
            }
            store.timeoutsBySource[tile.id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        }
    #endif
}
