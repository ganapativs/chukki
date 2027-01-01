// TabDrawer: anchored floating glass popover in CanvasView coordinates (never inside tile `world` layer)
// listing a browser window's open tabs strictly on-click (0 idle polling), with click-to-activate, Pop Out,
// Close Dupes, and optional Chromium extension Sleep Idle*.
import AppKit
import Carbon.HIToolbox

/// Normalizes a tab URL for duplicate detection using the shared `SmartLinkOpening.normalizeURLForDedup` helper
/// with tracking query parameters (`utm_*`, `fbclid`, `gclid`, `ref`) stripped.
func normalizeTabURLForDedup(_ rawURL: String) -> String {
    SmartLinkOpening.normalizeURLForDedup(rawURL, stripTracking: true) ?? ""
}

/// Identifies duplicate tab IDs inside a window, always preserving the active tab (or lowest-index tab) in each group.
/// Uses normalized URL when available and falls back to normalized lowercase title for AX-only tabs.
func findDuplicateTabIDs(in tabs: [BrowserTab]) -> Set<String> {
    var groups: [String: [BrowserTab]] = [:]
    for tab in tabs {
        let normURL = normalizeTabURLForDedup(tab.url)
        let key: String
        if !normURL.isEmpty {
            key = "u:\(normURL)"
        } else {
            let normTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normTitle.isEmpty else { continue }
            key = "t:\(normTitle)"
        }
        groups[key, default: []].append(tab)
    }
    var dupes = Set<String>()
    for (_, group) in groups where group.count > 1 {
        let sorted = group.sorted { $0.index < $1.index }
        let keeperID = sorted.first(where: \.active)?.id ?? sorted[0].id
        for tab in sorted where tab.id != keeperID {
            dupes.insert(tab.id)
        }
    }
    return dupes
}

/// Identifies non-active, non-audible tabs eligible for optional Chromium extension Sleep Idle*.
func findIdleTabIDs(in tabs: [BrowserTab]) -> [String] {
    tabs.filter { !$0.active && !$0.audible }.map(\.id)
}

/// Computes a viewport-clamped popover origin anchored 6 pt below `anchor`'s trailing edge (flipping above if needed).
func clampedTabDrawerOrigin(
    anchor: CGRect, size: CGSize, in bounds: CGRect, margin: CGFloat = 12, gap: CGFloat = 6
) -> (origin: CGPoint, flippedAbove: Bool) {
    let minX = bounds.minX + margin
    let maxX = max(minX, bounds.maxX - margin - size.width)
    let rawX = anchor.maxX - size.width
    let x = min(max(rawX, minX), maxX)

    let belowY = anchor.minY - gap - size.height
    let aboveY = anchor.maxY + gap
    let minY = bounds.minY + margin
    let maxY = max(minY, bounds.maxY - margin - size.height)

    if belowY >= minY {
        return (CGPoint(x: x.rounded(), y: belowY.rounded()), false)
    }
    if aboveY + size.height <= bounds.maxY - margin {
        return (CGPoint(x: x.rounded(), y: aboveY.rounded()), true)
    }
    let clampedY = min(max(belowY, minY), maxY)
    return (CGPoint(x: x.rounded(), y: clampedY.rounded()), false)
}

