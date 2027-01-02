// FilterLens: lightweight canvas lens bar (All, Browser, Profile, Private) using pure CALayer.opacity dimming
// (0.22, or 0.15 in High Contrast; zero GPU blur, zero extra streams, zero timers), plus smart URL dedup helpers.
import AppKit
import Carbon.HIToolbox

/// Active canvas filter lens.
enum FilterLens: Equatable, Hashable {
    case all
    case browser(String)
    case profile(String)
    case privateOnly

    var label: String {
        switch self {
        case .all: "All"
        case .browser(let bundleID): BrowserRegistry.shared.shortName(bundleID)
        case .profile(let name): name
        case .privateOnly: "Private"
        }
    }

    func matches(bundleID: String?, profile: String?, isPrivate: Bool) -> Bool {
        switch self {
        case .all:
            return true
        case .browser(let want):
            let host = bundleID.flatMap { BrowserRegistry.shared.hostBrowser(of: $0) } ?? bundleID
            return host == want
        case .profile(let want):
            return !isPrivate && profile == want
        case .privateOnly:
            return isPrivate
        }
    }

    func matches(_ tile: Tile) -> Bool {
        matches(bundleID: tile.app?.bundleIdentifier, profile: tile.profile, isPrivate: tile.incognito)
    }

    /// Pure opacity helper for non-matching tiles: `0.22` normal, `0.15` in High Contrast.
    static func dimOpacity(matches: Bool, highContrast hc: Bool = highContrast) -> Float {
        if matches { return 1.0 }
        return hc ? 0.15 : 0.22
    }

    /// Builds ordered lenses from the current set of open tiles: All, each open browser, profiles (when > 1),
    /// and Private (only when >= 1 private window exists).
    static func availableLenses(
        for items: [(bundleID: String?, profile: String?, isPrivate: Bool)],
        browserName: (String) -> String = { BrowserRegistry.shared.shortName($0) }
    ) -> [FilterLens] {
        var out: [FilterLens] = [.all]
        var browsers = Set<String>()
        var profiles = Set<String>()
        var hasPrivate = false
        for item in items {
            if let bid = item.bundleID {
                let host = BrowserRegistry.shared.hostBrowser(of: bid) ?? bid
                browsers.insert(host)
            }
            if item.isPrivate {
                hasPrivate = true
            } else if let p = item.profile, !p.isEmpty {
                profiles.insert(p)
            }
        }
        for bid in browsers.sorted(by: { browserName($0) < browserName($1) }) {
            out.append(.browser(bid))
        }
        if profiles.count > 1 {
            for p in profiles.sorted() { out.append(.profile(p)) }
        }
        if hasPrivate { out.append(.privateOnly) }
        return out
    }

    /// True when the Filter Lens Bar should hide temporarily (screenshot guard or its top anchor pill hidden)
    /// without discarding the active Overview filter state.
    static func shouldHideBarTemporarily(
        hideForShot: Bool, zenMode: Bool, toolbarPlace: String, anchorBarHidden: Bool
    ) -> Bool {
        if hideForShot { return true }
        if zenMode { return anchorBarHidden }
        return toolbarPlace != "Left" && anchorBarHidden
    }

    /// True when the active filter lens must dismiss and reset cleanly (Focus Mode, Split Focus, Page Full, or solid).
    static func shouldResetForMode(
        fullActive: Bool, immersed: Bool, splitActive: Bool, pageFullActive: Bool, solidMode: Bool
    ) -> Bool {
        fullActive || immersed || splitActive || pageFullActive || solidMode
    }
}

/// Candidate record for smart link deduplication against already-open tiles and tabs.
struct OpenTabCandidate: Equatable {
    let tileID: CGWindowID
    let tabIndex: Int
    let url: String
    let title: String

    init(tileID: CGWindowID, tabIndex: Int = -1, url: String, title: String = "") {
        self.tileID = tileID
        self.tabIndex = tabIndex
        self.url = url
        self.title = title
    }
}

