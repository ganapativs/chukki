// NewWindowPopover: Apple-design floating glass launcher for opening a window in any enabled browser (Chrome,
// Safari, Safari TP, Firefox, Brave, Edge, Dia), any discovered profile, Normal or Private/Incognito/InPrivate,
// or any installed Chromium web app. Pure model (`NewWindowLauncherModel`) is unit-testable off-screen.
import AppKit
import Carbon.HIToolbox

enum NewWindowTarget: Equatable {
    case browser(bundleID: String, profile: String?, incognito: Bool)
    case webApp(url: URL, bundleID: String?)
}

struct NewWindowEntry: Equatable {
    let id: String
    let title: String
    let subtitle: String
    let browserID: String?
    let browserShortName: String
    let profile: String?
    let incognito: Bool
    let privateLabel: String
    let target: NewWindowTarget
    let isOpenOnCanvas: Bool
    let searchText: String
}

/// Pure, testable state & filtering model for the `+` New Window Launcher.
struct NewWindowLauncherModel {
    let browsers: [BrowserDescriptor]
    let profiles: [String: [String]]
    let webApps: [URL]
    let openWebAppBundleIDs: Set<String>
    var selectedBrowserID: String
    var query: String

    var selectedBrowser: BrowserDescriptor? {
        browsers.first(where: { $0.bundleID == selectedBrowserID }) ?? browsers.first
    }

    /// Profile rows (for multi-profile browsers, with a trailing Private pill) or explicit Normal + Private rows.
    func selectedBrowserEntries() -> [NewWindowEntry] {
        guard let b = selectedBrowser else { return [] }
        let profs = (profiles[b.bundleID] ?? []).filter { !$0.isEmpty }
        if profs.count > 1 {
            return profs.map { name in
                NewWindowEntry(
                    id: "\(b.bundleID):\(name)",
                    title: name,
                    subtitle: b.fullName,
                    browserID: b.bundleID,
                    browserShortName: b.shortName,
                    profile: name,
                    incognito: false,
                    privateLabel: b.privateLabel,
                    target: .browser(bundleID: b.bundleID, profile: name, incognito: false),
                    isOpenOnCanvas: false,
                    searchText: "\(b.fullName) \(b.shortName) \(name) normal")
            }
        }
        let singleProfile = profs.first
        let primaryLabel = singleProfile ?? "New Window"
        let normalEntry = NewWindowEntry(
            id: "\(b.bundleID):normal",
            title: primaryLabel,
            subtitle: b.isRunning ? "Running" : "Launch \(b.shortName)",
            browserID: b.bundleID,
            browserShortName: b.shortName,
            profile: singleProfile,
            incognito: false,
            privateLabel: b.privateLabel,
            target: .browser(bundleID: b.bundleID, profile: singleProfile, incognito: false),
            isOpenOnCanvas: false,
            searchText: "\(b.fullName) \(b.shortName) normal window \(singleProfile ?? "")")
        let privEntry = NewWindowEntry(
            id: "\(b.bundleID):private",
            title: "New \(b.privateLabel) Window",
            subtitle: singleProfile ?? (b.isRunning ? "No history or cookies kept" : "Launch in \(b.privateLabel)"),
            browserID: b.bundleID,
            browserShortName: b.shortName,
            profile: singleProfile,
            incognito: true,
            privateLabel: b.privateLabel,
            target: .browser(bundleID: b.bundleID, profile: singleProfile, incognito: true),
            isOpenOnCanvas: false,
            searchText: "\(b.fullName) \(b.shortName) \(b.privateLabel) incognito private \(singleProfile ?? "")")
        return [normalEntry, privEntry]
    }

    /// Compact web-app chips shown below profiles when a Chromium browser is selected.
    func webAppEntries() -> [NewWindowEntry] {
        guard selectedBrowser?.engine == .chromium else { return [] }
        return webApps.map { url in
            let name = url.deletingPathExtension().lastPathComponent
            let bid = Bundle(url: url)?.bundleIdentifier
            let isOpen = bid.map(openWebAppBundleIDs.contains) ?? false
            return NewWindowEntry(
                id: "app:\(url.path)",
                title: name,
                subtitle: isOpen ? "Open on canvas" : "Web App",
                browserID: nil,
                browserShortName: "App",
                profile: nil,
                incognito: false,
                privateLabel: "Private",
                target: .webApp(url: url, bundleID: bid),
                isOpenOnCanvas: isOpen,
                searchText: "\(name) web app")
        }
    }

    /// Unified search across ALL enabled browsers, profiles, Normal/Private modes, and Web Apps.
    func searchResults() -> [NewWindowEntry] {
        searchResultsWithOverflow().entries
    }

    func searchResultsWithOverflow() -> (entries: [NewWindowEntry], overflow: Int) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return (selectedBrowserEntries(), 0) }
        var pool: [NewWindowEntry] = []
        let wantsPriv =
            q.localizedCaseInsensitiveContains("incog")
            || q.localizedCaseInsensitiveContains("priv")
            || q.localizedCaseInsensitiveContains("inpriv")
        for b in browsers {
            let profs = (profiles[b.bundleID] ?? []).filter { !$0.isEmpty }
            if profs.count > 1 {
                for p in profs {
                    pool.append(
                        NewWindowEntry(
                            id: "s:\(b.bundleID):\(p):\(wantsPriv)",
                            title: p,
                            subtitle: "\(b.fullName) \u{00B7} \(wantsPriv ? b.privateLabel : "Normal")",
                            browserID: b.bundleID,
                            browserShortName: b.shortName,
                            profile: p,
                            incognito: wantsPriv,
                            privateLabel: b.privateLabel,
                            target: .browser(bundleID: b.bundleID, profile: p, incognito: wantsPriv),
                            isOpenOnCanvas: false,
                            searchText: "\(b.fullName) \(b.shortName) \(p) \(b.privateLabel) incognito private"))
                }
            } else {
                let single = profs.first
                pool.append(
                    NewWindowEntry(
                        id: "s:\(b.bundleID):n",
                        title: b.fullName,
                        subtitle: single.map { "\($0) \u{00B7} Normal" } ?? "Normal window",
                        browserID: b.bundleID,
                        browserShortName: b.shortName,
                        profile: single,
                        incognito: false,
                        privateLabel: b.privateLabel,
                        target: .browser(bundleID: b.bundleID, profile: single, incognito: false),
                        isOpenOnCanvas: false,
                        searchText: "\(b.fullName) \(b.shortName) normal window \(single ?? "")"))
                pool.append(
                    NewWindowEntry(
                        id: "s:\(b.bundleID):p",
                        title: "\(b.shortName) \(b.privateLabel)",
                        subtitle: single.map { "\($0) \u{00B7} \(b.fullName)" } ?? b.fullName,
                        browserID: b.bundleID,
                        browserShortName: b.shortName,
                        profile: single,
                        incognito: true,
                        privateLabel: b.privateLabel,
                        target: .browser(bundleID: b.bundleID, profile: single, incognito: true),
                        isOpenOnCanvas: false,
                        searchText: "\(b.fullName) \(b.shortName) \(b.privateLabel) incognito private \(single ?? "")"))
            }
        }
        for url in webApps {
            let name = url.deletingPathExtension().lastPathComponent
            let bid = Bundle(url: url)?.bundleIdentifier
            let isOpen = bid.map(openWebAppBundleIDs.contains) ?? false
            pool.append(
                NewWindowEntry(
                    id: "s:app:\(url.path)",
                    title: name,
                    subtitle: isOpen ? "Web App \u{00B7} Open" : "Web App",
                    browserID: nil,
                    browserShortName: "App",
                    profile: nil,
                    incognito: false,
                    privateLabel: "Private",
                    target: .webApp(url: url, bundleID: bid),
                    isOpenOnCanvas: isOpen,
                    searchText: "\(name) app"))
        }
        let order = switcherOrder(pool.map { ($0.searchText, $0.isOpenOnCanvas ? 2.0 : 1.0) }, q)
        let capped = order.prefix(8).map { pool[$0] }
        return (capped, max(0, order.count - capped.count))
    }
}

