// CloseConfirm: non-blocking multi-tab close confirmation pipeline and native glass Operate-mode confirmation sheet.
// Protects multi-tab browser windows from accidental loss while keeping standalone web apps (t.isWeb), single-tab
// windows, and disabled confirmation at zero friction.
import AppKit
import Carbon.HIToolbox

/// Outcome of probing how many tabs a browser window currently holds.
enum TabCountResult: Equatable {
    case exact(Int)  // Confirmed exact count (0, 1, 2...N)
    case atLeast(Int)  // Reached >= 2 tabs before the 120 ms deadline or 200-tab cap
    case unknown  // Unexposed Gecko tree, collapsed Arc sidebar, AX error, or timeout

    var requiresConfirmation: Bool {
        switch self {
        case .exact(let n): n >= CloseConfirmModel.minTabsToConfirm
        case .atLeast(let n): n >= CloseConfirmModel.minTabsToConfirm
        case .unknown: false
        }
    }

    var isMultiTab: Bool {
        switch self {
        case .exact(let n): n >= CloseConfirmModel.minTabsToConfirm
        case .atLeast(let n): n >= CloseConfirmModel.minTabsToConfirm
        case .unknown: false
        }
    }

    /// Descending row-sort priority: confirmed multi-tab counts highest, then single-tab windows, then unknown.
    var sortWeight: Int {
        switch self {
        case .atLeast(let n): n * 2 + 1
        case .exact(let n): n * 2
        case .unknown: 1
        }
    }
}

/// Immutable per-window summary rendered inside the confirmation sheet's context box.
struct CloseTargetSummary: Equatable {
    let id: CGWindowID
    let displayName: String
    let browserName: String
    let bundleID: String?
    let isWebApp: Bool
    let incognito: Bool
    let concealed: Bool
    let tabCount: TabCountResult
    let appIcon: NSImage?

    static func == (lhs: CloseTargetSummary, rhs: CloseTargetSummary) -> Bool {
        lhs.id == rhs.id && lhs.displayName == rhs.displayName && lhs.browserName == rhs.browserName
            && lhs.bundleID == rhs.bundleID && lhs.isWebApp == rhs.isWebApp && lhs.incognito == rhs.incognito
            && lhs.concealed == rhs.concealed && lhs.tabCount == rhs.tabCount
    }

    /// Standalone web apps never ask, regardless of probe outcome.
    var triggersConfirmation: Bool { !isWebApp && tabCount.requiresConfirmation }

    var pillText: String {
        if isWebApp { return Copy.CloseConfirm.pillWebApp }
        switch tabCount {
        case .exact(let n): return Copy.CloseConfirm.pillTabs(max(1, n))
        case .atLeast(let n): return Copy.CloseConfirm.pillAtLeast(n)
        case .unknown: return Copy.CloseConfirm.pillUnknown
        }
    }

    var usesDangerPill: Bool { !isWebApp && tabCount.isMultiTab }
}

/// Pure, testable decision and copy model for multi-tab close confirmation.
struct CloseConfirmModel: Equatable {
    static let minTabsToConfirm = 2
    static let maxVisibleRows = 4

    let needsConfirmation: Bool
    let headline: String
    let subtitle: String
    let confirmButtonTitle: String
    let rows: [CloseTargetSummary]
    let overflowCount: Int
    let isSingleWindow: Bool
    let hasPrivateWindow: Bool

    init(
        targets: [CloseTargetSummary],
        confirmEnabled: Bool = true,
        reopenShortcut: String = Copy.cap(Copy.key("reopen"))
    ) {
        let sorted = targets.enumerated().sorted { lhs, rhs in
            let lw = lhs.element.isWebApp ? -1 : lhs.element.tabCount.sortWeight
            let rw = rhs.element.isWebApp ? -1 : rhs.element.tabCount.sortWeight
            return lw != rw ? lw > rw : lhs.offset < rhs.offset
        }.map(\.element)

        self.rows = sorted
        self.overflowCount = max(0, sorted.count - Self.maxVisibleRows)
        self.isSingleWindow = sorted.count == 1
        self.hasPrivateWindow = sorted.contains(where: \.incognito)
        self.needsConfirmation = confirmEnabled && sorted.contains(where: \.triggersConfirmation)
        self.confirmButtonTitle = Copy.CloseConfirm.confirmButton(max(1, sorted.count))

        if sorted.count == 1, let only = sorted.first {
            switch only.tabCount {
            case .exact(let n):
                self.headline = Copy.CloseConfirm.singleKnown(n)
                self.subtitle =
                    only.incognito
                    ? Copy.CloseConfirm.privateSingleNote
                    : Copy.CloseConfirm.reopenNote(reopenShortcut)
            case .atLeast(let n):
                self.headline = Copy.CloseConfirm.singleAtLeast(n)
                self.subtitle =
                    only.incognito
                    ? Copy.CloseConfirm.privateSingleNote
                    : Copy.CloseConfirm.reopenNote(reopenShortcut)
            case .unknown:
                self.headline = Copy.CloseConfirm.singleUnknown(only.browserName)
                let tail =
                    only.incognito
                    ? Copy.CloseConfirm.privateSingleNote
                    : Copy.CloseConfirm.reopenNote(reopenShortcut)
                self.subtitle = "\(Copy.CloseConfirm.unknownSubtitle) \(tail)"
            }
            return
        }

        let anyWebApp = sorted.contains(where: \.isWebApp)
        var knownTabs = 0
        var unknownCount = 0
        var anyAtLeast = false
        for t in sorted where !t.isWebApp {
            switch t.tabCount {
            case .exact(let n): knownTabs += max(0, n)
            case .atLeast(let n):
                knownTabs += max(0, n)
                anyAtLeast = true
            case .unknown: unknownCount += 1
            }
        }

        if !anyWebApp, unknownCount == 0, knownTabs > 0 {
            self.headline =
                anyAtLeast
                ? Copy.CloseConfirm.multiAtLeast(windows: sorted.count, tabs: knownTabs)
                : Copy.CloseConfirm.multiKnown(windows: sorted.count, tabs: knownTabs)
        } else {
            self.headline = Copy.CloseConfirm.multiMixed(windows: sorted.count)
        }

        if unknownCount > 0 {
            if knownTabs > 0 {
                let base = Copy.CloseConfirm.multiUnknownDetail(knownTabs: knownTabs, unknownCount: unknownCount)
                self.subtitle =
                    hasPrivateWindow ? "\(base) \(Copy.CloseConfirm.privateMultiNote)" : base
            } else {
                let tail =
                    hasPrivateWindow
                    ? Copy.CloseConfirm.privateMultiNote
                    : Copy.CloseConfirm.reopenNote(reopenShortcut)
                self.subtitle = "\(Copy.CloseConfirm.unknownSubtitle) \(tail)"
            }
        } else {
            self.subtitle =
                hasPrivateWindow
                ? Copy.CloseConfirm.privateMultiNote
                : Copy.CloseConfirm.reopenNote(reopenShortcut)
        }
    }
}