enum SmartLinkOpening {
    /// Normalizes a URL string for duplicate detection: lowercases scheme & host, strips leading `www.`,
    /// removes fragment (`#...`), removes default ports (`:80` / `:443`), strips trailing slash on path,
    /// and optionally strips common tracking query parameters (`utm_*`, `fbclid`, `gclid`, `ref`).
    static func normalizeURLForDedup(_ url: URL, stripTracking: Bool = false) -> String? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = comps.scheme?.lowercased(),
            let rawHost = comps.host?.lowercased(),
            !rawHost.isEmpty
        else { return nil }
        comps.scheme = scheme
        comps.fragment = nil
        var host = rawHost
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        comps.host = host
        if (scheme == "http" && comps.port == 80) || (scheme == "https" && comps.port == 443) {
            comps.port = nil
        }
        while !comps.path.isEmpty && comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        if stripTracking, let items = comps.queryItems, !items.isEmpty {
            let kept = items.filter { item in
                let k = item.name.lowercased()
                return !k.hasPrefix("utm_") && k != "fbclid" && k != "gclid" && k != "ref"
            }
            comps.queryItems = kept.isEmpty ? nil : kept.sorted { $0.name < $1.name }
        }
        return comps.string
    }

    static func normalizeURLForDedup(_ raw: String, stripTracking: Bool = false) -> String? {
        guard let url = pageLink(raw) else { return nil }
        return normalizeURLForDedup(url, stripTracking: stripTracking)
    }

    /// Finds the first open tile/tab whose normalized URL matches `target`.
    static func findOpenTabMatch(for target: URL, in candidates: [OpenTabCandidate]) -> OpenTabCandidate? {
        guard let want = normalizeURLForDedup(target) else { return nil }
        return candidates.first { cand in
            normalizeURLForDedup(cand.url) == want
        }
    }
}

/// Shared NSMenuItem closure target box (used by FilterLens overflow menu and CrossBrowser switch submenu).
final class MenuActionBox: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}

/// Floating glass capsule (`28 pt` tall, radius `14`) anchored `6 pt` below the Top Command Pill (or top-center when Left).
/// Single-line always: collapses overflow lenses into `"More ▾"`. Uses `⌃⌥\` (never `⌃⌥/`).
final class FilterLensBar: NSView {
    static let barHeight: CGFloat = 28
    static let cornerRadius: CGFloat = 14
    static let chipHeight: CGFloat = 22
    static let chipGap: CGFloat = 4
    static let outerPad: CGFloat = 3

    var onSelect: ((FilterLens) -> Void)?
    var onClose: (() -> Void)?

    private var glassPanel: NSView
    private var glassContent: NSView
    private var chipButtons: [Press] = []
    private var moreBtn: Press?
    private let closeBtn = Press()
    private(set) var lenses: [FilterLens] = [.all]
    private(set) var activeLens: FilterLens = .all
    private(set) var overflowLenses: [FilterLens] = []

    #if HOOKS
        var testChipLabels: [String] { chipButtons.map(\.title) }
        var testHasMoreMenu: Bool { !overflowLenses.isEmpty }
        var testCloseButton: Press { closeBtn }
    #endif