/// One row inside the TabDrawer list.
private final class TabDrawerRowView: NSView {
    private static let globeImg = NSImage(systemSymbolName: "globe", accessibilityDescription: "Tab")?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    private static let speakerImg = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Audio")?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
    private static let popOutImg = NSImage(
        systemSymbolName: "arrow.up.right.square", accessibilityDescription: "Pop out tab")?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    private static let closeImg = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))

    let tab: BrowserTab
    let isDuplicate: Bool
    let isSleeping: Bool
    var onActivate: (() -> Void)?
    var onPopOut: (() -> Void)?
    var onClose: (() -> Void)?

    private let activeBar = CALayer()
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let badgeLabel: NSTextField
    private let popOutBtn: Press
    private let closeBtn: Press
    private let ink: NSColor
    private var highlighted = false
    private var hovered = false

    init(
        frame: NSRect, tab: BrowserTab, isDuplicate: Bool, isSleeping: Bool, ink: NSColor, light: Bool
    ) {
        self.tab = tab
        self.isDuplicate = isDuplicate
        self.isSleeping = isSleeping
        self.ink = ink
        titleLabel = textLabel(
            tab.title, (12.5, tab.active ? .medium : .regular, 0),
            ink.withAlphaComponent(isSleeping ? Tokens.inkTertiary : Tokens.inkPrimary))
        badgeLabel = textLabel("", (10, .semibold, 0), ink)
        var popOutRef: (() -> Void)?
        var closeRef: (() -> Void)?
        popOutBtn = Press(title: "") { popOutRef?() }
        closeBtn = Press(title: "") { closeRef?() }
        super.init(frame: frame)
        popOutRef = { [weak self] in self?.onPopOut?() }
        closeRef = { [weak self] in self?.onClose?() }

        wantsLayer = true
        layer!.actions = Chrome.still("backgroundColor", "borderWidth", "borderColor")
        layer!.cornerRadius = Tokens.Radius.button
        layer!.cornerCurve = .continuous

        activeBar.frame = CGRect(x: 3, y: (frame.height - 14) / 2, width: 3, height: 14)
        activeBar.cornerRadius = 1.5
        activeBar.backgroundColor = Tokens.accent.cgColor
        activeBar.isHidden = !tab.active
        layer!.addSublayer(activeBar)

        iconView.frame = NSRect(x: 10, y: (frame.height - 14) / 2, width: 14, height: 14)
        iconView.image = tab.audible ? Self.speakerImg : Self.globeImg
        iconView.contentTintColor = tab.audible ? Tokens.accent : ink.withAlphaComponent(Tokens.inkSecondary)
        addSubview(iconView)

        popOutBtn.frame = NSRect(x: frame.width - 52, y: (frame.height - 22) / 2, width: 22, height: 22)
        popOutBtn.isBordered = false
        popOutBtn.imagePosition = .imageOnly
        popOutBtn.image = Self.popOutImg
        popOutBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        popOutBtn.press = true
        popOutBtn.hoverInk = ink
        popOutBtn.wantsLayer = true
        popOutBtn.toolTip = "Pop out to new window (\u{2318}\u{21A9})"
        popOutBtn.setAccessibilityLabel("Pop out \(tab.title)")
        addSubview(popOutBtn)

        closeBtn.frame = NSRect(x: frame.width - 28, y: (frame.height - 22) / 2, width: 22, height: 22)
        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.image = Self.closeImg
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.press = true
        closeBtn.hoverInk = Tokens.danger(light: light)
        closeBtn.wantsLayer = true
        closeBtn.toolTip = "Close tab (\u{232B})"
        closeBtn.setAccessibilityLabel("Close \(tab.title)")
        addSubview(closeBtn)

        let amber = Tokens.semanticText(named: "Orange", light: light)
        var badgeW: CGFloat = 0
        if isDuplicate {
            badgeLabel.stringValue = "Dupe"
            badgeLabel.textColor = amber
            badgeLabel.alignment = .center
            badgeLabel.wantsLayer = true
            badgeLabel.layer!.cornerRadius = 4
            badgeLabel.layer!.backgroundColor = amber.withAlphaComponent(0.14).cgColor
            badgeW = 36
        } else if isSleeping {
            badgeLabel.stringValue = "Asleep"
            badgeLabel.textColor = ink.withAlphaComponent(Tokens.inkSecondary)
            badgeLabel.alignment = .center
            badgeLabel.wantsLayer = true
            badgeLabel.layer!.cornerRadius = 4
            badgeLabel.layer!.backgroundColor = ink.withAlphaComponent(0.08).cgColor
            badgeW = 44
        }
        if badgeW > 0 {
            badgeLabel.frame = NSRect(
                x: frame.width - 56 - badgeW, y: (frame.height - 16) / 2, width: badgeW, height: 16)
            addSubview(badgeLabel)
        }

        let titleMaxW = max(40, frame.width - 30 - 58 - (badgeW > 0 ? badgeW + 6 : 0))
        titleLabel.frame = NSRect(x: 30, y: (frame.height - 17) / 2, width: titleMaxW, height: 17)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        let suffix = [
            tab.active ? "active" : "",
            tab.audible ? "playing audio" : "",
            isDuplicate ? "duplicate" : "",
            isSleeping ? "asleep" : "",
        ].filter { !$0.isEmpty }.joined(separator: ", ")
        setAccessibilityLabel(suffix.isEmpty ? tab.title : "\(tab.title), \(suffix)")
        syncVisuals()
    }
    required init?(coder: NSCoder) { fatalError() }

    func setHighlighted(_ on: Bool) {
        highlighted = on
        setAccessibilitySelected(on)
        syncVisuals()
    }

    private func syncVisuals() {
        let showActions = highlighted || hovered
        popOutBtn.isHidden = !showActions
        closeBtn.isHidden = !showActions
        if highlighted {
            layer?.backgroundColor = ink.withAlphaComponent(highContrast ? 0.22 : 0.12).cgColor
            layer?.borderWidth = highContrast ? Tokens.focusRing : 0
            layer?.borderColor = Tokens.accent.cgColor
        } else if hovered {
            layer?.backgroundColor = ink.withAlphaComponent(0.08).cgColor
            layer?.borderWidth = 0
        } else if tab.active {
            layer?.backgroundColor = ink.withAlphaComponent(0.06).cgColor
            layer?.borderWidth = 0
        } else {
            layer?.backgroundColor = nil
            layer?.borderWidth = 0
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }

    override func mouseEntered(with e: NSEvent) {
        hovered = true
        syncVisuals()
    }

    override func mouseExited(with e: NSEvent) {
        hovered = false
        syncVisuals()
    }

    override func mouseDown(with e: NSEvent) {
        let pt = convert(e.locationInWindow, from: nil)
        if (!popOutBtn.isHidden && popOutBtn.frame.contains(pt))
            || (!closeBtn.isHidden && closeBtn.frame.contains(pt))
        {
            super.mouseDown(with: e)
            return
        }
        haptic(.press)
        if e.modifierFlags.contains(.command) {
            onPopOut?()
        } else {
            onActivate?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: "Pop out to new window") { [weak self] in
                self?.onPopOut?()
                return true
            },
            NSAccessibilityCustomAction(name: "Close tab") { [weak self] in
                self?.onClose?()
                return true
            },
        ]
    }
}