/// Interactive row/chip button inside `NewWindowPopoverView` with instant press scale and hover wash.
private final class LauncherHitView: NSView {
    var onClick: ((NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var hoverFill: CGColor?
    var restingFill: CGColor?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }
    override func mouseEntered(with e: NSEvent) {
        if let hoverFill {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Tokens.hoverIn)
            layer?.backgroundColor = hoverFill
            CATransaction.commit()
        }
        onHoverChange?(true)
    }
    override func mouseExited(with e: NSEvent) {
        if let l = layer {
            l.removeAnimation(forKey: "press")
            l.opacity = 1
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.hoverOut)
        layer?.backgroundColor = restingFill
        CATransaction.commit()
        onHoverChange?(false)
    }
    override func mouseDown(with e: NSEvent) {
        guard let l = layer else { return }
        if calm {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            l.opacity = 0.6
            CATransaction.commit()
            return
        }
        let down = scaled(l, 0.97)
        let s = CABasicAnimation(keyPath: "transform")
        s.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? CATransform3DIdentity)
        s.toValue = NSValue(caTransform3D: down)
        s.duration = Tokens.press
        s.timingFunction = easeOut
        s.fillMode = .forwards
        s.isRemovedOnCompletion = false
        l.add(s, forKey: "press")
    }
    override func mouseUp(with e: NSEvent) {
        if let l = layer {
            if calm {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                l.opacity = 1
                CATransaction.commit()
            } else {
                let fromT = l.presentation()?.transform ?? scaled(l, 0.97)
                let b = Tokens.spring("transform", Tokens.pressBack)
                b.fromValue = NSValue(caTransform3D: fromT)
                b.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                l.add(b, forKey: "press")
            }
        }
        let p = convert(e.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        if e.clickCount == 2, let dbl = onDoubleClick {
            haptic(.press)
            dbl()
        } else {
            haptic(.press)
            onClick?(e.modifierFlags)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, let l = layer {
            l.removeAnimation(forKey: "press")
            l.opacity = 1
        }
    }
    override func accessibilityPerformPress() -> Bool {
        onClick?([])
        return true
    }
}

/// Floating glass New Window Launcher anchored to the `+` button (or double-click point).
final class NewWindowPopoverView: NSView, NSTextFieldDelegate {
    static let popoverWidth: CGFloat = 408
    static let maxHeight: CGFloat = 580
    static let lastBrowserKey = "lastNewWindowBrowser"
    static let lastBrowserProfileKey = "lastNewWindowProfile"

    static var lastBrowserBundleID: String? {
        let s = UserDefaults.standard.string(forKey: lastBrowserKey)
        return s?.isEmpty == false ? s : nil
    }
    static var lastBrowserProfile: String? {
        let s = UserDefaults.standard.string(forKey: lastBrowserProfileKey)
        return s?.isEmpty == false ? s : nil
    }

    /// Remembers the user's most recently focused or opened enabled browser (and optional non-empty profile).
    /// Clears the stored profile when switching browsers so a Chrome profile name is never passed to Safari or Firefox.
    static func rememberBrowser(
        bundleID: String?, profile: String?, defaults: UserDefaults = .standard
    ) {
        guard let raw = bundleID, !raw.isEmpty else { return }
        let host = BrowserRegistry.shared.hostBrowser(of: raw) ?? raw
        guard BrowserRegistry.shared.anyAdapter(for: host) != nil else { return }
        let prev = defaults.string(forKey: lastBrowserKey)
        if prev != host { defaults.set(host, forKey: lastBrowserKey) }
        if let profile, !profile.isEmpty {
            if defaults.string(forKey: lastBrowserProfileKey) != profile {
                defaults.set(profile, forKey: lastBrowserProfileKey)
            }
        } else if prev != host, defaults.object(forKey: lastBrowserProfileKey) != nil {
            defaults.removeObject(forKey: lastBrowserProfileKey)
        }
    }

    /// Pure browser resolver across all enabled browsers (Chrome, Safari, Firefox, Brave, Edge, Arc, Dia).
    static func resolveNewWindowTarget(
        browsers: [BrowserDescriptor],
        savedBrowserID: String? = lastBrowserBundleID,
        savedProfile: String? = lastBrowserProfile,
        focusBrowserID: String? = nil,
        focusProfile: String? = nil,
        fixedProfile: String = ""
    ) -> (bundleID: String, profile: String?)? {
        guard !browsers.isEmpty else { return nil }
        let focusHost = focusBrowserID.flatMap { BrowserRegistry.shared.hostBrowser(of: $0) ?? $0 }
        let savedHost = savedBrowserID.flatMap { BrowserRegistry.shared.hostBrowser(of: $0) ?? $0 }
        let chosen: BrowserDescriptor =
            browsers.first(where: { $0.bundleID == savedHost })
            ?? browsers.first(where: { $0.bundleID == focusHost })
            ?? browsers[0]
        if !fixedProfile.isEmpty, chosen.bundleID == chromeID {
            return (chosen.bundleID, fixedProfile)
        }
        if chosen.bundleID == savedHost, let savedProfile, !savedProfile.isEmpty {
            return (chosen.bundleID, savedProfile)
        }
        if chosen.bundleID == focusHost, let focusProfile, !focusProfile.isEmpty {
            return (chosen.bundleID, focusProfile)
        }
        return (chosen.bundleID, nil)
    }

    static func resolvedBrowserID(
        browsers: [BrowserDescriptor],
        focusBrowserID: String? = nil
    ) -> String? {
        resolveNewWindowTarget(
            browsers: browsers,
            savedBrowserID: lastBrowserBundleID,
            savedProfile: lastBrowserProfile,
            focusBrowserID: focusBrowserID
        )?.bundleID
    }

    private static let sharedIconCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 128
        return c
    }()
    private static var resolvedSymlinkCache: [String: String] = [:]

    private final class DockTileSlot {
        let view = LauncherHitView()
        let iconView = NSImageView()
        let nameLabel: NSTextField
        let dot = NSView()
        init(ink: NSColor) {
            view.wantsLayer = true
            view.layer!.cornerRadius = 11
            view.layer!.cornerCurve = .continuous
            iconView.imageScaling = .scaleProportionallyUpOrDown
            view.addSubview(iconView)
            nameLabel = textLabel("", (9.5, .medium, 0), ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
            nameLabel.lineBreakMode = .byTruncatingTail
            view.addSubview(nameLabel)
            dot.wantsLayer = true
            dot.layer!.cornerRadius = 2
            dot.layer!.backgroundColor =
                (Tokens.tileColour(named: "Green") ?? hex(0x2CC76F)).withAlphaComponent(0.9).cgColor
            view.addSubview(dot)
        }
    }

    private final class EntryRowSlot {
        let row = LauncherHitView()
        let appIconView = NSImageView()
        let badge = NSView()
        let badgeIcon = NSImageView()
        let badgeMono: NSTextField
        let titleLabel: NSTextField
        let subLabel: NSTextField
        let altButton = LauncherHitView()
        let altLabel: NSTextField
        let tagView = NSView()
        let tagLabel: NSTextField
        var entryIndex = -1
        var entryIncognito = false
        var hasAltButton = false

        init(ink: NSColor) {
            row.wantsLayer = true
            row.layer!.cornerRadius = 9
            row.layer!.cornerCurve = .continuous
            row.addSubview(appIconView)

            badge.wantsLayer = true
            badge.layer!.cornerRadius = 12
            badgeIcon.imageScaling = .scaleNone
            badgeIcon.imageAlignment = .alignCenter
            badge.addSubview(badgeIcon)
            badgeMono = textLabel(
                "", (10.5, .semibold, 0), ink.withAlphaComponent(Tokens.inkPrimary), align: .center)
            badgeMono.frame = NSRect(x: 0, y: 5, width: 24, height: 14)
            badge.addSubview(badgeMono)
            row.addSubview(badge)

            titleLabel = textLabel("", (13, .medium, 0), ink.withAlphaComponent(Tokens.inkPrimary))
            titleLabel.lineBreakMode = .byTruncatingTail
            row.addSubview(titleLabel)

            subLabel = textLabel("", (10.5, .regular, 0), ink.withAlphaComponent(Tokens.inkTertiary))
            subLabel.lineBreakMode = .byTruncatingTail
            row.addSubview(subLabel)

            altButton.wantsLayer = true
            altButton.layer!.cornerRadius = 10
            altButton.layer!.borderWidth = Tokens.hairline
            altLabel = textLabel("", (10, .medium, 0), ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
            altButton.addSubview(altLabel)
            row.addSubview(altButton)

            tagView.wantsLayer = true
            tagView.layer!.cornerRadius = 6
            tagLabel = textLabel("", (9.5, .semibold, 0), ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
            tagView.addSubview(tagLabel)
            row.addSubview(tagView)
        }
    }

    private final class WebChipSlot {
        let view = LauncherHitView()
        let iconView = NSImageView(frame: NSRect(x: 7, y: 5, width: 16, height: 16))
        let label: NSTextField
        let dot = NSView()
        init(ink: NSColor) {
            view.wantsLayer = true
            view.layer!.cornerRadius = 8
            view.layer!.cornerCurve = .continuous
            view.addSubview(iconView)
            label = textLabel("", (11.5, .medium, 0), ink.withAlphaComponent(Tokens.inkPrimary))
            label.lineBreakMode = .byTruncatingTail
            view.addSubview(label)
            dot.wantsLayer = true
            dot.layer!.cornerRadius = 2.5
            dot.layer!.backgroundColor =
                (Tokens.tileColour(named: "Green") ?? hex(0x2CC76F)).withAlphaComponent(0.9).cgColor
            view.addSubview(dot)
        }
    }

    private let ink: NSColor
    private let light: Bool
    private let privateAccent: NSColor
    private var model: NewWindowLauncherModel
    private var pickIndex = 0
    private var visibleTop = 0
    private var visibleMaxRows = 5
    private var visibleEntries: [NewWindowEntry] = []
    private var glassPanel: NSView!
    private let searchField = NSTextField()
    let closeBtn = Press()
    private let bodyContainer = NSView()
    private let opensDown: Bool
    private let anchorPoint: CGPoint
    private let lensIcon = NSImageView()
    private let topDivider = NSView()
    private let dockDivider = NSView()
    private let sectionHead: NSTextField
    private let statusLabel: NSTextField
    private let statusDot = NSView()
    private let emptyLabel: NSTextField
    private let overflowLabel: NSTextField
    private let chipsDivider = NSView()
    private let chipsHead: NSTextField
    private let footerDivider = NSView()
    private let footerHint: NSTextField
    private var dockSlots: [DockTileSlot] = []
    private var rowSlots: [EntryRowSlot] = []
    private var chipSlots: [WebChipSlot] = []
    var onPick: ((NewWindowTarget) -> Void)?
    var onDismiss: (() -> Void)?

    var selectedBrowserID: String { model.selectedBrowserID }

    init(
        model: NewWindowLauncherModel, ink: NSColor, light: Bool,
        anchor: CGPoint, opensDown: Bool
    ) {
        self.model = model
        self.ink = ink
        self.light = light
        self.privateAccent = light ? hex(0x4537B8) : hex(0x9A8FFF)
        self.anchorPoint = anchor
        self.opensDown = opensDown
        self.sectionHead = textLabel("", Tokens.sheetHead, ink.withAlphaComponent(Tokens.inkSecondary))
        self.statusLabel = textLabel("", (10, .medium, 0), ink.withAlphaComponent(Tokens.inkSecondary), align: .right)
        self.emptyLabel = textLabel("", Tokens.body, ink.withAlphaComponent(Tokens.inkTertiary), align: .center)
        self.overflowLabel = textLabel(
            "", (10.5, .medium, 0), ink.withAlphaComponent(Tokens.inkTertiary), align: .center)
        self.chipsHead = textLabel("Web Apps", Tokens.sheetHead, ink.withAlphaComponent(Tokens.inkSecondary))
        self.footerHint = textLabel("", (10, .medium, 0.1), ink.withAlphaComponent(Tokens.inkTertiary), align: .center)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 320))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.popover)
        setAccessibilityLabel("New Window")
        configureShell()
        rebuildBody()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func appIcon(for url: URL, size: CGFloat) -> NSImage {
        // Resolve macOS cryptex symlinks once per path (e.g. /Applications/Safari.app) so Safari renders without an alias arrow.
        let rawPath = url.path
        let resolvedPath: String
        if let hit = Self.resolvedSymlinkCache[rawPath] {
            resolvedPath = hit
        } else {
            let r = url.resolvingSymlinksInPath().path
            Self.resolvedSymlinkCache[rawPath] = r
            resolvedPath = r
        }
        let key = "\(resolvedPath)#\(Int(size))" as NSString
        if let hit = Self.sharedIconCache.object(forKey: key) { return hit }
        let src = NSWorkspace.shared.icon(forFile: resolvedPath)
        let target = NSSize(width: size, height: size)
        let px = Int(size * 2)
        // Bake synchronously into a concrete @2x bitmap so first-frame off-screen renders never draw blank icons.
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        {
            rep.size = target
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            src.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            let baked = NSImage(size: target)
            baked.addRepresentation(rep)
            Self.sharedIconCache.setObject(baked, forKey: key)
            return baked
        }
        let img = src.copy() as? NSImage ?? src
        img.size = target
        Self.sharedIconCache.setObject(img, forKey: key)
        return img
    }

    private func configureShell() {
        let (panel, content) = glass(bounds.size, radius: Tokens.Radius.switcher)
        panel.frame = bounds
        panel.autoresizingMask = [.width, .height]
        content.autoresizingMask = [.width, .height]
        addSubview(panel)
        glassPanel = panel

        configureCenteredInput(
            searchField, font: Tokens.font((13.5, .regular, 0)),
            textColor: ink.withAlphaComponent(Tokens.inkPrimary),
            placeholder: "Browser, profile, or app\u{2026}",
            placeholderColor: ink.withAlphaComponent(Tokens.inkTertiary))
        searchField.delegate = self
        searchField.setAccessibilityLabel("Filter browsers, profiles, and apps")
        content.addSubview(bodyContainer)
        content.addSubview(searchField)  // over the body, which fills the panel and would take its clicks

        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        closeBtn.dress("xmark", "Close new window launcher")
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.layer!.cornerRadius = 6
        closeBtn.layer!.cornerCurve = .continuous
        closeBtn.toolTip = "Close (Esc)"
        closeBtn.setAccessibilityLabel("Close new window launcher")
        closeBtn.target = closeBtn
        closeBtn.action = #selector(Press.fire)
        closeBtn.act = { [weak self] in self?.onDismiss?() }
        content.addSubview(closeBtn)

        lensIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        lensIcon.imageScaling = .scaleNone
        lensIcon.imageAlignment = .alignCenter
        lensIcon.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        bodyContainer.addSubview(lensIcon)

        let divColor = ink.withAlphaComponent(highContrast ? 0.45 : 0.10).cgColor
        for d in [topDivider, dockDivider, chipsDivider, footerDivider] {
            d.wantsLayer = true
            d.layer!.backgroundColor = divColor
            bodyContainer.addSubview(d)
        }
        if highContrast || solidMaterials {
            layer?.borderWidth = highContrast ? 1 : 0.5
            layer?.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.16).cgColor
            layer?.cornerRadius = Tokens.Radius.switcher
        }
        statusDot.wantsLayer = true
        statusDot.layer!.cornerRadius = 2.5
        statusDot.layer!.backgroundColor =
            (Tokens.tileColour(named: "Green") ?? hex(0x2CC76F)).withAlphaComponent(0.9).cgColor
        for v in [sectionHead, statusLabel, statusDot, emptyLabel, overflowLabel, chipsHead, footerHint] as [NSView] {
            bodyContainer.addSubview(v)
        }
    }

    func updateProfiles(_ profiles: [String: [String]]) {
        model = NewWindowLauncherModel(
            browsers: model.browsers, profiles: profiles, webApps: model.webApps,
            openWebAppBundleIDs: model.openWebAppBundleIDs,
            selectedBrowserID: model.selectedBrowserID, query: model.query)
        rebuildBody()
    }

    func setQuery(_ query: String) {
        searchField.stringValue = query
        model.query = query
        pickIndex = 0
        rebuildBody()
    }

    func selectBrowser(_ bundleID: String) {
        guard model.browsers.contains(where: { $0.bundleID == bundleID }), model.selectedBrowserID != bundleID else {
            return
        }
        model.selectedBrowserID = bundleID
        Self.rememberBrowser(bundleID: bundleID, profile: nil)
        pickIndex = 0
        haptic(.change)
        rebuildBody()
    }

    func focusField() {
        window?.makeFirstResponder(searchField)
    }

    func position(in container: CGRect) {
        let w = Self.popoverWidth
        let h = frame.height
        let x = min(max(anchorPoint.x, container.minX + 12), max(container.minX + 12, container.maxX - w - 12))
        let maxY = max(container.minY + 12, container.maxY - h - 12)
        let rawY = opensDown ? anchorPoint.y - h : anchorPoint.y
        let y = min(max(container.minY + 12, rawY), maxY)
        setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    /// Scales about the anchored edge without mutating `layer.anchorPoint`, so AppKit frame resizing never drifts.
    private func edgeScaleTransform(_ scale: CGFloat, shiftY: CGFloat = 0) -> CATransform3D {
        let px = bounds.width / 2
        let py = opensDown ? bounds.height : 0
        var t = CATransform3DMakeTranslation(px, py + shiftY, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -px, -py, 0)
        return t
    }

    func animateIn(instant: Bool) {
        guard !instant, let l = layer else { return }
        if calm {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = Tokens.hoverIn
            fade.timingFunction = easeOut
            l.add(fade, forKey: "in")
            return
        }
        let curve = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.14
        fade.timingFunction = curve
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = edgeScaleTransform(0.96, shiftY: opensDown ? 6 : -6)
        scale.toValue = CATransform3DIdentity
        scale.duration = 0.16
        scale.timingFunction = curve
        l.add(fade, forKey: "fadeIn")
        l.add(scale, forKey: "scaleIn")
    }

    private var dismissing = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !dismissing else { return nil }
        return super.hitTest(point)
    }

    func dismiss(animated: Bool = true, done: @escaping () -> Void = {}) {
        dismissing = true
        onPick = nil
        onDismiss = nil
        guard animated, !calm, let l = layer else {
            layer?.removeAllAnimations()
            removeFromSuperview()
            done()
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = l.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = 0.11
        fade.timingFunction = easeOut
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? CATransform3DIdentity)
        scale.toValue = NSValue(caTransform3D: edgeScaleTransform(0.97))
        scale.duration = 0.11
        scale.timingFunction = easeOut
        l.removeAnimation(forKey: "fadeIn")
        l.removeAnimation(forKey: "scaleIn")
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            self?.removeFromSuperview()
            done()
        }
        l.add(fade, forKey: "fadeOut")
        l.add(scale, forKey: "scaleOut")
        l.opacity = 0
        CATransaction.commit()
    }

    private func updateSelectionHighlights() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in rowSlots where !slot.row.isHidden {
            let picked = slot.entryIndex == pickIndex
            let pickFill =
                slot.entryIncognito
                ? privateAccent.withAlphaComponent(light ? 0.14 : 0.22).cgColor
                : ink.withAlphaComponent(light ? 0.08 : 0.13).cgColor
            slot.row.restingFill = picked ? pickFill : nil
            slot.row.layer!.backgroundColor = slot.row.restingFill
            slot.row.setAccessibilitySelected(picked)
            if slot.hasAltButton {
                slot.altButton.restingFill =
                    ink.withAlphaComponent(picked ? (light ? 0.11 : 0.11) : (light ? 0.06 : 0.07)).cgColor
                slot.altButton.layer!.backgroundColor = slot.altButton.restingFill
            }
        }
        CATransaction.commit()
    }

    private func rebuildBody() {
        let W = Self.popoverWidth
        let pad: CGFloat = 12
        let isSearching = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let searchResult = model.searchResultsWithOverflow()
        visibleEntries = searchResult.entries
        let overflowCount = isSearching ? searchResult.overflow : 0
        let webChips = isSearching ? [] : model.webAppEntries()
        if pickIndex >= visibleEntries.count { pickIndex = max(0, visibleEntries.count - 1) }

        let headerH: CGFloat = 44
        let dockH: CGFloat = isSearching || model.browsers.count <= 1 ? 0 : 78
        let sectionHeadH: CGFloat = isSearching ? 0 : 26
        let rowH: CGFloat = 40
        let maxRows = isSearching ? min(visibleEntries.count, 7) : min(visibleEntries.count, 5)
        visibleMaxRows = max(maxRows, 1)
        let rowsH: CGFloat = visibleEntries.isEmpty ? 48 : CGFloat(maxRows) * rowH
        let overflowH: CGFloat = overflowCount > 0 ? 18 : 0
        let shownChips = Array(webChips.prefix(10))
        let chipRows = shownChips.isEmpty ? 0 : (shownChips.count + 1) / 2
        let chipsH: CGFloat = shownChips.isEmpty ? 0 : 26 + CGFloat(chipRows) * 32 + 4
        let footerH: CGFloat = 28

        let totalH = min(Self.maxHeight, headerH + dockH + sectionHeadH + rowsH + overflowH + chipsH + footerH + 8)
        frame.size = NSSize(width: W, height: totalH)
        glassPanel.frame = bounds
        bodyContainer.frame = bounds
        // Re-pin the anchored edge immediately so switching browsers or filtering causes zero vertical shift.
        if let sup = superview { position(in: sup.bounds) }

        // 1. Header: full-width search field (reused in place)
        let topY = totalH - headerH
        lensIcon.frame = NSRect(x: pad + 3, y: topY + (headerH - 16) / 2, width: 16, height: 16)
        closeBtn.frame = NSRect(x: W - pad - 24, y: topY + (headerH - 24) / 2, width: 24, height: 24)
        searchField.frame = NSRect(x: pad + 24, y: topY, width: W - pad * 2 - 56, height: headerH)
        topDivider.frame = NSRect(x: 0, y: topY, width: W, height: Tokens.hairline)

        var cursorY = topY

        // 2. Browser Dock Strip (reused tiles, hidden while searching or only 1 browser installed)
        if dockH > 0 {
            cursorY -= dockH
            let count = min(model.browsers.count, 7)
            let tileGap: CGFloat = 2
            let availW = W - pad * 2
            let tileW = min(56, floor((availW - CGFloat(count - 1) * tileGap) / CGFloat(max(count, 1))))
            let totalDockW = CGFloat(count) * tileW + CGFloat(count - 1) * tileGap
            let startX = ((W - totalDockW) / 2).rounded()

            while dockSlots.count < count {
                let slot = DockTileSlot(ink: ink)
                bodyContainer.addSubview(slot.view)
                dockSlots.append(slot)
            }
            let selColor = ink.withAlphaComponent(light ? 0.08 : 0.14).cgColor
            for (i, b) in model.browsers.prefix(count).enumerated() {
                let slot = dockSlots[i]
                let selected = b.bundleID == model.selectedBrowser?.bundleID
                slot.view.isHidden = false
                slot.view.frame = NSRect(
                    x: startX + CGFloat(i) * (tileW + tileGap), y: cursorY + 7, width: tileW, height: 64)
                slot.view.restingFill = selected ? selColor : nil
                slot.view.hoverFill = selected ? selColor : ink.withAlphaComponent(0.06).cgColor
                slot.view.layer!.backgroundColor = slot.view.restingFill
                slot.view.layer!.borderWidth = selected ? 1 : 0
                slot.view.layer!.borderColor = selected ? ink.withAlphaComponent(0.18).cgColor : nil

                slot.iconView.frame = NSRect(x: ((tileW - 30) / 2).rounded(), y: 26, width: 30, height: 30)
                slot.iconView.image = appIcon(for: b.url, size: 30)

                slot.nameLabel.stringValue = b.shortName
                slot.nameLabel.font = Tokens.font((9.5, selected ? .semibold : .medium, 0))
                slot.nameLabel.textColor = ink.withAlphaComponent(selected ? Tokens.inkPrimary : Tokens.inkSecondary)
                slot.nameLabel.frame = NSRect(x: 1, y: 11, width: tileW - 2, height: 13)

                slot.dot.isHidden = !b.isRunning
                slot.dot.frame = NSRect(x: (tileW - 4) / 2, y: 4.5, width: 4, height: 4)

                slot.view.toolTip = "\(b.fullName) (\u{2318}\(i + 1)) \u{00B7} Double-click to open"
                slot.view.setAccessibilityElement(true)
                slot.view.setAccessibilityRole(.button)
                slot.view.setAccessibilityLabel("\(b.fullName)\(b.isRunning ? ", running" : "")")
                slot.view.onClick = { [weak self] mods in
                    if mods.contains(.option) {
                        self?.onPick?(.browser(bundleID: b.bundleID, profile: nil, incognito: true))
                    } else {
                        self?.selectBrowser(b.bundleID)
                    }
                }
                slot.view.onDoubleClick = { [weak self] in
                    self?.onPick?(.browser(bundleID: b.bundleID, profile: nil, incognito: false))
                }
            }
            for i in count..<dockSlots.count { dockSlots[i].view.isHidden = true }
            dockDivider.isHidden = false
            dockDivider.frame = NSRect(x: pad, y: cursorY, width: W - pad * 2, height: Tokens.hairline)
        } else {
            for slot in dockSlots { slot.view.isHidden = true }
            dockDivider.isHidden = true
        }

        // 3. Section header for selected browser
        if !isSearching, let b = model.selectedBrowser {
            cursorY -= sectionHeadH
            sectionHead.isHidden = false
            sectionHead.stringValue = b.fullName
            sectionHead.frame = NSRect(x: pad + 4, y: cursorY + 3, width: 220, height: 15)
            statusLabel.isHidden = false
            if b.isRunning {
                statusLabel.stringValue = "Running"
                statusLabel.textColor = ink.withAlphaComponent(Tokens.inkSecondary)
                let labelW = ceil(statusLabel.intrinsicContentSize.width) + 5
                statusLabel.frame = NSRect(x: W - pad - labelW - 4, y: cursorY + 4, width: labelW, height: 13)
                statusDot.isHidden = false
                statusDot.frame = NSRect(x: statusLabel.frame.minX - 9, y: cursorY + 8, width: 5, height: 5)
            } else {
                statusLabel.stringValue = "Will launch"
                statusLabel.textColor = ink.withAlphaComponent(Tokens.inkTertiary)
                statusLabel.frame = NSRect(x: W - pad - 88, y: cursorY + 4, width: 84, height: 13)
                statusDot.isHidden = true
            }
        } else {
            sectionHead.isHidden = true
            statusLabel.isHidden = true
            statusDot.isHidden = true
        }

        // 4. Action / Profile / Search Result rows (pooled & reused across arrow keys and typing)
        if visibleEntries.isEmpty {
            cursorY -= 48
            emptyLabel.isHidden = false
            emptyLabel.stringValue = "No matches for \u{201C}\(model.query)\u{201D}"
            emptyLabel.frame = NSRect(x: pad, y: cursorY + 14, width: W - pad * 2, height: 18)
            for slot in rowSlots { slot.row.isHidden = true }
            visibleTop = 0
        } else {
            emptyLabel.isHidden = true
            let boldFont = Tokens.font((13, .semibold, 0))
            let regFont = Tokens.font((13, .medium, 0))
            let top = max(0, pickIndex - maxRows + 1)
            visibleTop = top
            let slice = Array(visibleEntries.enumerated().dropFirst(top).prefix(maxRows))
            while rowSlots.count < slice.count {
                let slot = EntryRowSlot(ink: ink)
                bodyContainer.addSubview(slot.row)
                rowSlots.append(slot)
            }
            for (slotIdx, (i, entry)) in slice.enumerated() {
                cursorY -= rowH
                let slot = rowSlots[slotIdx]
                let picked = i == pickIndex
                slot.entryIndex = i
                slot.entryIncognito = entry.incognito
                slot.row.isHidden = false
                slot.row.frame = NSRect(x: 8, y: cursorY + 2, width: W - 16, height: rowH - 4)
                let pickFill =
                    entry.incognito
                    ? privateAccent.withAlphaComponent(light ? 0.14 : 0.22).cgColor
                    : ink.withAlphaComponent(light ? 0.08 : 0.13).cgColor
                slot.row.restingFill = picked ? pickFill : nil
                slot.row.hoverFill =
                    entry.incognito
                    ? privateAccent.withAlphaComponent(0.18).cgColor : ink.withAlphaComponent(0.08).cgColor
                slot.row.layer!.backgroundColor = slot.row.restingFill

                // Leading badge: app icon (for web apps or search) or monogram / eyeglasses circle
                let iconRect = NSRect(x: 8, y: 6, width: 24, height: 24)
                if case .webApp(let url, _) = entry.target {
                    slot.badge.isHidden = true
                    slot.appIconView.isHidden = false
                    slot.appIconView.frame = iconRect.insetBy(dx: 2, dy: 2)
                    slot.appIconView.image = appIcon(for: url, size: 20)
                } else if isSearching, let bid = entry.browserID,
                    let b = model.browsers.first(where: { $0.bundleID == bid })
                {
                    slot.badge.isHidden = true
                    slot.appIconView.isHidden = false
                    slot.appIconView.frame = iconRect.insetBy(dx: 1, dy: 1)
                    slot.appIconView.image = appIcon(for: b.url, size: 22)
                } else {
                    slot.appIconView.isHidden = true
                    slot.badge.isHidden = false
                    slot.badge.frame = iconRect
                    slot.badge.layer!.backgroundColor =
                        entry.incognito
                        ? privateAccent.withAlphaComponent(0.24).cgColor
                        : ink.withAlphaComponent(Tokens.monogram).cgColor
                    if entry.incognito {
                        slot.badgeMono.isHidden = true
                        slot.badgeIcon.isHidden = false
                        slot.badgeIcon.frame = NSRect(x: 4, y: 4, width: 16, height: 16)
                        slot.badgeIcon.image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: nil)?
                            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
                        slot.badgeIcon.contentTintColor = privateAccent
                    } else if let prof = entry.profile, !prof.isEmpty {
                        slot.badgeIcon.isHidden = true
                        slot.badgeMono.isHidden = false
                        slot.badgeMono.stringValue = monogram(prof) ?? String(prof.prefix(1)).uppercased()
                    } else {
                        slot.badgeMono.isHidden = true
                        slot.badgeIcon.isHidden = false
                        slot.badgeIcon.frame = NSRect(x: 5, y: 5, width: 14, height: 14)
                        slot.badgeIcon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
                            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
                        slot.badgeIcon.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
                    }
                }

                // Trailing Private pill (multi-profile) or search badge
                var trailingW: CGFloat = 0
                if case .browser(let bid, let prof, false) = entry.target, !isSearching,
                    (model.profiles[bid]?.count ?? 0) > 1
                {
                    let altLabel = entry.privateLabel
                    let altW: CGFloat = max(
                        52,
                        (altLabel as NSString).size(withAttributes: [.font: Tokens.font((10, .medium, 0))]).width + 16)
                    trailingW = altW + 8
                    slot.hasAltButton = true
                    slot.tagView.isHidden = true
                    slot.altButton.isHidden = false
                    slot.altButton.frame = NSRect(x: slot.row.bounds.width - altW - 6, y: 8, width: altW, height: 20)
                    slot.altButton.restingFill =
                        ink.withAlphaComponent(picked ? (light ? 0.11 : 0.11) : (light ? 0.06 : 0.07)).cgColor
                    slot.altButton.hoverFill = privateAccent.withAlphaComponent(light ? 0.18 : 0.26).cgColor
                    slot.altButton.layer!.backgroundColor = slot.altButton.restingFill
                    slot.altButton.layer!.borderColor = ink.withAlphaComponent(light ? 0.14 : 0.12).cgColor
                    slot.altLabel.stringValue = altLabel
                    slot.altLabel.textColor = ink.withAlphaComponent(Tokens.inkSecondary)
                    slot.altLabel.frame = NSRect(x: 0, y: 3, width: altW, height: 13)
                    slot.altButton.onHoverChange = { [weak self, weak al = slot.altLabel] over in
                        guard let self, let al else { return }
                        al.textColor =
                            over ? self.privateAccent : self.ink.withAlphaComponent(Tokens.inkSecondary)
                    }
                    slot.altButton.onClick = { [weak self] _ in
                        self?.onPick?(.browser(bundleID: bid, profile: prof, incognito: true))
                    }
                    slot.altButton.setAccessibilityElement(true)
                    slot.altButton.setAccessibilityRole(.button)
                    slot.altButton.setAccessibilityLabel("New \(altLabel) Window for \(entry.title)")
                } else if isSearching {
                    let chipLabel = entry.incognito ? entry.privateLabel : entry.browserShortName
                    let cw = max(
                        38,
                        (chipLabel as NSString).size(withAttributes: [.font: Tokens.font((9.5, .semibold, 0))]).width
                            + 12)
                    trailingW = cw + 10
                    slot.hasAltButton = false
                    slot.altButton.isHidden = true
                    slot.tagView.isHidden = false
                    slot.tagView.frame = NSRect(x: slot.row.bounds.width - cw - 8, y: 8, width: cw, height: 18)
                    slot.tagView.layer!.backgroundColor =
                        entry.incognito
                        ? privateAccent.withAlphaComponent(0.18).cgColor
                        : ink.withAlphaComponent(0.08).cgColor
                    slot.tagLabel.stringValue = chipLabel
                    slot.tagLabel.textColor =
                        entry.incognito ? privateAccent : ink.withAlphaComponent(Tokens.inkSecondary)
                    slot.tagLabel.frame = NSRect(x: 0, y: 2.5, width: cw, height: 13)
                } else {
                    slot.hasAltButton = false
                    slot.altButton.isHidden = true
                    slot.tagView.isHidden = true
                }

                let textW = slot.row.bounds.width - 44 - trailingW - 8
                if isSearching {
                    slot.titleLabel.attributedStringValue = highlightedTitle(
                        entry.title, query: model.query,
                        base: ink.withAlphaComponent(Tokens.inkSecondary),
                        match: ink.withAlphaComponent(Tokens.inkPrimary),
                        font: regFont, boldFont: boldFont)
                } else {
                    slot.titleLabel.font = regFont
                    slot.titleLabel.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
                    slot.titleLabel.stringValue = entry.title
                }
                let hasSub = isSearching || !entry.subtitle.isEmpty
                slot.titleLabel.frame = NSRect(x: 40, y: hasSub ? 17 : 10, width: textW, height: 16)
                slot.subLabel.isHidden = !hasSub
                if hasSub {
                    slot.subLabel.stringValue = entry.subtitle
                    slot.subLabel.frame = NSRect(x: 40, y: 2.5, width: textW, height: 13)
                }
                slot.row.setAccessibilityElement(true)
                slot.row.setAccessibilityRole(.button)
                slot.row.setAccessibilityLabel("\(entry.title), \(entry.subtitle)")
                slot.row.setAccessibilitySelected(slot.entryIndex == pickIndex)
                slot.row.onClick = { [weak self] mods in
                    guard let self else { return }
                    let forcePriv = mods.contains(.option)
                    if forcePriv, case .browser(let bid, let prof, _) = entry.target {
                        self.onPick?(.browser(bundleID: bid, profile: prof, incognito: true))
                    } else {
                        self.onPick?(entry.target)
                    }
                }
            }
            for idx in slice.count..<rowSlots.count { rowSlots[idx].row.isHidden = true }
        }

        // 5. Compact 2-column Web Apps grid (pooled & reused when viewing a Chromium browser with no query)
        if !shownChips.isEmpty {
            chipsDivider.isHidden = false
            chipsDivider.frame = NSRect(x: pad, y: cursorY - 2, width: W - pad * 2, height: Tokens.hairline)
            cursorY -= 24
            chipsHead.isHidden = false
            chipsHead.frame = NSRect(x: pad + 4, y: cursorY + 2, width: 120, height: 14)

            while chipSlots.count < shownChips.count {
                let slot = WebChipSlot(ink: ink)
                bodyContainer.addSubview(slot.view)
                chipSlots.append(slot)
            }
            let gap: CGFloat = 6
            let chipW = ((W - pad * 2 - gap) / 2).rounded(.down)
            let restFill = ink.withAlphaComponent(light ? 0.05 : 0.07).cgColor
            let hoverFill = ink.withAlphaComponent(light ? 0.10 : 0.14).cgColor
            for (idx, chip) in shownChips.enumerated() {
                let col = idx % 2
                if col == 0 { cursorY -= 32 }
                let cx = pad + CGFloat(col) * (chipW + gap)
                let slot = chipSlots[idx]
                slot.view.isHidden = false
                slot.view.frame = NSRect(x: cx, y: cursorY + 4, width: chipW, height: 26)
                slot.view.restingFill = restFill
                slot.view.hoverFill = hoverFill
                slot.view.layer!.backgroundColor = restFill
                if case .webApp(let url, _) = chip.target {
                    slot.iconView.isHidden = false
                    slot.iconView.image = appIcon(for: url, size: 16)
                } else {
                    slot.iconView.isHidden = true
                }
                slot.label.stringValue = chip.title
                slot.label.frame = NSRect(x: 28, y: 6, width: chipW - (chip.isOpenOnCanvas ? 42 : 34), height: 15)
                slot.dot.isHidden = !chip.isOpenOnCanvas
                slot.dot.frame = NSRect(x: chipW - 12, y: 10.5, width: 5, height: 5)
                slot.view.onClick = { [weak self] _ in self?.onPick?(chip.target) }
                slot.view.setAccessibilityElement(true)
                slot.view.setAccessibilityRole(.button)
                slot.view.setAccessibilityLabel("\(chip.title), \(chip.subtitle)")
            }
            for idx in shownChips.count..<chipSlots.count { chipSlots[idx].view.isHidden = true }
            cursorY -= 6
        } else {
            chipsDivider.isHidden = true
            chipsHead.isHidden = true
            for slot in chipSlots { slot.view.isHidden = true }
        }

        if overflowCount > 0 {
            cursorY -= overflowH
            overflowLabel.isHidden = false
            overflowLabel.stringValue =
                "\(overflowCount) more match\(overflowCount == 1 ? "" : "es") \u{00B7} keep typing to narrow"
            overflowLabel.frame = NSRect(x: pad, y: cursorY + 2, width: W - pad * 2, height: 14)
        } else {
            overflowLabel.isHidden = true
        }

        // 6. Footer keyboard legend
        footerDivider.frame = NSRect(x: 0, y: footerH, width: W, height: Tokens.hairline)
        footerHint.stringValue =
            "\u{21B5} Open  \u{00B7}  \u{2325}\u{21B5} Private  \u{00B7}  \u{2190}\u{2192} Browser  \u{00B7}  \u{2318}1-\(min(max(model.browsers.count, 1), 7)) Jump  \u{00B7}  Esc"
        footerHint.frame = NSRect(x: 8, y: 7, width: W - 16, height: 14)
    }

    // MARK: NSTextFieldDelegate (search + keyboard navigation)
    func controlTextDidChange(_ obj: Notification) {
        model.query = searchField.stringValue
        pickIndex = 0
        rebuildBody()
    }

    /// The keyboard stays in the field, so VoiceOver hears of a pick only when it is told.
    private func say(_ s: String) {
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    private func sayPick() {
        guard visibleEntries.indices.contains(pickIndex) else { return }
        let e = visibleEntries[pickIndex]
        say([e.title, e.subtitle].filter { !$0.isEmpty }.joined(separator: ", "))
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            if !model.query.isEmpty {
                setQuery("")
            } else {
                onDismiss?()
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            if !visibleEntries.isEmpty {
                let next = min(visibleEntries.count - 1, pickIndex + 1)
                if next != pickIndex {
                    pickIndex = next
                    if max(0, pickIndex - visibleMaxRows + 1) == visibleTop {
                        updateSelectionHighlights()
                    } else {
                        rebuildBody()
                    }
                    sayPick()
                }
            }
            return true
        case #selector(NSResponder.moveUp(_:)):
            if !visibleEntries.isEmpty {
                let next = max(0, pickIndex - 1)
                if next != pickIndex {
                    pickIndex = next
                    if max(0, pickIndex - visibleMaxRows + 1) == visibleTop {
                        updateSelectionHighlights()
                    } else {
                        rebuildBody()
                    }
                    sayPick()
                }
            }
            return true
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            guard model.query.isEmpty, model.browsers.count > 1 else { return false }
            let cur = model.browsers.firstIndex(where: { $0.bundleID == model.selectedBrowserID }) ?? 0
            let step = selector == #selector(NSResponder.moveRight(_:)) ? 1 : -1
            let next = (cur + step + model.browsers.count) % model.browsers.count
            selectBrowser(model.browsers[next].bundleID)
            say(model.browsers[next].fullName)
            return true
        case #selector(NSResponder.insertTab(_:)):
            if !visibleEntries.isEmpty {
                pickIndex = (pickIndex + 1) % visibleEntries.count
                if max(0, pickIndex - visibleMaxRows + 1) == visibleTop {
                    updateSelectionHighlights()
                } else {
                    rebuildBody()
                }
                sayPick()
            }
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            if !visibleEntries.isEmpty {
                pickIndex = (pickIndex - 1 + visibleEntries.count) % visibleEntries.count
                if max(0, pickIndex - visibleMaxRows + 1) == visibleTop {
                    updateSelectionHighlights()
                } else {
                    rebuildBody()
                }
                sayPick()
            }
            return true
        case #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            guard visibleEntries.indices.contains(pickIndex) else { return true }
            let entry = visibleEntries[pickIndex]
            let forcePriv = NSEvent.modifierFlags.contains(.option)
            if forcePriv, case .browser(let bid, let prof, _) = entry.target {
                onPick?(.browser(bundleID: bid, profile: prof, incognito: true))
            } else {
                onPick?(entry.target)
            }
            return true
        default:
            return false
        }
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
            let chars = e.charactersIgnoringModifiers, let d = Int(chars), (1...7).contains(d),
            model.browsers.indices.contains(d - 1)
        {
            selectBrowser(model.browsers[d - 1].bundleID)
            return true
        }
        return super.performKeyEquivalent(with: e)
    }

    /// Snapshot render helper used by off-screen visual verification tests.
    func renderSnapshot() -> CGImage? {
        layoutSubtreeIfNeeded()
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }
}