    override init(frame: NSRect) {
        let g = glass(frame.size, radius: Self.cornerRadius)
        glassPanel = g.panel
        glassContent = g.content
        super.init(frame: frame)
        wantsLayer = true
        addSubview(glassPanel)

        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.symbolConfiguration = .init(pointSize: 9.5, weight: .semibold)
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.target = closeBtn
        closeBtn.action = #selector(Press.fire)
        closeBtn.dress("xmark", "Clear filter and close")
        closeBtn.setAccessibilityRole(.button)
        closeBtn.setAccessibilityLabel("Clear filter and close")
        closeBtn.act = { [weak self] in
            haptic(.change)
            self?.onClose?()
        }
        glassContent.addSubview(closeBtn)

        setAccessibilityElement(false)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Filter windows")
        paintTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    func setGlassActiveState(_ active: Bool) {
        setGlassActive(glassPanel, active)
    }

    func update(lenses: [FilterLens], active: FilterLens, maxWidth: CGFloat) {
        self.lenses = lenses.isEmpty ? [.all] : lenses
        self.activeLens = active
        rebuildChips(maxWidth: max(220, maxWidth))
        paintTheme()
    }

    private func chipWidth(for lens: FilterLens) -> CGFloat {
        let font = Tokens.font((12, .medium, 0))
        let textW = (lens.label as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let iconExtra: CGFloat = {
            switch lens {
            case .browser, .privateOnly: return 17
            default: return 0
            }
        }()
        return max(40, textW + iconExtra + 20)
    }

    private func rebuildChips(maxWidth: CGFloat) {
        chipButtons.forEach { $0.removeFromSuperview() }
        chipButtons.removeAll()
        moreBtn?.removeFromSuperview()
        moreBtn = nil
        overflowLenses.removeAll()

        let moreW: CGFloat = 68
        let closeW: CGFloat = 24
        let usableBudget = maxWidth - Self.outerPad * 2 - closeW - Self.chipGap

        var visible: [FilterLens] = []
        var usedW: CGFloat = 0
        for (idx, lens) in lenses.enumerated() {
            let w = chipWidth(for: lens)
            let gap = visible.isEmpty ? 0 : Self.chipGap
            let remaining = lenses.count - idx - 1
            let reserveMore = remaining > 0 ? (Self.chipGap + moreW) : 0
            if usedW + gap + w + reserveMore <= usableBudget || visible.isEmpty {
                visible.append(lens)
                usedW += gap + w
            } else {
                overflowLenses = Array(lenses[idx...])
                break
            }
        }

        var x = Self.outerPad
        let y = (Self.barHeight - Self.chipHeight) / 2
        for lens in visible {
            let w = chipWidth(for: lens)
            let b = Press(frame: NSRect(x: x, y: y, width: w, height: Self.chipHeight))
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = Self.chipHeight / 2
            b.layer?.cornerCurve = .continuous
            b.press = true
            b.title = lens.label
            b.font = Tokens.font((12, .medium, 0))
            b.target = b
            b.action = #selector(Press.fire)
            b.setAccessibilityRole(.radioButton)
            b.setAccessibilityLabel(lens.label)
            b.setAccessibilityValue(lens == activeLens ? 1 : 0)
            switch lens {
            case .privateOnly:
                b.image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: "Private")
                b.imagePosition = .imageLeading
                b.symbolConfiguration = .init(pointSize: 10.5, weight: .medium)
            case .browser(let bid):
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                    let ic = NSWorkspace.shared.icon(forFile: url.path)
                    let copy = ic.copy() as? NSImage ?? ic
                    copy.size = NSSize(width: 13, height: 13)
                    b.image = copy
                    b.imagePosition = .imageLeading
                }
            default:
                b.imagePosition = .noImage
            }
            b.act = { [weak self] in
                haptic(.change)
                self?.onSelect?(lens)
            }
            glassContent.addSubview(b)
            chipButtons.append(b)
            x += w + Self.chipGap
        }

        if !overflowLenses.isEmpty {
            let mb = Press(frame: NSRect(x: x, y: y, width: moreW, height: Self.chipHeight))
            mb.isBordered = false
            mb.wantsLayer = true
            mb.layer?.cornerRadius = Self.chipHeight / 2
            mb.layer?.cornerCurve = .continuous
            mb.press = true
            mb.title = "More ▾"
            mb.font = Tokens.font((12, .medium, 0))
            mb.target = mb
            mb.action = #selector(Press.fire)
            mb.setAccessibilityRole(.popUpButton)
            mb.setAccessibilityLabel("More filters")
            mb.act = { [weak self, weak mb] in
                guard let self, let mb else { return }
                self.showOverflowMenu(from: mb)
            }
            glassContent.addSubview(mb)
            moreBtn = mb
            x += moreW + Self.chipGap
        }

        closeBtn.frame = NSRect(x: x, y: y, width: closeW, height: closeW)
        let totalW = x + closeW + Self.outerPad
        frame.size = NSSize(width: totalW, height: Self.barHeight)
        glassPanel.frame = bounds
        glassContent.frame = bounds
    }