/// Anchored floating glass popover in CanvasView coordinates showing a tile's open tabs and cleanup actions.
final class TabDrawerPopover: NSView {
    enum FocusZone: Equatable {
        case list
        case closeDupes
        case sleepIdle
    }

    static let popoverWidth: CGFloat = 304
    static let headerHeight: CGFloat = 36
    static let rowHeight: CGFloat = 34

    weak var canvas: CanvasView?
    let tileID: CGWindowID
    let windowTitle: String
    let bundleID: String?
    let anchorViewRect: CGRect
    weak var previousResponder: NSResponder?

    private let panelView: NSView
    private let contentView: NSView
    private let headerTitle: NSTextField
    let closeDupesBtn: Press
    let sleepIdleBtn: Press
    let closeBtn: Press
    private let divider = CALayer()
    private let scrollView = NSScrollView()
    private let listDoc = NSView()
    private let emptyLabel: NSTextField
    private var rowViews: [TabDrawerRowView] = []
    private var lastRowsSignature: String?

    private(set) var tabs: [BrowserTab] = []
    private(set) var isLoading = false
    private(set) var duplicateIDs: Set<String> = []
    private(set) var sleepingIDs: Set<String> = []
    private(set) var selectedIndex = 0
    private(set) var focusZone: FocusZone = .list
    private(set) var flippedAbove = false

    var onActivateTab: ((BrowserTab) -> Void)?
    var onPopOutTab: ((BrowserTab) -> Void)?
    var onCloseTab: ((BrowserTab) -> Void)?
    var onCloseDupes: (([BrowserTab]) -> Void)?
    var onSleepIdle: (([BrowserTab]) -> Void)?
    var onDismiss: (() -> Void)?

    init(
        canvas: CanvasView, tileID: CGWindowID, windowTitle: String, bundleID: String?,
        anchorViewRect: CGRect, initialTabs: [BrowserTab], previousResponder: NSResponder?
    ) {
        self.canvas = canvas
        self.tileID = tileID
        self.windowTitle = windowTitle
        self.bundleID = bundleID
        self.anchorViewRect = anchorViewRect
        self.previousResponder = previousResponder

        let light = Settings.shared.theme.light
        let ink = canvas.ink
        let initialSize = NSSize(width: Self.popoverWidth, height: 150)
        let (p, c) = glass(initialSize, radius: Tokens.Radius.switcher)
        self.panelView = p
        self.contentView = c

        headerTitle = textLabel("Tabs", (12, .semibold, 0), ink.withAlphaComponent(Tokens.inkPrimary))
        var dupesAction: (() -> Void)?
        var sleepAction: (() -> Void)?
        var closeAction: (() -> Void)?
        closeDupesBtn = Press(title: "Close Dupes") { dupesAction?() }
        sleepIdleBtn = Press(title: "Sleep Idle") { sleepAction?() }
        closeBtn = Press(title: "") { closeAction?() }
        emptyLabel = textLabel(
            "Loading tabs\u{2026}", Tokens.caption, ink.withAlphaComponent(Tokens.inkSecondary), align: .center)

        super.init(frame: NSRect(origin: .zero, size: initialSize))
        dupesAction = { [weak self] in self?.triggerCloseDupes() }
        sleepAction = { [weak self] in self?.triggerSleepIdle() }
        closeAction = { [weak self] in self?.onDismiss?() }

        wantsLayer = true
        addSubview(panelView)

        contentView.addSubview(headerTitle)

        let amber = Tokens.semanticText(named: "Orange", light: light)
        let green = Tokens.semanticText(named: "Green", light: light)

        closeDupesBtn.isBordered = false
        closeDupesBtn.font = Tokens.font((10.5, .semibold, 0))
        closeDupesBtn.press = true
        closeDupesBtn.wantsLayer = true
        closeDupesBtn.layer!.cornerRadius = 6
        closeDupesBtn.layer!.cornerCurve = .continuous
        closeDupesBtn.ground = amber.withAlphaComponent(0.14)
        closeDupesBtn.contentTintColor = amber
        closeDupesBtn.attributedTitle = NSAttributedString(
            string: "Close Dupes",
            attributes: [.font: Tokens.font((10.5, .semibold, 0)), .foregroundColor: amber])
        closeDupesBtn.toolTip = "Close duplicate tabs in this window"
        closeDupesBtn.setAccessibilityLabel("Close duplicate tabs")
        contentView.addSubview(closeDupesBtn)

        sleepIdleBtn.isBordered = false
        sleepIdleBtn.font = Tokens.font((10.5, .semibold, 0))
        sleepIdleBtn.press = true
        sleepIdleBtn.wantsLayer = true
        sleepIdleBtn.layer!.cornerRadius = 6
        sleepIdleBtn.layer!.cornerCurve = .continuous
        sleepIdleBtn.ground = green.withAlphaComponent(0.14)
        sleepIdleBtn.contentTintColor = green
        sleepIdleBtn.attributedTitle = NSAttributedString(
            string: "Sleep Idle",
            attributes: [.font: Tokens.font((10.5, .semibold, 0)), .foregroundColor: green])
        sleepIdleBtn.toolTip = "Put inactive tabs to sleep"
        sleepIdleBtn.setAccessibilityLabel("Sleep idle tabs")
        contentView.addSubview(sleepIdleBtn)

        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        closeBtn.dress("xmark", "Close tabs drawer")
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.layer!.cornerRadius = 6
        closeBtn.layer!.cornerCurve = .continuous
        closeBtn.toolTip = "Close (Esc)"
        closeBtn.setAccessibilityLabel("Close tabs drawer")
        contentView.addSubview(closeBtn)

        divider.backgroundColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.10).cgColor
        contentView.layer!.addSublayer(divider)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = listDoc
        contentView.addSubview(scrollView)
        contentView.addSubview(emptyLabel)