/// Namespace for test hook injection so offscreen tests can exercise every branch deterministically without live AX.
enum CloseConfirm {
    #if HOOKS
        static var testTabCountProvider: ((Tile) -> TabCountResult)?
    #endif
}

// MARK: - Custom Controls

/// Theme-adaptive, keyboard-focusable checkbox aligned to the confirmation sheet's 4/8 pt footer grid.
final class CloseConfirmCheckbox: NSView {
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(isOn ? 1 : 0)
            paint(theme: currentTheme)
        }
    }
    var onToggle: ((Bool) -> Void)?

    private let box = CALayer()
    private let check = NSImageView()
    private let label: NSTextField
    private var currentTheme = Settings.shared.theme
    private var hovered = false, pressed = false

    init(title: String, theme: Theme) {
        self.currentTheme = theme
        self.label = textLabel(title, (12, .regular, 0), theme.ink(Tokens.inks(light: theme.light).secondary))
        super.init(frame: .zero)
        wantsLayer = true
        box.cornerRadius = 4
        box.cornerCurve = .continuous
        box.frame = CGRect(x: 0, y: 8, width: 14, height: 14)
        box.actions = Chrome.still("backgroundColor", "borderColor", "borderWidth", "transform", "opacity")
        layer!.addSublayer(box)

        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        check.imageAlignment = .alignCenter
        check.frame = NSRect(x: 1, y: 9, width: 12, height: 12)
        addSubview(check)

        let lw = label.fittingSize.width.rounded(.up)
        label.frame = NSRect(x: 20, y: 7, width: lw, height: 16)
        addSubview(label)
        frame = NSRect(x: 0, y: 0, width: 20 + lw + 4, height: 30)

        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(title)
        setAccessibilityValue(0)
        paint(theme: theme)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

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
        paint(theme: currentTheme)
    }
    override func mouseExited(with e: NSEvent) {
        hovered = false
        paint(theme: currentTheme)
    }
    private func applyPressedVisual(_ down: Bool) {
        if calm {
            box.opacity = down ? 0.6 : 1
            box.transform = CATransform3DIdentity
        } else {
            box.opacity = 1
            box.transform = down ? CATransform3DMakeScale(0.94, 0.94, 1) : CATransform3DIdentity
        }
    }
    override func mouseDown(with e: NSEvent) {
        pressed = true
        applyPressedVisual(true)
    }
    override func mouseDragged(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        if inside != pressed {
            pressed = inside
            applyPressedVisual(inside)
        }
    }
    override func mouseUp(with e: NSEvent) {
        let inside = pressed && bounds.contains(convert(e.locationInWindow, from: nil))
        pressed = false
        applyPressedVisual(false)
        if inside { toggle() }
    }
    override func accessibilityPerformPress() -> Bool {
        toggle()
        return true
    }

    func toggle() {
        isOn.toggle()
        haptic(.change)
        onToggle?(isOn)
    }

    func paint(theme th: Theme) {
        currentTheme = th
        let secondary = Tokens.inks(light: th.light).secondary
        label.textColor = th.ink(hovered ? Tokens.inkPrimary : secondary)
        if isOn {
            box.backgroundColor = Tokens.accentFill(self)
            box.borderWidth = 0
            box.borderColor = nil
            check.isHidden = false
            check.contentTintColor = NSColor(cgColor: Tokens.onAccent(self)) ?? .white
        } else {
            box.backgroundColor = th.ink(hovered ? 0.10 : 0.04).cgColor
            box.borderWidth = highContrast ? 1.25 : 1
            box.borderColor = th.ink(highContrast ? 0.55 : hovered ? 0.45 : 0.30).cgColor
            check.isHidden = true
        }
    }
}