    private func showOverflowMenu(from anchor: NSView) {
        let menu = NSMenu(title: "More filters")
        menu.autoenablesItems = false
        for lens in overflowLenses {
            let item = NSMenuItem(title: lens.label, action: nil, keyEquivalent: "")
            item.state = lens == activeLens ? .on : .off
            let box = MenuActionBox { [weak self] in
                haptic(.change)
                self?.onSelect?(lens)
            }
            item.representedObject = box
            item.target = box
            item.action = #selector(MenuActionBox.run)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    func paintTheme() {
        let th = Settings.shared.theme
        let ink = th.ink
        machine(
            glassContent, th,
            system: {
                if #available(macOS 26.0, *) { return glassPanel is NSGlassEffectView }
                return false
            }())
        glassContent.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
        let accentCG = Tokens.accentFill(self)
        let onAccentCG = Tokens.onAccent(self)
        for (i, b) in chipButtons.enumerated() {
            let selected = i < lenses.count && lenses[i] == activeLens
            b.layer?.backgroundColor = selected ? accentCG : NSColor.clear.cgColor
            b.layer?.borderWidth = (highContrast && !selected) ? 1 : 0
            b.layer?.borderColor = ink.withAlphaComponent(0.45).cgColor
            let textColor =
                selected ? NSColor(cgColor: onAccentCG) ?? .white : ink.withAlphaComponent(Tokens.inkSecondary)
            b.attributedTitle = NSAttributedString(
                string: b.title,
                attributes: [.font: Tokens.font((12, .medium, 0)), .foregroundColor: textColor])
            b.contentTintColor = textColor
            b.hoverInk = selected ? nil : ink
            b.setAccessibilityValue(selected ? 1 : 0)
        }
        if let mb = moreBtn {
            let selectedOverflow = overflowLenses.contains(activeLens)
            mb.layer?.backgroundColor = selectedOverflow ? accentCG : NSColor.clear.cgColor
            let textColor =
                selectedOverflow ? NSColor(cgColor: onAccentCG) ?? .white : ink.withAlphaComponent(Tokens.inkSecondary)
            mb.attributedTitle = NSAttributedString(
                string: mb.title,
                attributes: [.font: Tokens.font((12, .medium, 0)), .foregroundColor: textColor])
            mb.hoverInk = selectedOverflow ? nil : ink
        }
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
    }

    override func keyDown(with e: NSEvent) {
        switch Int(e.keyCode) {
        case kVK_LeftArrow:
            cycle(by: -1)
        case kVK_RightArrow:
            cycle(by: 1)
        case kVK_Escape:
            onClose?()
        default:
            super.keyDown(with: e)
        }
    }

    func cycle(by delta: Int) {
        guard !lenses.isEmpty else { return }
        let idx = lenses.firstIndex(of: activeLens) ?? 0
        let next = (idx + delta + lenses.count) % lenses.count
        haptic(.change)
        onSelect?(lenses[next])
    }
}

private final class FilterLensStoreEntry {
    weak var owner: CanvasView?
    var lens: FilterLens = .all
    var bar: FilterLensBar?
    init(owner: CanvasView) { self.owner = owner }
}

private var filterLensStore: [ObjectIdentifier: FilterLensStoreEntry] = [:]

private func lensStore(for view: CanvasView) -> FilterLensStoreEntry {
    let key = ObjectIdentifier(view)
    if let hit = filterLensStore[key], hit.owner === view { return hit }
    filterLensStore = filterLensStore.filter { $0.value.owner != nil }
    let fresh = FilterLensStoreEntry(owner: view)
    filterLensStore[key] = fresh
    return fresh
}

extension CanvasView {
    /// Currently active canvas filter lens (`.all` = no dimming).
    var activeFilterLens: FilterLens {
        lensStore(for: self).lens
    }

    /// Floating filter lens bar while visible.
    var filterLensBar: FilterLensBar? {
        lensStore(for: self).bar
    }