        setAccessibilityElement(false)
        setAccessibilityRole(.popover)
        setAccessibilityLabel("Tabs for \(windowTitle)")

        applyTabs(initialTabs, loading: initialTabs.isEmpty)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    func applyTabs(_ nextTabs: [BrowserTab], loading: Bool = false) {
        tabs = nextTabs
        isLoading = loading
        duplicateIDs = findDuplicateTabIDs(in: nextTabs)
        if !nextTabs.isEmpty {
            selectedIndex = min(max(selectedIndex, 0), nextTabs.count - 1)
        } else {
            selectedIndex = 0
        }

        let maxH = min(340, max(140, (canvas?.bounds.height ?? 600) - 96))
        let listContentH = nextTabs.isEmpty ? 52 : CGFloat(nextTabs.count) * Self.rowHeight + 12
        let totalH = min(maxH, Self.headerHeight + listContentH + 2)
        let canvasBounds = canvas?.bounds ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let topInset = max(12, canvas?.topSafeInset() ?? 12)
        let safeBounds = CGRect(
            x: canvasBounds.minX, y: canvasBounds.minY,
            width: canvasBounds.width,
            height: max(180, canvasBounds.height - (topInset - 12)))
        let w = min(Self.popoverWidth, max(220, canvasBounds.width - 24))
        let size = NSSize(width: w, height: totalH)
        let placed = clampedTabDrawerOrigin(anchor: anchorViewRect, size: size, in: safeBounds)
        flippedAbove = placed.flippedAbove

        frame = NSRect(origin: placed.origin, size: size)
        panelView.frame = bounds
        contentView.frame = bounds
        machine(
            contentView, Settings.shared.theme,
            system: {
                if #available(macOS 26.0, *) { return panelView is NSGlassEffectView }
                return false
            }())

        headerTitle.stringValue = "Tabs (\(nextTabs.count))"

        let sleepW: CGFloat = 76
        let dupesW: CGFloat = 78
        closeBtn.frame = NSRect(x: w - 28, y: totalH - 29, width: 22, height: 22)
        sleepIdleBtn.frame = NSRect(x: closeBtn.frame.minX - sleepW - 6, y: totalH - 29, width: sleepW, height: 22)
        let hasDupes = !duplicateIDs.isEmpty
        closeDupesBtn.isHidden = !hasDupes
        closeDupesBtn.isEnabled = hasDupes
        closeDupesBtn.alphaValue = hasDupes ? 1.0 : 0.40

        let bridgeConnected = BrowserRegistry.shared.isBridgeConnected
        let isChromium =
            bundleID.flatMap { BrowserRegistry.shared.anyAdapter(for: $0)?.engine } == .chromium || bundleID == nil
        sleepIdleBtn.isHidden = !isChromium || !bridgeConnected
        sleepIdleBtn.isEnabled = bridgeConnected
        sleepIdleBtn.alphaValue = bridgeConnected ? 1.0 : 0.45
        sleepIdleBtn.toolTip =
            bridgeConnected ? "Put inactive tabs to sleep" : "Needs Chukki Chromium extension"
        let dupesRightEdge = sleepIdleBtn.isHidden ? closeBtn.frame.minX : sleepIdleBtn.frame.minX
        closeDupesBtn.frame = NSRect(x: dupesRightEdge - dupesW - 6, y: totalH - 29, width: dupesW, height: 22)
        let titleRightEdge = closeDupesBtn.isHidden ? dupesRightEdge : closeDupesBtn.frame.minX
        headerTitle.frame = NSRect(x: 10, y: totalH - 26, width: max(48, titleRightEdge - 16), height: 16)

        divider.frame = CGRect(
            x: 0, y: totalH - Self.headerHeight, width: w, height: highContrast ? 1 : 0.5)

        let listH = totalH - Self.headerHeight
        scrollView.frame = NSRect(x: 0, y: 0, width: w, height: listH)
        emptyLabel.stringValue = loading ? "Loading tabs\u{2026}" : "No open tabs found."
        emptyLabel.isHidden = !nextTabs.isEmpty
        emptyLabel.frame = NSRect(x: 12, y: (listH - 16) / 2, width: w - 24, height: 16)

        let th = Settings.shared.theme
        let sig =
            "\(nextTabs.map { "\($0.id)|\($0.title)|\($0.active)|\($0.audible)" }.joined(separator: ";"))#\(duplicateIDs.sorted())#\(sleepingIDs.sorted())#\(th.light)#\(highContrast)"
        if sig == lastRowsSignature {
            let w = bounds.width > 0 ? bounds.width : Self.popoverWidth
            let docH = max(scrollView.bounds.height, CGFloat(tabs.count) * Self.rowHeight + 12)
            if listDoc.frame.size != NSSize(width: w, height: docH) {
                listDoc.frame.size = NSSize(width: w, height: docH)
            }
            for row in rowViews where row.frame.width != w - 12 {
                row.frame.size.width = w - 12
            }
        } else {
            lastRowsSignature = sig
            rebuildRows()
        }
        syncFocusRings()
    }