/// First-responder view inside the confirmation sheet so Escape, bare Return (Cancel), Cmd-Return (Confirm), Tab, and
/// Space are handled reliably whether focus lives on the sheet or on CanvasView.
final class CloseConfirmPanelView: NSView {
    var onKey: ((NSEvent) -> Bool)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with e: NSEvent) {
        if onKey?(e) == true { return }
        super.keyDown(with: e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let code = Int(e.keyCode)
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if code == kVK_Escape || ((code == kVK_Return || code == kVK_ANSI_KeypadEnter) && mods == .command) {
            if onKey?(e) == true { return true }
        }
        return super.performKeyEquivalent(with: e)
    }
}

// MARK: - Confirmation Sheet Controller

final class CloseConfirmController: NSObject {
    enum FocusTarget: Int, CaseIterable {
        case dontAsk = 0
        case cancel = 1
        case confirm = 2
    }

    unowned let canvas: CanvasView
    let model: CloseConfirmModel
    let targets: [Tile]
    let panel: NSView
    let panelView: CloseConfirmPanelView

    private(set) var focused: FocusTarget = .cancel
    private(set) var dontAskAgain = false

    private let headerIconBox = NSView()
    private var headerIconWellLayer: CALayer?
    private var headerSymbolView: NSImageView?
    private var headerBadgeLayer: CALayer?

    private let headlineField: NSTextField
    private let subtitleField: NSTextField
    private let contextBox = NSView()
    private var rowDividers: [CALayer] = []
    private var rowTitleFields: [NSTextField] = []
    private var rowFallbackIcons: [NSImageView] = []
    private var rowPills: [(container: NSView, label: NSTextField, danger: Bool)] = []
    private var overflowField: NSTextField?

    let checkbox: CloseConfirmCheckbox
    let cancelButton: Press
    let confirmButton: Press
    private let focusRing = CALayer()
    private var cancelHovered = false
    private var currentTheme: Theme
    private let onConfirm: (() -> Void)?

    init(canvas: CanvasView, model: CloseConfirmModel, targets: [Tile], onConfirm: (() -> Void)? = nil) {
        self.canvas = canvas
        self.model = model
        self.targets = targets
        self.onConfirm = onConfirm
        let th = Settings.shared.theme
        self.currentTheme = th

        let pad: CGFloat = 24
        let bottomPad: CGFloat = 20
        let panelW = min(420, max(320, canvas.bounds.width - 32))
        let innerW = panelW - pad * 2
        let textX = pad + 40 + 14
        let textW = panelW - pad - textX

        // Measure wrapping headline & subtitle cleanly before allocating the glass panel.
        let headline = Self.wrappingLabel(
            model.headline, face: Tokens.sheetTitle, color: th.ink(Tokens.inkPrimary), width: textW, maxLines: 2)
        let subtitle = Self.wrappingLabel(
            model.subtitle, face: Tokens.body, color: th.ink(Tokens.inks(light: th.light).secondary), width: textW,
            maxLines: 3)
        self.headlineField = headline
        self.subtitleField = subtitle

        let headerTextH = headline.frame.height + 4 + subtitle.frame.height
        let headerH = max(40, headerTextH)

        let visibleRows = Array(model.rows.prefix(CloseConfirmModel.maxVisibleRows))
        let rowH: CGFloat = 36
        let overflowH: CGFloat = model.overflowCount > 0 ? 28 : 0
        let boxH = CGFloat(visibleRows.count) * rowH + overflowH

        // Footer controls: measure single-line capsule buttons so labels never wrap.
        self.checkbox = CloseConfirmCheckbox(title: Copy.CloseConfirm.dontAskAgain, theme: th)
        self.cancelButton = Press(title: Copy.CloseConfirm.cancel) {}
        self.confirmButton = Press(title: model.confirmButtonTitle) {}

        let cancelW = Self.capsuleWidth(for: Copy.CloseConfirm.cancel, font: Tokens.font((13, .medium, 0)))
        let confirmW = Self.capsuleWidth(for: model.confirmButtonTitle, font: Tokens.font((13, .semibold, 0)))
        let buttonsW = cancelW + 8 + confirmW
        let stackedFooter = checkbox.frame.width + 16 + buttonsW > innerW
        let footerH: CGFloat = stackedFooter ? 30 + 10 + 30 : 30

        let totalH = (pad + headerH + 16 + boxH + 16 + footerH + bottomPad).rounded(.up)
        let (glassPanel, content) = glass(NSSize(width: panelW, height: totalH), radius: Tokens.Radius.sheet)
        self.panel = glassPanel
        self.panelView = CloseConfirmPanelView(frame: content.bounds)
        self.panelView.wantsLayer = true
        self.panelView.autoresizingMask = [.width, .height]
        content.addSubview(panelView)

        super.init()

        panel.setAccessibilityRole(.sheet)
        panel.setAccessibilityLabel(model.headline)

        // 1. Header (icon + headline + subtitle)
        let headerTop = totalH - pad
        let iconY = (headerTop - 40).rounded()
        headerIconBox.frame = NSRect(x: pad, y: iconY, width: 40, height: 40)
        headerIconBox.wantsLayer = true
        buildHeaderIcon(theme: th)
        panelView.addSubview(headerIconBox)

        let textBlockTop = headerTop - max(0, (headerH - headerTextH) / 2).rounded()
        headline.frame = NSRect(
            x: textX, y: (textBlockTop - headline.frame.height).rounded(), width: textW, height: headline.frame.height)
        subtitle.frame = NSRect(
            x: textX, y: (headline.frame.minY - 4 - subtitle.frame.height).rounded(), width: textW,
            height: subtitle.frame.height)
        panelView.addSubview(headline)
        panelView.addSubview(subtitle)

        // 2. Compact Window Context Box
        let boxY = (headerTop - headerH - 16 - boxH).rounded()
        contextBox.frame = NSRect(x: pad, y: boxY, width: innerW, height: boxH)
        contextBox.wantsLayer = true
        contextBox.layer!.cornerRadius = 10
        contextBox.layer!.cornerCurve = .continuous
        contextBox.layer!.masksToBounds = true
        buildContextRows(visibleRows, width: innerW, rowH: rowH, overflowH: overflowH, theme: th)
        panelView.addSubview(contextBox)

        // 3. Footer (Don't ask again + Cancel + Close Window)
        let buttonsY = bottomPad
        confirmButton.frame = NSRect(x: panelW - pad - confirmW, y: buttonsY, width: confirmW, height: 30)
        cancelButton.frame = NSRect(x: confirmButton.frame.minX - 8 - cancelW, y: buttonsY, width: cancelW, height: 30)
        if stackedFooter {
            checkbox.frame.origin = NSPoint(x: pad, y: buttonsY + 30 + 10)
        } else {
            checkbox.frame.origin = NSPoint(x: pad, y: buttonsY)
        }

        configureButtons(theme: th)
        checkbox.onToggle = { [weak self] on in self?.dontAskAgain = on }

        panelView.addSubview(checkbox)
        panelView.addSubview(cancelButton)
        panelView.addSubview(confirmButton)

        // Focus ring sits above footer controls so Tab navigation is unmistakably clear.
        focusRing.cornerCurve = .continuous
        focusRing.backgroundColor = nil
        focusRing.actions = Chrome.still("position", "bounds", "cornerRadius", "borderColor", "borderWidth")
        panelView.layer!.addSublayer(focusRing)

        panelView.onKey = { [weak self] e in self?.handleKeyDown(e) ?? false }
        paint(theme: th)
        updateFocusRing()
    }