    /// Returns true when `tile` is dimmed by the active filter lens.
    func isTileDimmedByLens(_ tile: Tile) -> Bool {
        let lens = activeFilterLens
        return lens != .all && !lens.matches(tile)
    }

    /// Shows or hides the Filter Lens Bar (`⌃⌥\`, **never** `⌃⌥/` which belongs to `ShortcutSheet`).
    func toggleFilterLensBar() {
        if lensStore(for: self).bar != nil {
            hideFilterLensBar(reset: true)
        } else {
            showFilterLensBar()
        }
    }

    func showFilterLensBar() {
        guard
            !FilterLens.shouldResetForMode(
                fullActive: full != nil, immersed: immersed, splitActive: splitPair != nil,
                pageFullActive: page != nil, solidMode: bg.isHidden)
        else {
            hideFilterLensBar(reset: true, animated: false)
            return
        }
        if inside != nil { leaveTile(why: "filterLens") }
        endRename(commit: true)
        closeNewWindowPopover(animated: false)
        closeTabDrawer(animated: false, restoreFocus: false)
        dismissQuickPeek(animated: false)
        dismissWipeCompare()
        if isCutoutCropActive { cancelCutoutCrop() }
        let store = lensStore(for: self)
        let items = tiles.values.filter { !$0.closing }.map {
            (bundleID: $0.app?.bundleIdentifier, profile: $0.profile, isPrivate: $0.incognito)
        }
        let lenses = FilterLens.availableLenses(for: items)
        if store.lens != .all && !lenses.contains(store.lens) {
            store.lens = .all
        }
        let bar: FilterLensBar
        if let existing = store.bar {
            bar = existing
        } else {
            bar = FilterLensBar(frame: NSRect(x: 0, y: 0, width: 220, height: FilterLensBar.barHeight))
            bar.onSelect = { [weak self] lens in
                self?.setFilterLens(lens, announce: true)
            }
            bar.onClose = { [weak self] in
                self?.hideFilterLensBar(reset: true)
            }
            addSubview(bar)
            store.bar = bar
        }
        bar.update(lenses: lenses, active: store.lens, maxWidth: max(220, bounds.width - 32))
        layoutFilterLensBar()
        guard !bar.isHidden else { return }
        bar.alphaValue = 0
        bar.setGlassActiveState(true)
        if !calm, let l = bar.layer {
            let s = CABasicAnimation(keyPath: "transform")
            s.fromValue = NSValue(caTransform3D: scaled(l, 0.96))
            s.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            s.duration = Tokens.time(0.12)
            s.timingFunction = easeOut
            l.add(s, forKey: "lensIn")
        }
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.time(0.12)
            $0.timingFunction = easeOut
            bar.animator().alphaValue = 1
        }
        window?.makeFirstResponder(bar)
        announceCurrentLens()
    }

    func hideFilterLensBar(reset: Bool = true, animated: Bool = true) {
        let store = lensStore(for: self)
        let bar = store.bar
        store.bar = nil
        if reset {
            store.lens = .all
            applyLensOpacity(.all)
        }
        guard let bar else { return }
        bar.setGlassActiveState(false)
        if modal == nil, newWindowPopover == nil, window?.firstResponder === bar {
            window?.makeFirstResponder(self)
        }
        guard animated, !calm else {
            bar.removeFromSuperview()
            return
        }
        if let l = bar.layer {
            let s = CABasicAnimation(keyPath: "transform")
            s.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            s.toValue = NSValue(caTransform3D: scaled(l, 0.96))
            s.duration = Tokens.panelClose
            s.timingFunction = easeOut
            s.fillMode = .forwards
            s.isRemovedOnCompletion = false
            l.add(s, forKey: "lensOut")
        }
        NSAnimationContext.runAnimationGroup({
            $0.duration = Tokens.panelClose
            $0.timingFunction = easeOut
            bar.animator().alphaValue = 0
        }) {
            bar.removeFromSuperview()
        }
    }