    private func rebuildRows() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = []
        let w = bounds.width > 0 ? bounds.width : Self.popoverWidth
        let docH = max(scrollView.bounds.height, CGFloat(tabs.count) * Self.rowHeight + 12)
        listDoc.frame = NSRect(x: 0, y: 0, width: w, height: docH)
        let ink = canvas?.ink ?? .white
        let light = Settings.shared.theme.light

        for (i, tab) in tabs.enumerated() {
            let y = docH - 6 - CGFloat(i + 1) * Self.rowHeight
            let row = TabDrawerRowView(
                frame: NSRect(x: 6, y: y, width: w - 12, height: Self.rowHeight),
                tab: tab,
                isDuplicate: duplicateIDs.contains(tab.id),
                isSleeping: sleepingIDs.contains(tab.id),
                ink: ink,
                light: light)
            row.onActivate = { [weak self] in
                guard let self else { return }
                self.selectedIndex = i
                self.onActivateTab?(tab)
            }
            row.onPopOut = { [weak self] in
                guard let self else { return }
                self.selectedIndex = i
                self.onPopOutTab?(tab)
            }
            row.onClose = { [weak self] in
                guard let self else { return }
                self.selectedIndex = i
                self.onCloseTab?(tab)
            }
            row.setHighlighted(focusZone == .list && i == selectedIndex)
            listDoc.addSubview(row)
            rowViews.append(row)
        }
        if let firstRow = rowViews.first {
            listDoc.scroll(NSPoint(x: 0, y: max(0, firstRow.frame.maxY - scrollView.bounds.height + 6)))
        }
    }

    func paintTheme() {
        let th = Settings.shared.theme
        let light = th.light
        let ink = th.ink
        machine(
            contentView, th,
            system: {
                if #available(macOS 26.0, *) { return panelView is NSGlassEffectView }
                return false
            }())
        headerTitle.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        emptyLabel.textColor = ink.withAlphaComponent(Tokens.inkSecondary)
        let amber = Tokens.semanticText(named: "Orange", light: light)
        let green = Tokens.semanticText(named: "Green", light: light)
        closeDupesBtn.ground = amber.withAlphaComponent(0.14)
        closeDupesBtn.contentTintColor = amber
        closeDupesBtn.attributedTitle = NSAttributedString(
            string: "Close Dupes",
            attributes: [.font: Tokens.font((10.5, .semibold, 0)), .foregroundColor: amber])
        sleepIdleBtn.ground = green.withAlphaComponent(0.14)
        sleepIdleBtn.contentTintColor = green
        sleepIdleBtn.attributedTitle = NSAttributedString(
            string: "Sleep Idle",
            attributes: [.font: Tokens.font((10.5, .semibold, 0)), .foregroundColor: green])
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
        divider.backgroundColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.10).cgColor
        divider.frame.size.height = highContrast ? 1 : 0.5
        lastRowsSignature = nil
        rebuildRows()
        syncFocusRings()
    }

    private func syncFocusRings() {
        for (i, row) in rowViews.enumerated() {
            row.setHighlighted(focusZone == .list && i == selectedIndex)
        }
        let ringW = Tokens.focusRing
        closeDupesBtn.layer?.borderWidth = focusZone == .closeDupes ? ringW : (highContrast ? 1 : 0)
        closeDupesBtn.layer?.borderColor =
            focusZone == .closeDupes ? Tokens.accent.cgColor : (canvas?.ink.withAlphaComponent(0.50).cgColor)
        sleepIdleBtn.layer?.borderWidth = focusZone == .sleepIdle ? ringW : (highContrast ? 1 : 0)
        sleepIdleBtn.layer?.borderColor =
            focusZone == .sleepIdle ? Tokens.accent.cgColor : (canvas?.ink.withAlphaComponent(0.50).cgColor)
    }

    func moveSelection(_ delta: Int) {
        guard !tabs.isEmpty else { return }
        focusZone = .list
        let prev = selectedIndex
        selectedIndex = min(max(selectedIndex + delta, 0), tabs.count - 1)
        syncFocusRings()
        if rowViews.indices.contains(selectedIndex) {
            listDoc.scrollToVisible(rowViews[selectedIndex].frame.insetBy(dx: 0, dy: -6))
        }
        if prev != selectedIndex {
            haptic(.pass)
            announce(tabs[selectedIndex].title)
        }
    }

    func cycleFocus(reverse: Bool = false) {
        var order: [FocusZone] = [.list]
        if closeDupesBtn.isEnabled { order.append(.closeDupes) }
        if !sleepIdleBtn.isHidden && sleepIdleBtn.isEnabled { order.append(.sleepIdle) }
        guard let idx = order.firstIndex(of: focusZone) else {
            focusZone = .list
            syncFocusRings()
            return
        }
        let nextIdx = reverse ? (idx - 1 + order.count) % order.count : (idx + 1) % order.count
        focusZone = order[nextIdx]
        syncFocusRings()
        switch focusZone {
        case .list:
            if tabs.indices.contains(selectedIndex) { announce(tabs[selectedIndex].title) }
        case .closeDupes:
            announce("Close duplicate tabs")
        case .sleepIdle:
            announce("Sleep idle tabs, optional Chromium extension")
        }
    }

    func markSleeping(_ ids: [String]) {
        sleepingIDs.formUnion(ids)
        lastRowsSignature = nil
        rebuildRows()
        syncFocusRings()
    }

    func triggerCloseDupes() {
        let dupes = tabs.filter { duplicateIDs.contains($0.id) }
        guard !dupes.isEmpty else { return }
        onCloseDupes?(dupes)
    }

    func triggerSleepIdle() {
        let idleIDs = Set(findIdleTabIDs(in: tabs))
        let idleTabs = tabs.filter { idleIDs.contains($0.id) }
        onSleepIdle?(idleTabs)
    }

    func handleKeyEvent(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch Int(e.keyCode) {
        case kVK_Escape:
            onDismiss?()
            return true
        case kVK_UpArrow:
            moveSelection(-1)
            return true
        case kVK_DownArrow:
            moveSelection(1)
            return true
        case kVK_Tab:
            cycleFocus(reverse: mods.contains(.shift))
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            switch focusZone {
            case .list:
                guard tabs.indices.contains(selectedIndex) else { return true }
                let tab = tabs[selectedIndex]
                if mods.contains(.command) {
                    onPopOutTab?(tab)
                } else {
                    onActivateTab?(tab)
                }
            case .closeDupes:
                triggerCloseDupes()
            case .sleepIdle:
                triggerSleepIdle()
            }
            return true
        case kVK_Delete, kVK_ForwardDelete:
            if focusZone == .list, tabs.indices.contains(selectedIndex) {
                onCloseTab?(tabs[selectedIndex])
                return true
            }
            return false
        default:
            return false
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKeyEvent(event) { super.keyDown(with: event) }
    }

    private func announce(_ text: String) {
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private final class TabDrawerRuntime {
    weak var owner: CanvasView?
    var popover: TabDrawerPopover?
    var fetchGen = 0
    var openCam: Camera?
    var openBoundsSize: CGSize = .zero
    var openFullID: CGWindowID?
    var openSplitPair: SplitPair?
    var openPageID: CGWindowID?
    var spaceObserver: NSObjectProtocol?
    init(owner: CanvasView) { self.owner = owner }
    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }
}

private var tabDrawerRuntimes: [ObjectIdentifier: TabDrawerRuntime] = [:]

extension CanvasView {
    #if HOOKS
        /// Injectable synchronous tabs provider for offscreen TabDrawer tests.
        static var testTabDrawerProvider: ((Tile) -> [BrowserTab])?
    #endif

    private func tabDrawerRuntime() -> TabDrawerRuntime {
        tabDrawerRuntimes = tabDrawerRuntimes.filter { $0.value.owner != nil }
        let key = ObjectIdentifier(self)
        if let rt = tabDrawerRuntimes[key] { return rt }
        let rt = TabDrawerRuntime(owner: self)
        tabDrawerRuntimes[key] = rt
        return rt
    }

    var tabDrawerPopover: TabDrawerPopover? { tabDrawerRuntime().popover }
    var isTabDrawerOpen: Bool { tabDrawerRuntime().popover != nil }

    /// Opens (or toggles closed) the anchored Tab Drawer popover for `tile` in CanvasView coordinates.
    /// Fetches open tabs strictly on-click (0 idle polling timers).
    func toggleTabDrawer(for tile: Tile, anchorViewRect: CGRect? = nil) {
        let rt = tabDrawerRuntime()
        if let existing = rt.popover, existing.tileID == tile.id {
            closeTabDrawer()
            return
        }
        openTabDrawer(for: tile, anchorViewRect: anchorViewRect)
    }

    func openTabDrawer(for tile: Tile, anchorViewRect: CGRect? = nil) {
        // Never expose tab titles/URLs of concealed or closing tiles.
        guard tiles[tile.id] === tile, !tile.closing, !isConcealed(tile), tile.paused != .concealed else { return }
        let rawResponder = window?.firstResponder
        let prevResponder: NSResponder? =
            if let tv = rawResponder as? NSTextView, tv.isFieldEditor, let owner = tv.delegate as? NSResponder {
                owner
            } else {
                rawResponder
            }
        if inside != nil { leaveTile(why: "tabDrawer") }
        endRename(commit: true)
        closeNewWindowPopover(animated: false)
        dismissQuickPeek(animated: false)
        dismissWipeCompare()
        if isCutoutCropActive { cancelCutoutCrop() }
        closeTabDrawer(animated: false, restoreFocus: false)
        let rt = tabDrawerRuntime()
        rt.fetchGen += 1
        let gen = rt.fetchGen

        let tileViewRect = cam.toView(tile.layer.frame)
        let defaultAnchor = CGRect(
            x: tileViewRect.maxX - 44, y: tileViewRect.maxY, width: 40, height: CanvasView.header)
        let anchor = anchorViewRect ?? defaultAnchor
        let title = tileNames[String(tile.id)] ?? tile.tabTitle ?? tile.window?.title ?? "Window"
        let bundle = tile.app?.bundleIdentifier

        var initialTabs: [BrowserTab] = []
        #if HOOKS
            if let hooked = CanvasView.testTabDrawerProvider?(tile) {
                initialTabs = hooked
            }
        #endif
        if initialTabs.isEmpty, BrowserRegistry.shared.isBridgeConnected {
            initialTabs = BrowserRegistry.shared.bridgeTabs(
                forWindowID: tile.id, title: tile.window?.title ?? title, bundleID: bundle)
        }

        let popover = TabDrawerPopover(
            canvas: self, tileID: tile.id, windowTitle: title, bundleID: bundle,
            anchorViewRect: anchor, initialTabs: initialTabs, previousResponder: prevResponder)
        popover.onActivateTab = { [weak self, weak tile] tab in
            guard let self, let tile else { return }
            self.closeTabDrawer(animated: true, restoreFocus: false)
            self.jump(to: tile)
            if let pid = tile.pid {
                let ax = tile.ax
                let bid = tile.app?.bundleIdentifier
                axQueue.async {
                    _ = BrowserRegistry.shared.activateTab(tab, ax: ax, pid: pid, bundleID: bid)
                }
            }
        }
        popover.onPopOutTab = { [weak self, weak tile] tab in
            guard let self, let tile else { return }
            self.popOutTabFromDrawer(tab, from: tile)
        }
        popover.onCloseTab = { [weak self] tab in
            self?.closeTabFromDrawer(tab)
        }
        popover.onCloseDupes = { [weak self] dupes in
            self?.closeDuplicateTabsFromDrawer(dupes)
        }
        popover.onSleepIdle = { [weak self] idleTabs in
            self?.sleepIdleTabsFromDrawer(idleTabs)
        }
        popover.onDismiss = { [weak self] in
            self?.closeTabDrawer()
        }

        popover.layer?.zPosition = 7
        addSubview(popover)
        rt.openCam = cam
        rt.openBoundsSize = bounds.size
        rt.openFullID = full?.id
        rt.openSplitPair = splitPair
        rt.openPageID = page?.id
        rt.popover = popover
        if rt.spaceObserver == nil {
            rt.spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, self.window?.isOnActiveSpace == false else { return }
                self.closeTabDrawer(animated: false, restoreFocus: false)
            }
        }
        window?.makeFirstResponder(popover)

        popover.alphaValue = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.time(0.14)
            $0.timingFunction = easeOut
            popover.animator().alphaValue = 1
        }
        if !calm, let l = popover.layer {
            // Scale around the anchored corner (top-right when opening below trigger; bottom-right when flipped above).
            let ax = l.bounds.width
            let ay = popover.flippedAbove ? 0 : l.bounds.height
            let s: CGFloat = 0.95
            var t = CATransform3DMakeTranslation(ax * (1 - s), ay * (1 - s), 0)
            t = CATransform3DScale(t, s, s, 1)
            let a = Tokens.spring("transform", Tokens.panelOpen)
            a.fromValue = NSValue(caTransform3D: t)
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            l.add(a, forKey: "open")
        }
        NSAccessibility.post(
            element: popover, notification: .announcementRequested,
            userInfo: [
                .announcement: "Tabs for \(title), \(initialTabs.count) tabs",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])

        // If no instant bridge/hook tabs were available, query Accessibility strictly once on-click off-main.
        if initialTabs.isEmpty, let pid = tile.pid {
            let ax = tile.ax
            let rawTitle = tile.window?.title ?? ""
            let wid = tile.id
            axQueue.async { [weak self] in
                let fetched = BrowserRegistry.shared.tabs(
                    for: wid, windowTitle: rawTitle, ax: ax, pid: pid, bundleID: bundle)
                DispatchQueue.main.async {
                    guard let self, self.tabDrawerRuntime().fetchGen == gen,
                        let active = self.tabDrawerRuntime().popover, active.tileID == wid,
                        let t = self.tiles[wid], !t.closing, !self.isConcealed(t), t.paused != .concealed
                    else { return }
                    active.applyTabs(fetched, loading: false)
                }
            }
        }
    }

    /// Dismisses the Tab Drawer when its tile closes/conceals, focus/split/page mode changes, or the camera moves away.
    func syncTabDrawer() {
        let rt = tabDrawerRuntime()
        guard let pop = rt.popover else { return }
        guard let tile = tiles[pop.tileID], !tile.closing, !isConcealed(tile), tile.paused != .concealed,
            full?.id == rt.openFullID,
            splitPair == rt.openSplitPair,
            page?.id == rt.openPageID
        else {
            closeTabDrawer(animated: false, restoreFocus: false)
            return
        }
        if bounds.size != rt.openBoundsSize {
            rt.openBoundsSize = bounds.size
            rt.openCam = cam
            pop.applyTabs(pop.tabs, loading: pop.isLoading)
        } else if let openCam = rt.openCam, !cam.near(openCam) {
            closeTabDrawer(animated: false, restoreFocus: false)
        }
    }

    private func popOutTabFromDrawer(_ tab: BrowserTab, from parent: Tile) {
        let beside = CGPoint(
            x: parent.layer.position.x + parent.layer.bounds.width + Tokens.fillGap,
            y: parent.layer.position.y)
        if let url = pageLink(tab.url) {
            openURLInBrowser(url, browserID: parent.app?.bundleIdentifier, incognito: parent.incognito, at: beside)
            if tab.id.hasPrefix("ext:"), BrowserRegistry.shared.isBridgeConnected {
                _ = BrowserRegistry.shared.closeBridgeTab(tab)
            }
            haptic(.land)
            if let pop = tabDrawerPopover {
                let remaining = pop.tabs.filter { $0.id != tab.id }
                if remaining.count <= 1 {
                    closeTabDrawer()
                } else {
                    pop.applyTabs(remaining)
                }
            }
            showToast("Popped out tab to new window")
        } else {
            showToast("Tab address unavailable to pop out.")
        }
    }

    private func closeTabFromDrawer(_ tab: BrowserTab) {
        if tab.id.hasPrefix("ext:"), BrowserRegistry.shared.isBridgeConnected {
            _ = BrowserRegistry.shared.closeBridgeTab(tab)
            haptic(.press)
            if let pop = tabDrawerPopover {
                let remaining = pop.tabs.filter { $0.id != tab.id }
                if remaining.isEmpty {
                    closeTabDrawer()
                } else {
                    pop.applyTabs(remaining)
                }
            }
        } else {
            haptic(.limit)
            showToast("Closing individual tabs requires the optional browser extension.")
        }
    }

    private func closeDuplicateTabsFromDrawer(_ dupes: [BrowserTab]) {
        guard !dupes.isEmpty else { return }
        if BrowserRegistry.shared.isBridgeConnected {
            var closedIDs = Set<String>()
            for tab in dupes where tab.id.hasPrefix("ext:") {
                if BrowserRegistry.shared.closeBridgeTab(tab) {
                    closedIDs.insert(tab.id)
                }
            }
            if !closedIDs.isEmpty {
                haptic(.snap)
                if let pop = tabDrawerPopover {
                    let remaining = pop.tabs.filter { !closedIDs.contains($0.id) }
                    if remaining.count <= 1 {
                        closeTabDrawer()
                    } else {
                        pop.applyTabs(remaining)
                    }
                }
                showToast("Closed \(closedIDs.count) duplicate tab\(closedIDs.count == 1 ? "" : "s")")
                return
            }
        }
        // Safe non-destructive feedback when optional extension bridge is not connected.
        haptic(.change)
        showToast(
            "Found \(dupes.count) duplicate tab\(dupes.count == 1 ? "" : "s"). Connect the optional browser extension to close them automatically."
        )
    }

    private func sleepIdleTabsFromDrawer(_ idleTabs: [BrowserTab]) {
        guard BrowserRegistry.shared.isBridgeConnected else {
            haptic(.limit)
            showToast("Needs Chukki Chromium extension")
            return
        }
        guard !idleTabs.isEmpty else {
            showToast("No idle tabs to sleep.")
            return
        }
        var discardedIDs: [String] = []
        for tab in idleTabs where tab.id.hasPrefix("ext:") {
            if BrowserRegistry.shared.discardBridgeTab(tab) {
                discardedIDs.append(tab.id)
            }
        }
        guard !discardedIDs.isEmpty else {
            haptic(.limit)
            showToast("No eligible extension tabs to sleep.")
            return
        }
        tabDrawerPopover?.markSleeping(discardedIDs)
        haptic(.snap)
        showToast("Put \(discardedIDs.count) idle tab\(discardedIDs.count == 1 ? "" : "s") to sleep")
    }

    /// Closes the Tab Drawer popover (called on pan/zoom start, click-outside, or Escape) and restores prior focus.
    func closeTabDrawer(animated: Bool = true, restoreFocus: Bool = true) {
        let rt = tabDrawerRuntime()
        guard let pop = rt.popover else { return }
        rt.popover = nil
        rt.openCam = nil
        rt.openBoundsSize = .zero
        rt.openFullID = nil
        rt.openSplitPair = nil
        rt.openPageID = nil
        rt.fetchGen += 1
        let prev = pop.previousResponder
        if restoreFocus {
            if let prev, let v = prev as? NSView, v.window === window, !v.isHiddenOrHasHiddenAncestor {
                window?.makeFirstResponder(v)
            } else {
                window?.makeFirstResponder(self)
            }
        }
        if animated, !calm {
            if let l = pop.layer {
                let ax = l.bounds.width
                let ay = pop.flippedAbove ? 0 : l.bounds.height
                let s: CGFloat = 0.96
                var t = CATransform3DMakeTranslation(ax * (1 - s), ay * (1 - s), 0)
                t = CATransform3DScale(t, s, s, 1)
                let a = CABasicAnimation(keyPath: "transform")
                a.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? l.transform)
                a.toValue = NSValue(caTransform3D: t)
                a.duration = Tokens.panelClose
                a.timingFunction = easeOut
                a.fillMode = .forwards
                a.isRemovedOnCompletion = false
                l.add(a, forKey: "close")
            }
            var removed = false
            let finish: () -> Void = { [weak pop] in
                guard !removed else { return }
                removed = true
                pop?.removeFromSuperview()
            }
            NSAnimationContext.runAnimationGroup(
                {
                    $0.duration = Tokens.panelClose
                    $0.timingFunction = easeOut
                    pop.animator().alphaValue = 0
                }, completionHandler: finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.panelClose + 0.08, execute: finish)
        } else {
            pop.removeFromSuperview()
        }
    }

    /// Click-outside dismissal hook for CanvasView mouseDown. Returns true if click was consumed closing the drawer.
    func dismissTabDrawerIfClickOutside(_ viewPoint: CGPoint) -> Bool {
        guard let pop = tabDrawerPopover else { return false }
        if pop.frame.contains(viewPoint) { return false }
        closeTabDrawer()
        return true
    }
}