    private func buildHeaderIcon(theme th: Theme) {
        if model.isSingleWindow, let only = model.rows.first {
            if let icon = only.appIcon {
                let iv = NSImageView(frame: NSRect(x: 0, y: 4, width: 36, height: 36))
                iv.image = icon
                iv.imageScaling = .scaleProportionallyUpOrDown
                headerIconBox.addSubview(iv)
            } else {
                let well = CALayer()
                well.frame = CGRect(x: 0, y: 4, width: 36, height: 36)
                well.cornerRadius = 9
                well.cornerCurve = .continuous
                headerIconBox.layer!.addSublayer(well)
                headerIconWellLayer = well

                let sym = NSImageView(frame: NSRect(x: 0, y: 4, width: 36, height: 36))
                sym.image = NSImage(
                    systemSymbolName: only.incognito ? "eyeglasses" : "macwindow", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
                sym.imageAlignment = .alignCenter
                headerIconBox.addSubview(sym)
                headerSymbolView = sym
            }

            // Crisp 16x16 destructive badge anchored bottom-right over the browser icon with a subtle hairline ring.
            let badge = CALayer()
            badge.frame = CGRect(x: 23, y: 1, width: 16, height: 16)
            badge.cornerRadius = 8
            badge.borderWidth = 1
            headerIconBox.layer!.addSublayer(badge)
            headerBadgeLayer = badge

            let mark = NSImageView(frame: NSRect(x: 23, y: 1, width: 16, height: 16))
            mark.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8.5, weight: .bold))
            mark.imageAlignment = .alignCenter
            mark.contentTintColor = .white
            headerIconBox.addSubview(mark)
        } else {
            let well = CALayer()
            well.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
            well.cornerRadius = 10
            well.cornerCurve = .continuous
            headerIconBox.layer!.addSublayer(well)
            headerIconWellLayer = well

            let sym = NSImageView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
            sym.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
            sym.imageAlignment = .alignCenter
            headerIconBox.addSubview(sym)
            headerSymbolView = sym
        }
    }

    private func buildContextRows(
        _ rows: [CloseTargetSummary], width: CGFloat, rowH: CGFloat, overflowH: CGFloat, theme th: Theme
    ) {
        let totalH = CGFloat(rows.count) * rowH + overflowH
        let pillFont = Tokens.font((11, .semibold, 0))

        for (i, row) in rows.enumerated() {
            let y = totalH - CGFloat(i + 1) * rowH
            let rowView = NSView(frame: NSRect(x: 0, y: y, width: width, height: rowH))
            rowView.wantsLayer = true
            rowView.setAccessibilityElement(true)
            rowView.setAccessibilityRole(.staticText)
            rowView.setAccessibilityLabel("\(row.displayName), \(row.pillText)")

            // Leading 16x16 app icon or incognito symbol.
            let iconView = NSImageView(frame: NSRect(x: 12, y: 10, width: 16, height: 16))
            iconView.imageAlignment = .alignCenter
            if row.incognito {
                iconView.image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
                rowFallbackIcons.append(iconView)
            } else if let appIcon = row.appIcon {
                iconView.image = appIcon
                iconView.imageScaling = .scaleProportionallyUpOrDown
            } else {
                iconView.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
                rowFallbackIcons.append(iconView)
            }
            rowView.addSubview(iconView)

            // Trailing tabular capsule pill.
            let pillText = row.pillText
            let pillLabel = NSTextField(labelWithString: pillText)
            pillLabel.font = pillFont
            pillLabel.alignment = .center
            pillLabel.usesSingleLineMode = true
            let pillTextW = (pillText as NSString).size(withAttributes: [.font: pillFont]).width.rounded(.up)
            let pillW = pillTextW + 16
            let pillBox = NSView(frame: NSRect(x: width - 12 - pillW, y: 8, width: pillW, height: 20))
            pillBox.wantsLayer = true
            pillBox.layer!.cornerRadius = 10
            pillBox.layer!.cornerCurve = .continuous
            pillLabel.frame = NSRect(x: 0, y: 3, width: pillW, height: 14)
            pillBox.addSubview(pillLabel)
            rowView.addSubview(pillBox)
            rowPills.append((pillBox, pillLabel, row.usesDangerPill))

            // Middle window title (already privacy-masked for concealed windows).
            let titleX: CGFloat = 36
            let titleW = max(24, pillBox.frame.minX - 8 - titleX)
            let titleField = textLabel(row.displayName, Tokens.body, th.ink(Tokens.inkPrimary))
            titleField.usesSingleLineMode = true
            titleField.frame = NSRect(x: titleX, y: 9, width: titleW, height: 18)
            rowView.addSubview(titleField)
            rowTitleFields.append(titleField)

            contextBox.addSubview(rowView)

            // Hairline divider between rows (and before overflow footer).
            if i < rows.count - 1 || overflowH > 0 {
                let div = CALayer()
                div.frame = CGRect(x: 12, y: y, width: width - 24, height: Tokens.hairline)
                div.actions = Chrome.still("backgroundColor")
                contextBox.layer!.addSublayer(div)
                rowDividers.append(div)
            }
        }

        if model.overflowCount > 0 {
            let more = textLabel(
                Copy.CloseConfirm.moreWindows(model.overflowCount), (11, .medium, 0),
                th.ink(Tokens.inks(light: th.light).secondary))
            more.frame = NSRect(x: 12, y: 6, width: width - 24, height: 16)
            contextBox.addSubview(more)
            overflowField = more
        }
    }

    private func configureButtons(theme th: Theme) {
        cancelButton.isBordered = false
        cancelButton.press = true
        cancelButton.wantsLayer = true
        cancelButton.layer!.cornerCurve = .continuous
        cancelButton.layer!.cornerRadius = 15
        cancelButton.act = { [weak self] in self?.cancel() }
        // Cancel uses a translucent ink pill rather than an opaque Press.ground so hover never mixes opaque black.
        cancelButton.onHover = { [weak self] over in
            guard let self else { return }
            self.cancelHovered = over
            self.updateCancelFill(animated: true)
        }
        cancelButton.setAccessibilityLabel(Copy.CloseConfirm.cancel)

        confirmButton.isBordered = false
        confirmButton.press = true
        confirmButton.wantsLayer = true
        confirmButton.layer!.cornerCurve = .continuous
        confirmButton.layer!.cornerRadius = 15
        confirmButton.act = { [weak self] in self?.confirm() }
        confirmButton.setAccessibilityLabel(model.confirmButtonTitle)
    }

    private func updateCancelFill(animated: Bool) {
        guard let l = cancelButton.layer else { return }
        let target = currentTheme.ink(cancelHovered ? 0.16 : 0.10).cgColor
        if animated, !calm {
            let a = CABasicAnimation(keyPath: "backgroundColor")
            a.fromValue = l.presentation()?.backgroundColor ?? l.backgroundColor
            a.toValue = target
            a.duration = cancelHovered ? Tokens.hoverIn : Tokens.hoverOut
            a.timingFunction = easeOut
            l.backgroundColor = target
            l.add(a, forKey: "hover")
        } else {
            l.removeAnimation(forKey: "hover")
            l.backgroundColor = target
        }
    }

    func paint(theme th: Theme) {
        currentTheme = th
        let light = th.light
        let secondary = Tokens.inks(light: light).secondary
        let danger = Tokens.danger(light: light)
        let dangerFill = Tokens.dangerFill(light: light)

        Self.applyAttributedText(
            headlineField, text: model.headline, face: Tokens.sheetTitle, color: th.ink(Tokens.inkPrimary))
        Self.applyAttributedText(subtitleField, text: model.subtitle, face: Tokens.body, color: th.ink(secondary))

        if model.isSingleWindow {
            headerIconWellLayer?.backgroundColor = th.ink(0.08).cgColor
            headerIconWellLayer?.borderWidth = highContrast ? 1 : Tokens.hairline
            headerIconWellLayer?.borderColor = th.ink(highContrast ? 0.40 : 0.14).cgColor
            headerSymbolView?.contentTintColor = th.ink(secondary)
            headerBadgeLayer?.backgroundColor = dangerFill.cgColor
            headerBadgeLayer?.borderColor = th.ink(light ? 0.08 : 0.14).cgColor
        } else {
            headerIconWellLayer?.backgroundColor = danger.withAlphaComponent(0.14).cgColor
            headerIconWellLayer?.borderWidth = highContrast ? 1 : Tokens.hairline
            headerIconWellLayer?.borderColor = danger.withAlphaComponent(highContrast ? 0.55 : 0.24).cgColor
            headerSymbolView?.contentTintColor = danger
        }

        contextBox.layer?.backgroundColor = th.ink(0.055).cgColor
        contextBox.layer?.borderWidth = highContrast ? 1 : Tokens.hairline
        contextBox.layer?.borderColor = th.ink(highContrast ? 0.40 : 0.10).cgColor
        for div in rowDividers { div.backgroundColor = th.ink(highContrast ? 0.24 : 0.08).cgColor }
        for f in rowTitleFields { f.textColor = th.ink(Tokens.inkPrimary) }
        for iv in rowFallbackIcons { iv.contentTintColor = th.ink(secondary) }
        for pill in rowPills {
            if pill.danger {
                pill.container.layer?.backgroundColor = danger.withAlphaComponent(0.12).cgColor
                pill.container.layer?.borderWidth = highContrast ? 1 : 0
                pill.container.layer?.borderColor = danger.withAlphaComponent(0.55).cgColor
                pill.label.textColor = danger
            } else {
                pill.container.layer?.backgroundColor = th.ink(0.08).cgColor
                pill.container.layer?.borderWidth = highContrast ? 1 : 0
                pill.container.layer?.borderColor = th.ink(0.35).cgColor
                pill.label.textColor = th.ink(secondary)
            }
        }
        overflowField?.textColor = th.ink(secondary)

        checkbox.paint(theme: th)

        let cancelTitle = Self.buttonTitle(
            Copy.CloseConfirm.cancel, font: Tokens.font((13, .medium, 0)), color: th.ink(Tokens.inkPrimary))
        cancelButton.attributedTitle = cancelTitle
        cancelButton.layer?.borderWidth = highContrast ? 1 : 0
        cancelButton.layer?.borderColor = th.ink(0.45).cgColor
        updateCancelFill(animated: false)

        let confirmTitle = Self.buttonTitle(
            model.confirmButtonTitle, font: Tokens.font((13, .semibold, 0)), color: .white)
        confirmButton.attributedTitle = confirmTitle
        confirmButton.ground = dangerFill
        confirmButton.hoverInk = th.ink

        focusRing.borderWidth = highContrast ? 2.5 : 2
        focusRing.borderColor = Tokens.accent.withAlphaComponent(0.90).cgColor
    }

    private func updateFocusRing() {
        let targetFrame: CGRect
        let radius: CGFloat
        switch focused {
        case .cancel:
            targetFrame = cancelButton.frame.insetBy(dx: -3.5, dy: -3.5)
            radius = 18.5
        case .confirm:
            targetFrame = confirmButton.frame.insetBy(dx: -3.5, dy: -3.5)
            radius = 18.5
        case .dontAsk:
            targetFrame = CGRect(
                x: checkbox.frame.minX - 2, y: checkbox.frame.minY + 4, width: checkbox.frame.width + 2, height: 22)
            radius = 6
        }
        focusRing.frame = targetFrame
        focusRing.cornerRadius = radius
        cancelButton.setAccessibilityFocused(focused == .cancel)
        confirmButton.setAccessibilityFocused(focused == .confirm)
        checkbox.setAccessibilityFocused(focused == .dontAsk)
    }

    func moveFocus(_ delta: Int) {
        let all = FocusTarget.allCases
        let next = (focused.rawValue + delta + all.count) % all.count
        focused = all[next]
        updateFocusRing()
        haptic(.pass)
        let label: String =
            switch focused {
            case .cancel: Copy.CloseConfirm.cancel
            case .confirm: model.confirmButtonTitle
            case .dontAsk: Copy.CloseConfirm.dontAskAgain
            }
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [.announcement: label, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func handleKeyDown(_ e: NSEvent) -> Bool {
        let code = Int(e.keyCode)
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch code {
        case kVK_Escape:
            cancel()
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if mods == .command {
                confirm()
                return true
            }
            if mods.isEmpty {
                // Safe default: bare Return activates Cancel unless the user explicitly tabbed focus onto Close.
                if focused == .confirm { confirm() } else { cancel() }
                return true
            }
            return false
        case kVK_Tab:
            if mods == .shift {
                moveFocus(-1)
                return true
            }
            if mods.isEmpty {
                moveFocus(1)
                return true
            }
            return false
        case kVK_LeftArrow,
            kVK_UpArrow where mods.isEmpty:
            moveFocus(-1)
            return true
        case kVK_RightArrow,
            kVK_DownArrow where mods.isEmpty:
            moveFocus(1)
            return true
        case kVK_Space where mods.isEmpty:
            switch focused {
            case .cancel: cancel()
            case .confirm: confirm()
            case .dontAsk: checkbox.toggle()
            }
            return true
        default:
            return false
        }
    }

    func cancel() {
        // Never commit "Don't ask again" when cancelling.
        log("close: confirmation cancelled (\(targets.count) window(s))")
        canvas.closeModal(animated: true)
    }

    func confirm() {
        if dontAskAgain {
            Settings.shared.set(.confirmCloseMultiTab, false)
        }
        let alive = targets.filter { canvas.tiles[$0.id] === $0 && !$0.closing }
        log("close: confirmation accepted (\(alive.count) window(s), dontAskAgain=\(dontAskAgain))")
        canvas.closeModal(animated: true)
        onConfirm?()
        if !alive.isEmpty {
            canvas.closeAll(alive)
        }
    }

    private static func capsuleWidth(for title: String, font: NSFont) -> CGFloat {
        let w = (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        return max(72, w + 28)
    }

    private static func buttonTitle(_ title: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byClipping
        return NSAttributedString(
            string: title, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }

    private static func applyAttributedText(
        _ field: NSTextField, text: String, face: Tokens.Face, color: NSColor
    ) {
        let p = NSMutableParagraphStyle()
        p.alignment = .natural
        p.lineBreakMode = .byWordWrapping
        p.lineSpacing = face.size >= 16 ? 1 : 2
        var attrs: [NSAttributedString.Key: Any] = [
            .font: Tokens.font(face), .foregroundColor: color, .paragraphStyle: p,
        ]
        if face.tracking != 0 { attrs[.kern] = face.tracking }
        field.attributedStringValue = NSAttributedString(string: text, attributes: attrs)
    }

    private static func wrappingLabel(
        _ text: String, face: Tokens.Face, color: NSColor, width: CGFloat, maxLines: Int
    ) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.maximumNumberOfLines = maxLines
        field.preferredMaxLayoutWidth = width
        applyAttributedText(field, text: text, face: face, color: color)
        let size = field.sizeThatFits(NSSize(width: width, height: 400))
        field.frame = NSRect(x: 0, y: 0, width: width, height: max(ceil(face.size * 1.25), size.height.rounded(.up)))
        return field
    }
}

// MARK: - 3-Tier Non-Blocking Close Pipeline

extension CanvasView {
    /// Dedicated concurrent queue for close-confirmation AX probes so multi-window probes run in parallel across PIDs
    /// and never queue behind slow window staging or resizes on serial `axQueue`.
    private static let closeProbeQueue = DispatchQueue(
        label: "chukki.close.probe", qos: .userInteractive, attributes: .concurrent)

    private struct CloseProbeInput {
        let id: CGWindowID
        let pid: pid_t?
        let bundleID: String?
        let ax: AXUIElement?
        let cachedStrip: AXUIElement?
        let windowTitle: String
        let isPageFull: Bool
    }

    private final class CloseProbeCollector {
        let lock = NSLock()
        var results: [CGWindowID: TabCountResult]
        var strips: [CGWindowID: AXUIElement] = [:]
        var remaining: Int

        init(initial: [CGWindowID: TabCountResult], pending: Int) {
            self.results = initial
            self.remaining = pending
        }
    }

    func requestClose(_ t: Tile) {
        requestClose([t], onImmediateClose: nil)
    }

    /// Cancels all in-flight Tier 2 close-confirmation AX probes (on quit, Switcher dismiss, or sheet open).
    func cancelCloseProbes() {
        closeProbes.removeAll()
    }

    /// Routes every user-initiated close through a 3-tier non-blocking tab-count pipeline:
    /// - Tier 0 (0 ms sync): setting OFF or all targets are standalone web apps -> closeAll immediately.
    /// - Tier 1 (< 0.5 ms sync): `#if HOOKS` provider or connected ExtensionBridge (unambiguous titles).
    /// - Tier 2 (3-20 ms off-main, 120 ms hard cap): parallel AX tab-strip count on `closeProbeQueue`.
    func requestClose(_ ts: [Tile], onImmediateClose: (() -> Void)? = nil, onConfirm: (() -> Void)? = nil) {
        var seen = Set<CGWindowID>()
        let targets = ts.filter {
            $0.window != nil && !$0.closing && tiles[$0.id] === $0 && seen.insert($0.id).inserted
        }
        guard !targets.isEmpty else { return }

        // Coalesce rapid double-clicks on the same window(s) while an AX probe is already in flight.
        let targetIDs = Set(targets.map(\.id))
        if closeProbes.values.contains(where: { targetIDs.isSubset(of: $0) }) { return }

        func cancelOverlappingProbes() {
            for (k, ids) in closeProbes where !ids.isDisjoint(with: targetIDs) {
                closeProbes.removeValue(forKey: k)
            }
        }

        // Tier 0: 0 ms sync fast path — zero allocations, zero IPC. Keep disjoint in-flight probes intact.
        let confirmEnabled = Settings.shared.bool(.confirmCloseMultiTab)
        if !confirmEnabled || targets.allSatisfy(\.isWeb) {
            cancelOverlappingProbes()
            onImmediateClose?()
            onConfirm?()
            closeAll(targets)
            return
        }

        // Tier 1: synchronous in-memory resolution (test hook provider or ExtensionBridge when titles are unambiguous).
        var resolved: [CGWindowID: TabCountResult] = [:]
        var toProbe: [CloseProbeInput] = []
        let bridgeUp = BrowserRegistry.shared.isBridgeConnected
        var rawTitleCounts: [String: Int] = [:]
        if bridgeUp {
            for t in ordered where !t.isWeb {
                let raw = (t.window?.title ?? t.tabTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { rawTitleCounts[raw, default: 0] += 1 }
            }
        }

        for t in targets {
            if t.isWeb {
                resolved[t.id] = .exact(0)
                continue
            }
            #if HOOKS
                if let provider = CloseConfirm.testTabCountProvider {
                    resolved[t.id] = provider(t)
                    continue
                }
            #endif
            let rawTitle = (t.window?.title ?? t.tabTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bid = t.app?.bundleIdentifier
            if bridgeUp, !rawTitle.isEmpty, (rawTitleCounts[rawTitle] ?? 0) <= 1 {
                let bTabs = BrowserRegistry.shared.bridgeTabs(forWindowID: t.id, title: rawTitle, bundleID: bid)
                if !bTabs.isEmpty {
                    resolved[t.id] = .exact(bTabs.count)
                    continue
                }
            }
            toProbe.append(
                CloseProbeInput(
                    id: t.id, pid: t.pid, bundleID: bid, ax: t.ax, cachedStrip: t.tabStrip,
                    windowTitle: rawTitle, isPageFull: page?.id == t.id))
        }

        if toProbe.isEmpty {
            cancelOverlappingProbes()
            finishCloseProbe(
                targets: targets, results: resolved, onImmediateClose: onImmediateClose, onConfirm: onConfirm)
            return
        }

        // Tier 2: off-main parallel AX probe with a hard 120 ms deadline, tracked per-request so unrelated
        // simultaneous closes are never cancelled and weak timeoutWork avoids retaining CloseProbeCollector.
        closeProbeSeq &+= 1
        let reqID = closeProbeSeq
        let orderedIDs = targets.map(\.id)
        closeProbes[reqID] = targetIDs
        let collector = CloseProbeCollector(initial: resolved, pending: toProbe.count)
        let axDeadline = CACurrentMediaTime() + 0.115

        weak var timeoutWork: DispatchWorkItem?
        let completeOnMain = { [weak self] in
            guard let self, self.closeProbes.removeValue(forKey: reqID) != nil else { return }
            timeoutWork?.cancel()
            guard !Tile.quitting else { return }

            collector.lock.lock()
            let finalResults = collector.results
            let foundStrips = collector.strips
            collector.lock.unlock()

            for (id, strip) in foundStrips {
                if let t = self.tiles[id], t.tabStrip == nil { t.tabStrip = strip }
            }
            let alive = orderedIDs.compactMap { id -> Tile? in
                guard let t = self.tiles[id], t.window != nil, !t.closing else { return nil }
                return t
            }
            guard !alive.isEmpty else { return }
            self.finishCloseProbe(
                targets: alive, results: finalResults, onImmediateClose: onImmediateClose, onConfirm: onConfirm)
        }

        let work = DispatchWorkItem { completeOnMain() }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)

        for input in toProbe {
            CanvasView.closeProbeQueue.async {
                var count: TabCountResult = .unknown
                var foundStrip: AXUIElement?
                if CACurrentMediaTime() < axDeadline {
                    let ownedAX = input.ax == nil
                    let winAX = input.ax ?? input.pid.flatMap { axWindow(input.id, pid: $0, known: nil) }
                    if let winAX {
                        // Never mutate AX messaging timeout on shared `t.ax` (used concurrently by axQueue/pidAXQueue);
                        // only set it on freshly constructed elements owned by this probe.
                        if ownedAX { AXUIElementSetMessagingTimeout(winAX, 0.12) }
                        defer { if ownedAX { AXUIElementSetMessagingTimeout(winAX, 0) } }
                        let probe = BrowserRegistry.shared.fastTabCount(
                            for: input.id, windowTitle: input.windowTitle, ax: winAX,
                            cachedStrip: input.cachedStrip, pid: input.pid ?? 0, bundleID: input.bundleID,
                            deadline: axDeadline)
                        count = probe.count
                        foundStrip = probe.strip
                        // HTML5 page full-screen hides browser tab bars: without a live strip, never assume 1 tab.
                        if input.isPageFull, foundStrip == nil, case .exact(let n) = count, n <= 1 {
                            count = .unknown
                        }
                    }
                }
                collector.lock.lock()
                collector.results[input.id] = count
                if let foundStrip { collector.strips[input.id] = foundStrip }
                collector.remaining -= 1
                let done = collector.remaining == 0
                collector.lock.unlock()
                if done {
                    DispatchQueue.main.async { completeOnMain() }
                }
            }
        }
    }

    private func finishCloseProbe(
        targets: [Tile], results: [CGWindowID: TabCountResult], onImmediateClose: (() -> Void)?,
        onConfirm: (() -> Void)? = nil
    ) {
        let confirmEnabled = Settings.shared.bool(.confirmCloseMultiTab)
        let summaries = targets.map { t -> CloseTargetSummary in
            let concealed = isConcealed(t)
            let displayName: String
            if concealed {
                displayName = tileNames[String(t.id)] ?? Copy.Strip.hiddenTitle
            } else {
                let raw = baseName(t)
                displayName = raw.isEmpty ? Copy.Strip.fallback(t.number) : withoutDots(raw)
            }
            let bid = t.app?.bundleIdentifier
            let browserName: String
            if let bid {
                browserName =
                    t.isWeb ? (t.appName ?? t.app?.localizedName ?? "App") : BrowserRegistry.shared.shortName(bid)
            } else if let appName = t.appName, !appName.isEmpty {
                browserName = appName
            } else {
                browserName = "Chrome"
            }
            let tabCount: TabCountResult = t.isWeb ? .exact(0) : (results[t.id] ?? .unknown)
            return CloseTargetSummary(
                id: t.id, displayName: displayName, browserName: browserName, bundleID: bid, isWebApp: t.isWeb,
                incognito: t.incognito, concealed: concealed, tabCount: tabCount,
                appIcon: t.appIcon ?? t.app?.icon)
        }
        let model = CloseConfirmModel(targets: summaries, confirmEnabled: confirmEnabled)
        guard model.needsConfirmation else {
            onImmediateClose?()
            onConfirm?()
            closeAll(targets)
            return
        }
        openCloseConfirm(model, targets: targets, onConfirm: onConfirm)
    }

    func openCloseConfirm(_ model: CloseConfirmModel, targets: [Tile], onConfirm: (() -> Void)? = nil) {
        cancelCloseProbes()
        let controller = CloseConfirmController(canvas: self, model: model, targets: targets, onConfirm: onConfirm)
        openModal(.closeConfirm, controller.panel)
        closeConfirm = controller
        haptic(.press)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(controller.panelView)
        NSAccessibility.post(
            element: controller.panel, notification: .announcementRequested,
            userInfo: [
                .announcement: "\(model.headline) \(model.subtitle)",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        log("close: confirmation sheet open (\(targets.count) window(s))")
    }
}