    func layoutFilterLensBar() {
        let store = lensStore(for: self)
        if FilterLens.shouldResetForMode(
            fullActive: full != nil, immersed: immersed, splitActive: splitPair != nil,
            pageFullActive: page != nil, solidMode: bg.isHidden)
        {
            if store.bar != nil || store.lens != .all {
                hideFilterLensBar(reset: true, animated: false)
            }
            return
        }
        // Reset cleanly if the user zoomed directly onto a dimmed tile via Switcher/hotkey/minimap.
        let targetCam = fly?.to ?? cam
        if store.lens != .all,
            let focusedTile = focus, !focusedTile.closing, isTileDimmedByLens(focusedTile),
            targetCam.near(tileView(focusedTile))
        {
            hideFilterLensBar(reset: true, animated: false)
            return
        }
        guard let bar = store.bar else { return }
        if isFocusedOrSingleTileView(camera: targetCam, includeZen: false) {
            bar.isHidden = true
            bar.alphaValue = 0
            bar.setGlassActiveState(false)
            return
        }
        if bar.isHidden {
            bar.isHidden = false
            bar.alphaValue = 1
        }
        let items = tiles.values.filter { !$0.closing }.map {
            (bundleID: $0.app?.bundleIdentifier, profile: $0.profile, isPrivate: $0.incognito)
        }
        let lenses = FilterLens.availableLenses(for: items)
        if store.lens != .all && !lenses.contains(store.lens) {
            store.lens = .all
            applyLensOpacity(.all)
        }
        if lenses != bar.lenses || store.lens != bar.activeLens {
            bar.update(lenses: lenses, active: store.lens, maxWidth: max(220, bounds.width - 32))
        }
        let place = Settings.shared.string(.toolbarPlace)
        let anchorBar: NSView? = zenMode ? zenPill : (place == "Left" ? nil : toolbar)
        let anchorHidden =
            (anchorBar === toolbar && toolbarDeferred)
            || ((anchorBar === toolbar || anchorBar === zenPill) && lastZoomHidToolbar && !barsNear)
            || (anchorBar.map { $0.isHidden || $0.alphaValue < 0.05 } ?? zenMode)
        let hideForShot = shotCornerActive || CACurrentMediaTime() < shotGuardUntil || shotKeysDown()
        let shouldHide = FilterLens.shouldHideBarTemporarily(
            hideForShot: hideForShot, zenMode: zenMode, toolbarPlace: place, anchorBarHidden: anchorHidden)
        if shouldHide {
            bar.isHidden = true
            bar.alphaValue = 0
            bar.setGlassActiveState(false)
            return
        }
        bar.isHidden = false
        bar.alphaValue = 1
        bar.setGlassActiveState(!outOfSight)
        let rawX = ((bounds.width - bar.frame.width) / 2).rounded()
        let maxX = max(16, bounds.width - bar.frame.width - 16)
        let y: CGFloat
        if zenMode, let zp = zenPill {
            y = zp.frame.minY - 6 - bar.frame.height
        } else if place == "Left" {
            y = bounds.height - topSafeInset() - bar.frame.height
        } else if let tb = toolbar {
            y = tb.frame.minY - 6 - bar.frame.height
        } else {
            y = bounds.height - topSafeInset() - 34 - 6 - bar.frame.height
        }
        bar.frame.origin = NSPoint(x: min(max(16, rawX), maxX), y: max(16, y))
    }

    private func applyLensOpacity(_ lens: FilterLens) {
        let dur = Tokens.time(0.14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in tiles.values where !t.closing {
            // Never unhide buried stack cards or split strips while dimming/restoring lenses.
            if isHiddenCard(t) { continue }
            let match = lens.matches(t)
            let target = FilterLens.dimOpacity(matches: match, highContrast: highContrast)
            var layersToDim: [CALayer] = [t.layer, t.shadow]
            if !inSplit(t) { layersToDim.append(t.strip) }
            for l in layersToDim {
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = l.presentation()?.opacity ?? l.opacity
                anim.toValue = target
                anim.duration = dur
                anim.timingFunction = easeOut
                l.add(anim, forKey: "lensDim")
                l.opacity = target
            }
        }
        CATransaction.commit()
        applyZoneLensOpacity(lens)
    }

    /// Applies `lens` via pure GPU-composited `CALayer.opacity` mutation on existing tiles (0 blur, 0 streams, 0 timers).
    func setFilterLens(_ lens: FilterLens, announce: Bool = true) {
        let store = lensStore(for: self)
        store.lens = lens
        applyLensOpacity(lens)
        if let bar = store.bar {
            let items = tiles.values.filter { !$0.closing }.map {
                (bundleID: $0.app?.bundleIdentifier, profile: $0.profile, isPrivate: $0.incognito)
            }
            bar.update(
                lenses: FilterLens.availableLenses(for: items), active: lens,
                maxWidth: max(220, bounds.width - 32))
            layoutFilterLensBar()
        }
        if announce { announceCurrentLens() }
    }

    private func announceCurrentLens() {
        let lens = activeFilterLens
        let count = tiles.values.filter { !$0.closing && lens.matches($0) }.count
        let noun = count == 1 ? "window" : "windows"
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [
                .announcement: "Showing \(lens.label), \(count) \(noun)",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }

    /// Clicking a dimmed tile clears the active filter lens and jumps to that tile (zero trap).
    @discardableResult
    func handleDimmedTileClick(_ tile: Tile) -> Bool {
        guard isTileDimmedByLens(tile) else { return false }
        setFilterLens(.all, announce: true)
        jump(to: tile)
        return true
    }

    /// Routes `←`, `→`, and `Esc` while the filter lens bar is open.
    func handleFilterLensKey(_ event: NSEvent) -> Bool {
        guard let bar = lensStore(for: self).bar else { return false }
        switch Int(event.keyCode) {
        case kVK_LeftArrow:
            bar.cycle(by: -1)
            return true
        case kVK_RightArrow:
            bar.cycle(by: 1)
            return true
        case kVK_Escape:
            hideFilterLensBar(reset: true)
            return true
        default:
            return false
        }
    }

    /// Smart Link Opening: checks open tiles/tabs (normalized URL ignoring trailing slash & fragment) and
    /// jumps straight to the matching tile/tab instead of opening a duplicate window.
    @discardableResult
    func openOrFocusURL(
        _ url: URL, candidates: [OpenTabCandidate]? = nil, onOpenNew: ((URL) -> Void)? = nil
    ) -> OpenTabCandidate? {
        let list: [OpenTabCandidate]
        if let candidates {
            list = candidates
        } else {
            var collected: [OpenTabCandidate] = []
            for t in ordered where !t.closing && !isConcealed(t) {
                let bridge = BrowserRegistry.shared.bridgeTabs(
                    forWindowID: t.id, title: t.tabTitle ?? "", bundleID: t.app?.bundleIdentifier)
                for tab in bridge where !tab.url.isEmpty {
                    collected.append(
                        OpenTabCandidate(tileID: t.id, tabIndex: tab.index, url: tab.url, title: tab.title))
                }
            }
            list = collected
        }
        if let hit = SmartLinkOpening.findOpenTabMatch(for: url, in: list), let tile = tiles[hit.tileID] {
            if isTileDimmedByLens(tile) { setFilterLens(.all, announce: false) }
            if hit.tabIndex >= 0, let pid = tile.pid {
                let tab = BrowserTab(
                    id: "dedup:\(hit.tileID):\(hit.tabIndex)", windowID: hit.tileID, index: hit.tabIndex,
                    title: hit.title, url: hit.url, active: true)
                let ax = tile.ax
                let bid = tile.app?.bundleIdentifier
                axQueue.async {
                    _ = BrowserRegistry.shared.activateTab(tab, ax: ax, pid: pid, bundleID: bid)
                }
            }
            jump(to: tile)
            return hit
        }
        if let onOpenNew {
            onOpenNew(url)
        } else {
            NSWorkspace.shared.open(url)
        }
        return nil
    }
}
