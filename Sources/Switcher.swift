// Switcher (DESIGN.md section 6, Teleport): the hot key J, the toolbar's magnifying glass or View > Go to Window…;
// type part of a name, title or profile, Return flies there. Also the modal pieces the switcher, shortcut sheet and
// first-run card share: backdrop and lens; and the history of windows you worked in ([ and ], View > Back and
// Forward).
import AppKit
import Carbon.HIToolbox

/// One executable verb inside the Unified Command Bar (`⌃⌥K`).
struct SwitcherCommand: Equatable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let shortcutCap: String?
    let keywords: String
    let targetLabel: String?
}

/// Pure fuzzy ranking for Command Bar verbs. Strips an optional leading `>` and scores exact title prefix >
/// whole-word title match > title substring > title subsequence > keyword/subtitle match.
func commandBarOrder(_ commands: [SwitcherCommand], _ rawQuery: String) -> [Int] {
    guard !commands.isEmpty else { return [] }
    var q = rawQuery.trimmingCharacters(in: .whitespaces)
    if q.hasPrefix(">") { q = String(q.dropFirst()).trimmingCharacters(in: .whitespaces) }
    if q.isEmpty { return Array(commands.indices) }
    let low = q.lowercased()
    let compact = Array(low.filter { !$0.isWhitespace })
    guard !compact.isEmpty else { return Array(commands.indices) }

    func isSubsequence(_ hay: String, _ needle: [Character]) -> Bool {
        var i = 0
        for ch in hay where i < needle.count && ch == needle[i] { i += 1 }
        return i == needle.count
    }

    var scored: [(idx: Int, score: Int)] = []
    scored.reserveCapacity(commands.count)
    for (idx, cmd) in commands.enumerated() {
        let title = cmd.title.lowercased()
        let meta = "\(cmd.keywords) \(cmd.subtitle)".lowercased()
        let score: Int
        if title.hasPrefix(low) {
            score = 100
        } else if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(low) }) {
            score = 80
        } else if title.contains(low) {
            score = 65
        } else if meta.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(low) }) {
            score = 50
        } else if meta.contains(low) {
            score = 40
        } else if isSubsequence(title, compact) {
            score = 30
        } else {
            continue
        }
        scored.append((idx, score))
    }
    if scored.contains(where: { $0.score >= 40 }) {
        scored = scored.filter { $0.score >= 40 }
    }
    scored.sort { a, b in a.score != b.score ? a.score > b.score : a.idx < b.idx }
    return scored.map(\.idx)
}

/// Discriminated union of every row rendered inside the Unified Command Bar.
enum CommandBarRow {
    case item(SwitcherItem)
    case command(SwitcherCommand)
    case quickOpen(SwitcherQuickOpen)

    var sectionTitle: String? {
        switch self {
        case .item(.window): Copy.CommandBar.windowsSection
        case .item(.tab): Copy.CommandBar.tabsSection
        case .command: Copy.CommandBar.actionsSection
        case .quickOpen: nil
        }
    }
}

/// The windows you worked in, oldest first; `at` is the one you are on. A new window after a step back drops the
/// ones ahead, as in a browser.
struct History {
    private(set) var list: [CGWindowID] = [], at = -1
    mutating func push(_ id: CGWindowID) {
        guard at < 0 || list[at] != id else { return }  // no duplicates in a row
        list = Array(list.prefix(at + 1)) + [id]
        if list.count > 50 { list.removeFirst(list.count - 50) }
        at = list.count - 1
    }
    /// One step back (-1) or forward (+1), over windows that are gone. nil: nothing there, and `at` stays.
    mutating func step(_ d: Int, alive: (CGWindowID) -> Bool) -> CGWindowID? {
        var i = at + d
        while i >= 0, i < list.count, !alive(list[i]) { i += d }
        guard i >= 0, i < list.count else { return nil }
        at = i
        return list[i]
    }
}

/// Fast subsequence + substring matcher operating directly on UTF-8 bytes for ASCII queries (0 per-item lowercased
/// String allocations), with full Unicode fallback for non-ASCII characters.
func switcherOrder(_ items: [(text: String, used: Double)], _ query: String) -> [Int] {
    guard !items.isEmpty else { return [] }
    let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
    if trimmed.isEmpty {
        return items.indices.sorted { a, b in
            items[a].used != items[b].used ? items[a].used > items[b].used : a < b
        }
    }
    let trimBytes = Array(trimmed.utf8)
    let isASCII = trimBytes.allSatisfy { $0 < 128 }
    let qBytes = trimBytes.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
    var matched: [(i: Int, whole: Bool)] = []
    matched.reserveCapacity(min(items.count, 32))
    if isASCII {
        let qLen = qBytes.count
        let tLen = trimBytes.count
        for i in items.indices {
            let utf8 = items[i].text.utf8
            var qi = 0
            for b in utf8 {
                let lb = (b >= 65 && b <= 90) ? b &+ 32 : b
                if lb == qBytes[qi] {
                    qi += 1
                    if qi == qLen { break }
                }
            }
            guard qi == qLen else { continue }
            // Check contiguous substring match in ASCII
            var whole = false
            if tLen > 0, utf8.count >= tLen {
                var idx = utf8.startIndex
                let limit = utf8.index(utf8.endIndex, offsetBy: -tLen)
                while idx <= limit {
                    var j = idx
                    var k = 0
                    while k < tLen {
                        let b = utf8[j]
                        let lb = (b >= 65 && b <= 90) ? b &+ 32 : b
                        if lb != trimBytes[k] { break }
                        j = utf8.index(after: j)
                        k += 1
                    }
                    if k == tLen {
                        whole = true
                        break
                    }
                    if idx == limit { break }
                    idx = utf8.index(after: idx)
                }
            }
            matched.append((i, whole))
        }
    } else {
        let q = Array(trimmed.filter { !$0.isWhitespace })
        for i in items.indices {
            let low = items[i].text.lowercased()
            var n = 0
            for c in low where n < q.count && c == q[n] { n += 1 }
            guard n == q.count else { continue }
            matched.append((i, low.contains(trimmed)))
        }
    }
    matched.sort { a, b in
        a.whole != b.whole
            ? a.whole : items[a.i].used != items[b.i].used ? items[a.i].used > items[b.i].used : a.i < b.i
    }
    return matched.map(\.i)
}
/// The row Return takes at first: with no query and the window you are in on top, the one before it, so Return goes
/// back.
func switcherFirstPick(rows: Int, query: String, topIsFocus: Bool) -> Int {
    query.isEmpty && topIsFocus && rows > 1 ? 1 : 0
}

enum ModalKind { case switcher, scenes, sheet, tour, issue, firstRun, closeConfirm, prompt }

/// The blur under a modal panel, over the whole window: the full-screen material, dimmed (black 0.30, Paper 0.10),
/// so the panel's glass is not glass on grey glass. A click on it closes the panel; scroll and pinch stop here, so
/// the camera stays still under the blur. Reduce Transparency: a solid scrim (black 0.35).
final class Backdrop: NSView {
    var onClick: (() -> Void)?
    weak var panel: NSView?
    let isSolid: Bool
    private weak var effectView: NSVisualEffectView?
    private weak var veilView: NSView?
    init(frame: NSRect, solid: Bool, light: Bool) {
        self.isSolid = solid
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        if solid {
            layer!.backgroundColor = Tokens.scrim.cgColor
            return
        }
        let v = NSVisualEffectView(frame: bounds)
        v.material = .fullScreenUI
        v.blendingMode = .withinWindow
        v.state = .active
        v.autoresizingMask = [.width, .height]
        addSubview(v)
        effectView = v
        let d = NSView(frame: bounds)
        d.wantsLayer = true
        d.layer!.backgroundColor = Tokens.veil(light: light).cgColor
        d.autoresizingMask = [.width, .height]
        addSubview(d)
        veilView = d
    }
    required init?(coder: NSCoder) { fatalError() }
    func setBlurActive(_ active: Bool) {
        guard let v = effectView else { return }
        let want: NSVisualEffectView.State = active ? .active : .inactive
        if v.state != want { v.state = want }
    }
    func configure(frame: NSRect, light: Bool) {
        if self.frame != frame { self.frame = frame }
        setBlurActive(true)
        if isSolid {
            layer?.backgroundColor = Tokens.scrim.cgColor
        } else {
            veilView?.layer?.backgroundColor = Tokens.veil(light: light).cgColor
        }
    }
    // the blur inside takes no clicks of its own
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard onClick != nil, alphaValue >= 0.05 else { return nil }
        return frame.contains(p) ? self : nil
    }
    // AppKit hands a press that no view of the panel takes to the view behind it, this one, and SwiftUI hands on
    // every press, those on its buttons too: only one beside the panel closes it
    private func press(_ e: NSEvent) {
        if let panel, panel.frame.contains(panel.superview?.convert(e.locationInWindow, from: nil) ?? .zero) { return }
        onClick?()
    }
    override func mouseDown(with e: NSEvent) { press(e) }
    override func rightMouseDown(with e: NSEvent) { press(e) }
    override func scrollWheel(with e: NSEvent) {}
    override func magnify(with e: NSEvent) {}
    override func smartMagnify(with e: NSEvent) {}
}

/// Quick Open action classification for Switcher (`⌃⌥K`): pure O(len) URL vs web-search check (0 network calls).
enum SwitcherQuickOpenKind: Equatable {
    case url(URL, displayHost: String)
    case search(query: String, url: URL)
}

/// Pure classifier turning a typed Switcher query into either a direct URL open or a fallback web search.
func classifyQuickOpenQuery(
    _ raw: String, searchTemplate: String = "https://www.google.com/search?q=%@"
) -> SwitcherQuickOpenKind? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if !trimmed.contains(" "), let url = pageLink(trimmed),
        let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
        let host = url.host, !host.isEmpty,
        host.contains(".") || host.lowercased() == "localhost"
    {
        let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = url.path == "/" ? "" : url.path
        let display = path.isEmpty ? cleanHost : "\(cleanHost)\(path)"
        return .url(url, displayHost: display)
    }
    let encoded =
        trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        ?? trimmed.replacingOccurrences(of: " ", with: "+")
    let formatted = searchTemplate.replacingOccurrences(of: "%@", with: encoded)
    guard let searchURL = URL(string: formatted) else { return nil }
    return .search(query: trimmed, url: searchURL)
}

struct SwitcherQuickOpen: Equatable {
    let kind: SwitcherQuickOpenKind
    let browserID: String
    let browserName: String

    var url: URL {
        switch kind {
        case .url(let u, _), .search(_, let u): u
        }
    }
    var isURL: Bool {
        if case .url = kind { return true }
        return false
    }
    var title: String {
        switch kind {
        case .url(_, let host): "Open \(host)"
        case .search(let q, _): "Search \"\(q)\""
        }
    }
    var headline: String {
        switch kind {
        case .url(_, let host): host
        case .search(let q, _): q
        }
    }
    var detail: String {
        "In \(browserName) \u{00B7} \u{21A9} New \u{00B7} \u{2325}\u{21A9} Split \u{00B7} \u{21E7}\u{21A9} Private"
    }
}

/// One pooled row of the switcher: owns reusable subviews/layers so keystrokes, arrows, and scrolls do zero
/// view or NSTrackingArea allocations.
final class SwitcherRow: NSView {
    private static let windowBadgeImage = NSImage(systemSymbolName: "macwindow", accessibilityDescription: "Window")?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
    private static let globeTabImage = NSImage(systemSymbolName: "globe", accessibilityDescription: "Tab")?
        .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
    private static let speakerTabImage = NSImage(
        systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Tab")?
        .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
    private static let quickSearchImage = NSImage(
        systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?
        .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))

    private static var commandSymbols: [String: NSImage] = [:]
    static func commandSymbol(_ name: String, pointSize: CGFloat) -> NSImage? {
        let key = "\(name)@\(Int((pointSize * 2).rounded()))"
        if let hit = commandSymbols[key] { return hit }
        guard
            let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        else { return nil }
        commandSymbols[key] = img
        return img
    }

    var onClick: (() -> Void)?
    var ink = NSColor.white, picked = false

    private let dot = CALayer()
    private let keyCap: NSTextField
    private let mono: NSTextField
    private let winBadge = NSImageView(frame: NSRect(x: 298, y: 15, width: 14, height: 14))
    private let tabPill = NSImageView(frame: NSRect(x: 12, y: 11, width: 22, height: 22))
    private let titleField: NSTextField
    private let detailField: NSTextField
    private let actionCap: NSTextField
    private let sectionDivider = CALayer()
    private let sectionBadge: NSTextField
    private var wasHighlighted = false

    override init(frame: NSRect) {
        keyCap = textLabel("", Tokens.keyCap, .white)
        mono = textLabel("", Tokens.monoLetter, .white)
        titleField = textLabel("", Tokens.body, .white)
        detailField = textLabel("", Tokens.caption, .white)
        actionCap = textLabel("", Tokens.keyCap, .white)
        sectionBadge = textLabel("", Tokens.badge, .white)
        super.init(frame: frame)
        wantsLayer = true
        layer!.cornerRadius = Tokens.Radius.button
        layer!.cornerCurve = .continuous
        sectionDivider.frame = CGRect(x: 12, y: 43.5, width: 300, height: Tokens.hairline)
        sectionDivider.actions = Chrome.still("backgroundColor", "hidden")
        sectionDivider.isHidden = true
        layer!.addSublayer(sectionDivider)
        dot.frame = CGRect(x: 12, y: 18, width: 8, height: 8)
        dot.cornerRadius = 4
        dot.actions = Chrome.still("backgroundColor", "hidden", "position", "bounds")
        dot.isHidden = true
        layer!.addSublayer(dot)

        keyCap.alignment = .center
        keyCap.wantsLayer = true
        keyCap.layer!.cornerRadius = Tokens.Radius.keyCap
        keyCap.isHidden = true
        addSubview(keyCap)

        actionCap.alignment = .center
        actionCap.wantsLayer = true
        actionCap.layer!.cornerRadius = Tokens.Radius.keyCap
        actionCap.layer!.cornerCurve = .continuous
        actionCap.isHidden = true
        addSubview(actionCap)

        sectionBadge.alignment = .right
        sectionBadge.lineBreakMode = .byClipping
        sectionBadge.usesSingleLineMode = true
        sectionBadge.isHidden = true
        addSubview(sectionBadge)

        mono.alignment = .center
        mono.wantsLayer = true
        mono.layer!.cornerRadius = 8
        mono.isHidden = true
        addSubview(mono)

        winBadge.image = Self.windowBadgeImage
        winBadge.isHidden = true
        addSubview(winBadge)

        tabPill.wantsLayer = true
        tabPill.layer!.cornerRadius = 6
        tabPill.layer!.cornerCurve = .continuous
        tabPill.imageAlignment = .alignCenter
        tabPill.isHidden = true
        addSubview(tabPill)

        addSubview(titleField)
        addSubview(detailField)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    private func applySectionHeader(_ label: String?, showDivider: Bool, fg: NSColor, on: Bool) -> CGFloat {
        var badgeW: CGFloat = 0
        if let label, !label.isEmpty {
            if sectionBadge.stringValue != label { sectionBadge.stringValue = label }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Tokens.font(Tokens.badge),
                .kern: 0.5,
                .foregroundColor: fg.withAlphaComponent(on ? 0.90 : Tokens.inkSecondary),
            ]
            let attr = NSAttributedString(string: label, attributes: attrs)
            sectionBadge.attributedStringValue = attr
            badgeW = attr.size().width.rounded(.up) + 8
            sectionBadge.frame = NSRect(x: 312 - badgeW, y: 16, width: badgeW, height: 12)
            sectionBadge.isHidden = false
        } else {
            sectionBadge.isHidden = true
        }
        if showDivider {
            sectionDivider.backgroundColor = fg.withAlphaComponent(highContrast ? 0.35 : 0.12).cgColor
            sectionDivider.isHidden = false
        } else {
            sectionDivider.isHidden = true
        }
        return badgeW
    }

    func configure(
        y: CGFloat, item: SwitcherItem, on: Bool, scope: SwitcherScope, query: String,
        sectionHeader: String? = nil, showDivider: Bool = false,
        v: CanvasView, ink: NSColor, fg: NSColor, bodyFont: NSFont, matchFont: NSFont,
        onClick: @escaping () -> Void
    ) {
        let newFrame = NSRect(x: 0, y: y, width: 324, height: 44)
        if frame != newFrame { frame = newFrame }
        isHidden = false
        layer?.removeAnimation(forKey: "tint")
        layer?.backgroundColor = on ? Tokens.accentFill(v) : nil
        layer?.borderWidth = (on && highContrast) ? Tokens.focusRing : 0
        layer?.borderColor = (on && highContrast) ? Tokens.accent.cgColor : nil
        self.ink = fg
        self.picked = on
        self.onClick = onClick
        actionCap.isHidden = true
        let badgeW = applySectionHeader(sectionHeader, showDivider: showDivider, fg: fg, on: on)

        let t = item.tile
        var x: CGFloat = 12
        switch item {
        case .window:
            tabPill.isHidden = true
            if let c = v.colour(t) {
                dot.backgroundColor = c.cgColor
                dot.isHidden = false
            } else {
                dot.isHidden = true
            }
            x += 14
            if t.number >= 1, t.number <= 9 {
                let capText = Copy.jumpCap(t.number)
                if keyCap.stringValue != capText { keyCap.stringValue = capText }
                keyCap.textColor = fg.withAlphaComponent(on ? 1 : Tokens.inkSecondary)
                keyCap.layer?.backgroundColor = fg.withAlphaComponent(on ? 0.22 : Tokens.keyCapFill).cgColor
                let w = keyCap.intrinsicContentSize.width.rounded(.up) + 10
                let kf = NSRect(x: x, y: 13, width: w, height: 18)
                if keyCap.frame != kf { keyCap.frame = kf }
                keyCap.isHidden = false
                x += w + 8
            } else {
                keyCap.isHidden = true
            }
            if let m = v.letter(t) {
                if mono.stringValue != m { mono.stringValue = m }
                mono.textColor = fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary)
                mono.layer?.backgroundColor = fg.withAlphaComponent(on ? 0.22 : Tokens.monogram).cgColor
                let mf = NSRect(x: x, y: 14, width: 16, height: 16)
                if mono.frame != mf { mono.frame = mf }
                mono.isHidden = false
                x += 22
            } else {
                mono.isHidden = true
            }
            if scope == .all && sectionHeader == nil {
                winBadge.contentTintColor = fg.withAlphaComponent(on ? 0.72 : Tokens.inkTertiary)
                winBadge.isHidden = false
            } else {
                winBadge.isHidden = true
            }
        case .tab(_, let tab, _, _, _, _):
            dot.isHidden = true
            keyCap.isHidden = true
            mono.isHidden = true
            winBadge.isHidden = true
            let tint = tab.audible && !on ? Tokens.accent : fg
            tabPill.layer?.backgroundColor =
                on
                ? fg.withAlphaComponent(0.20).cgColor
                : (tab.audible ? Tokens.accent.withAlphaComponent(0.16) : ink.withAlphaComponent(0.08)).cgColor
            tabPill.image = tab.audible ? Self.speakerTabImage : Self.globeTabImage
            tabPill.contentTintColor = tint.withAlphaComponent(on || tab.audible ? 1 : Tokens.inkSecondary)
            tabPill.isHidden = false
            x += 30
        }

        let badgeReserve: CGFloat = badgeW > 0 ? badgeW + 8 : 0
        let rightEdge: CGFloat = max(
            120, ((scope == .all && item.browserTab == nil && sectionHeader == nil) ? 292 : 312) - badgeReserve)
        if query.isEmpty {
            if wasHighlighted || titleField.stringValue != item.name {
                titleField.stringValue = item.name
                wasHighlighted = false
            }
            titleField.font = bodyFont
            titleField.textColor = fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary)
        } else {
            wasHighlighted = true
            titleField.attributedStringValue = highlightedTitle(
                item.name, query: query, base: fg.withAlphaComponent(on ? 0.85 : Tokens.inkSecondary),
                match: fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary), font: bodyFont, boldFont: matchFont)
        }
        if detailField.stringValue != item.detail { detailField.stringValue = item.detail }
        detailField.textColor = fg.withAlphaComponent(on ? 0.8 : Tokens.inkSecondary)
        let tf = NSRect(x: x, y: item.detail.isEmpty ? 13 : 21, width: max(20, rightEdge - x), height: 17)
        let df = NSRect(x: x, y: 5, width: max(20, rightEdge - x), height: 15)
        if titleField.frame != tf { titleField.frame = tf }
        if detailField.frame != df { detailField.frame = df }
        setAccessibilitySelected(on)
        let a11yLabel = item.detail.isEmpty ? item.name : "\(item.name), \(item.detail)"
        if accessibilityLabel() != a11yLabel { setAccessibilityLabel(a11yLabel) }
    }

    func configureCommand(
        y: CGFloat, command: SwitcherCommand, on: Bool, query: String,
        sectionHeader: String? = nil, showDivider: Bool = false,
        v: CanvasView, ink: NSColor, fg: NSColor, bodyFont: NSFont, matchFont: NSFont,
        onClick: @escaping () -> Void
    ) {
        let newFrame = NSRect(x: 0, y: y, width: 324, height: 44)
        if frame != newFrame { frame = newFrame }
        isHidden = false
        layer?.removeAnimation(forKey: "tint")
        layer?.backgroundColor = on ? Tokens.accentFill(v) : nil
        layer?.borderWidth = (on && highContrast) ? Tokens.focusRing : 0
        layer?.borderColor = (on && highContrast) ? Tokens.accent.cgColor : nil
        self.ink = fg
        self.picked = on
        self.onClick = onClick

        dot.isHidden = true
        keyCap.isHidden = true
        mono.isHidden = true
        winBadge.isHidden = true
        let badgeW = applySectionHeader(sectionHeader, showDivider: showDivider, fg: fg, on: on)

        let tf = NSRect(x: 12, y: 11, width: 22, height: 22)
        if tabPill.frame != tf { tabPill.frame = tf }
        tabPill.layer?.backgroundColor =
            on
            ? fg.withAlphaComponent(0.20).cgColor
            : ink.withAlphaComponent(highContrast ? 0.16 : 0.08).cgColor
        tabPill.image = Self.commandSymbol(command.symbol, pointSize: 11.5)
        tabPill.contentTintColor = fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary)
        tabPill.isHidden = false

        var rightEdge: CGFloat = 312
        if let cap = command.shortcutCap, !cap.isEmpty {
            if actionCap.stringValue != cap { actionCap.stringValue = cap }
            actionCap.textColor = fg.withAlphaComponent(on ? 1 : Tokens.inkSecondary)
            actionCap.layer?.backgroundColor = fg.withAlphaComponent(on ? 0.22 : Tokens.keyCapFill).cgColor
            actionCap.layer?.borderWidth = highContrast ? 1 : 0
            actionCap.layer?.borderColor = highContrast ? fg.withAlphaComponent(0.50).cgColor : nil
            let cw = actionCap.intrinsicContentSize.width.rounded(.up) + 10
            let cx: CGFloat = badgeW > 0 ? 312 - badgeW - 6 - cw : 312 - cw
            let cf = NSRect(x: cx, y: 13, width: cw, height: 18)
            if actionCap.frame != cf { actionCap.frame = cf }
            actionCap.isHidden = false
            rightEdge = cf.minX - 8
        } else {
            actionCap.isHidden = true
            if badgeW > 0 { rightEdge = 312 - badgeW - 8 }
        }

        let cleanQ = query.trimmingCharacters(in: .whitespaces)
        let rankQ = cleanQ.hasPrefix(">") ? String(cleanQ.dropFirst()).trimmingCharacters(in: .whitespaces) : cleanQ
        if rankQ.isEmpty {
            if wasHighlighted || titleField.stringValue != command.title {
                titleField.stringValue = command.title
                wasHighlighted = false
            }
            titleField.font = NSFont.systemFont(ofSize: bodyFont.pointSize, weight: .medium)
            titleField.textColor = fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary)
        } else {
            wasHighlighted = true
            titleField.attributedStringValue = highlightedTitle(
                command.title, query: rankQ, base: fg.withAlphaComponent(on ? 0.85 : Tokens.inkSecondary),
                match: fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary), font: bodyFont, boldFont: matchFont)
        }
        let detailText = command.targetLabel.map { "\(command.subtitle) \u{00B7} \($0)" } ?? command.subtitle
        if detailField.stringValue != detailText { detailField.stringValue = detailText }
        detailField.textColor = fg.withAlphaComponent(on ? 0.82 : Tokens.inkSecondary)
        let x: CGFloat = 42
        let titleFrame = NSRect(x: x, y: detailText.isEmpty ? 13 : 21, width: max(20, rightEdge - x), height: 17)
        let detailFrame = NSRect(x: x, y: 5, width: max(20, rightEdge - x), height: 15)
        if titleField.frame != titleFrame { titleField.frame = titleFrame }
        if detailField.frame != detailFrame { detailField.frame = detailFrame }
        setAccessibilitySelected(on)
        let spokenCap = command.shortcutCap.map { ", shortcut \($0)" } ?? ""
        setAccessibilityLabel("Action: \(command.title), \(detailText)\(spokenCap)")
    }

    func configureQuickOpen(
        y: CGFloat, quickOpen: SwitcherQuickOpen, on: Bool, showDivider: Bool = false,
        v: CanvasView, ink: NSColor, fg: NSColor,
        bodyFont: NSFont, onClick: @escaping () -> Void
    ) {
        let newFrame = NSRect(x: 0, y: y, width: 324, height: 44)
        if frame != newFrame { frame = newFrame }
        isHidden = false
        layer?.removeAnimation(forKey: "tint")
        layer?.backgroundColor = on ? Tokens.accentFill(v) : nil
        layer?.borderWidth = (on && highContrast) ? Tokens.focusRing : 0
        layer?.borderColor = (on && highContrast) ? Tokens.accent.cgColor : nil
        self.ink = fg
        self.picked = on
        self.onClick = onClick

        dot.isHidden = true
        keyCap.isHidden = true
        mono.isHidden = true
        winBadge.isHidden = true
        actionCap.isHidden = true
        applySectionHeader(nil, showDivider: showDivider, fg: fg, on: on)
        tabPill.layer?.backgroundColor =
            on
            ? fg.withAlphaComponent(0.20).cgColor
            : Tokens.accent.withAlphaComponent(highContrast ? 0.22 : 0.14).cgColor
        tabPill.image = quickOpen.isURL ? Self.globeTabImage : Self.quickSearchImage
        tabPill.contentTintColor = on ? fg : Tokens.accent
        tabPill.isHidden = false

        let x: CGFloat = 42
        let w: CGFloat = 312 - x
        wasHighlighted = false
        titleField.stringValue = quickOpen.title
        titleField.font = NSFont.systemFont(ofSize: bodyFont.pointSize, weight: .medium)
        titleField.textColor = fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary)
        detailField.stringValue = quickOpen.detail
        detailField.textColor = fg.withAlphaComponent(on ? 0.85 : Tokens.inkSecondary)
        let tf = NSRect(x: x, y: 21, width: w, height: 17)
        let df = NSRect(x: x, y: 5, width: w, height: 15)
        if titleField.frame != tf { titleField.frame = tf }
        if detailField.frame != df { detailField.frame = df }
        setAccessibilitySelected(on)
        setAccessibilityLabel("Quick open: \(quickOpen.title), \(quickOpen.detail)")
    }

    override func mouseDown(with e: NSEvent) {
        haptic(.press)
        onClick?()
    }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
    /// The row under the pointer answers, as the playing card's rows do. The pick stays with the arrow keys.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }
    override func mouseEntered(with e: NSEvent) {
        if !picked, let l = layer { tint(l, ink, 0.06, Tokens.hoverIn) }
    }
    override func mouseExited(with e: NSEvent) {
        if !picked, let l = layer { tint(l, ink, 0, Tokens.hoverOut) }
    }
}
/// The rows: a scroll moves the pick one row per 12 points, so a list longer than 7 rows can be read with the hand too.
final class SwitcherRows: NSView {
    var onStep: ((Int) -> Void)?, rest: CGFloat = 0
    override func scrollWheel(with e: NSEvent) {
        rest += e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 12)
        while abs(rest) >= 12 {
            onStep?(rest > 0 ? -1 : 1)
            rest -= rest > 0 ? 12 : -12
        }
    }
}

/// Highlights subsequence match positions in a Switcher row title with semibold primary ink, matching Spotlight feel.
func highlightedTitle(
    _ name: String, query: String, base: NSColor, match: NSColor, font: NSFont, boldFont: NSFont
) -> NSAttributedString {
    let baseAttr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: base]
    let out = NSMutableAttributedString(string: name, attributes: baseAttr)
    let q = Array(query.trimmingCharacters(in: .whitespaces).lowercased().filter { !$0.isWhitespace })
    guard !q.isEmpty else { return out }
    let matchAttr: [NSAttributedString.Key: Any] = [.font: boldFont, .foregroundColor: match]
    var qi = 0
    var utf16Offset = 0
    for ch in name {
        let len = ch.utf16.count
        let low = ch.lowercased()
        if qi < q.count, low.count == 1, low.first == q[qi] {
            out.addAttributes(matchAttr, range: NSRange(location: utf16Offset, length: len))
            qi += 1
            if qi == q.count { break }
        }
        utf16Offset += len
    }
    return out
}

enum SwitcherScope: String, CaseIterable {
    case all = "All"
    case windows = "Windows"
    case tabs = "Tabs"

    func next() -> SwitcherScope {
        let cases = SwitcherScope.allCases
        let idx = cases.firstIndex(of: self) ?? 0
        return cases[(idx + 1) % cases.count]
    }

    func prev() -> SwitcherScope {
        let cases = SwitcherScope.allCases
        let idx = cases.firstIndex(of: self) ?? 0
        return cases[(idx - 1 + cases.count) % cases.count]
    }
}

/// Discriminated union representing either a canvas window or an individual browser tab inside a window.
enum SwitcherItem {
    case window(tile: Tile, name: String, detail: String, text: String, used: Double)
    case tab(tile: Tile, tab: BrowserTab, windowName: String, detail: String, text: String, used: Double)

    var tile: Tile {
        switch self {
        case .window(let t, _, _, _, _), .tab(let t, _, _, _, _, _): t
        }
    }
    var name: String {
        switch self {
        case .window(_, let n, _, _, _): n
        case .tab(_, let tab, _, _, _, _): tab.title
        }
    }
    var detail: String {
        switch self {
        case .window(_, _, let d, _, _), .tab(_, _, _, let d, _, _): d
        }
    }
    var searchText: String {
        switch self {
        case .window(_, _, _, let s, _), .tab(_, _, _, _, let s, _): s
        }
    }
    var used: Double {
        switch self {
        case .window(_, _, _, _, let u), .tab(_, _, _, _, _, let u): u
        }
    }
    var browserTab: BrowserTab? {
        if case .tab(_, let tab, _, _, _, _) = self { return tab }
        return nil
    }
}

/// Compact segmented scope capsule (`All` · `Windows` · `Tabs`) inside the Switcher header with a crisp animated
/// active pill. Click any segment directly, or press Tab / ⌘1–⌘3 from the search field.
final class ScopePillView: NSView {
    var onSelect: ((SwitcherScope) -> Void)?
    private let thumb = CALayer()
    private var buttons: [NSButton] = []
    private var current: SwitcherScope = .all
    private var ink: NSColor = .white

    init(frame: NSRect, ink: NSColor, initial: SwitcherScope) {
        self.ink = ink
        self.current = initial
        super.init(frame: frame)
        wantsLayer = true
        layer!.cornerRadius = frame.height / 2
        layer!.cornerCurve = .continuous
        layer!.backgroundColor = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.08).cgColor
        layer!.borderWidth = highContrast ? 1 : Tokens.hairline
        layer!.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.12).cgColor

        thumb.cornerRadius = (frame.height - 4) / 2
        thumb.cornerCurve = .continuous
        thumb.backgroundColor = Tokens.accentFill(self)
        layer!.addSublayer(thumb)

        let segW = (frame.width - 4) / CGFloat(SwitcherScope.allCases.count)
        for (i, scope) in SwitcherScope.allCases.enumerated() {
            let b = NSButton(frame: NSRect(x: 2 + CGFloat(i) * segW, y: 2, width: segW, height: frame.height - 4))
            b.title = scope.rawValue
            b.isBordered = false
            b.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            b.tag = i
            b.target = self
            b.action = #selector(picked(_:))
            b.setAccessibilityLabel("Filter: \(scope.rawValue)")
            addSubview(b)
            buttons.append(b)
        }
        update(initial, animated: false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        thumb.backgroundColor = Tokens.accentFill(self)
        update(current, animated: false)
    }

    @objc private func picked(_ sender: NSButton) {
        let cases = SwitcherScope.allCases
        guard cases.indices.contains(sender.tag) else { return }
        haptic(.change)
        onSelect?(cases[sender.tag])
    }

    func update(_ scope: SwitcherScope, animated: Bool = true) {
        current = scope
        let idx = SwitcherScope.allCases.firstIndex(of: scope) ?? 0
        let segW = (bounds.width - 4) / CGFloat(SwitcherScope.allCases.count)
        let target = CGRect(x: 2 + CGFloat(idx) * segW, y: 2, width: segW, height: bounds.height - 4)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || calm)
        CATransaction.setAnimationDuration(Tokens.time(0.16))
        CATransaction.setAnimationTimingFunction(easeOut)
        thumb.frame = target
        CATransaction.commit()
        let onAccent = NSColor(cgColor: Tokens.onAccent(self)) ?? .white
        for (i, b) in buttons.enumerated() {
            let active = i == idx
            let fg = active ? onAccent : ink.withAlphaComponent(0.78)
            b.contentTintColor = fg
            b.setAccessibilitySelected(active)
            b.attributedTitle = NSAttributedString(
                string: SwitcherScope.allCases[i].rawValue,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: active ? .semibold : .medium), .foregroundColor: fg,
                ])
        }
    }
}

private final class SwitcherField: NSTextField {
    var onScopeShortcut: ((SwitcherScope) -> Void)?
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
            let chars = e.charactersIgnoringModifiers
        {
            switch chars {
            case "1":
                onScopeShortcut?(.all)
                return true
            case "2":
                onScopeShortcut?(.windows)
                return true
            case "3":
                onScopeShortcut?(.tabs)
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: e)
    }
}

/// The switcher's panel, 660 wide and as tall as its rows (4 to 7, counted at open): the field, segmented scope pill
/// (`All` · `Windows` · `Tabs`), and rows on the left; the picked window's live picture and tab context on the right.
final class Switcher: NSObject, NSTextFieldDelegate {
    private static let searchIconImage = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
    private static let commandIconImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13.5, weight: .bold))
    #if HOOKS
        static var testTabsProvider: ((Tile) -> [BrowserTab])?
        static var testAsyncTabsLoader: ((CGWindowID) -> [BrowserTab])?
        static var testQuickOpenHandler: ((URL, String, Bool, Tile?) -> Void)?
        static var testCommandHandler: ((String) -> Void)?
    #endif
    unowned let v: CanvasView
    let panel: NSView, field: NSTextField = SwitcherField(), rows: SwitcherRows, preview = CALayer(),
        previewWrap = CALayer()
    let searchIcon = NSImageView()
    let quickOpenCard = NSView(), quickOpenIcon = NSImageView(), quickOpenHeading: NSTextField,
        quickOpenLegend: NSTextField
    let commandCard = NSView(), commandIconWell = NSView(), commandIcon = NSImageView(),
        commandHeading: NSTextField, commandSubtitle: NSTextField, commandCap: NSTextField,
        commandTarget: NSTextField
    let empty: NSTextField, position: NSTextField, hintBar: NSTextField, previewCaption: NSTextField
    let scopePill: ScopePillView
    let closeBtn = Press()
    // Pre-computed search indexes built once at open; AX tab rows merge asynchronously without clearing query.
    var windowItems: [SwitcherItem] = []
    var tabItems: [SwitcherItem] = []
    var allCommands: [SwitcherCommand] = []
    private(set) var isLoadingTabs = false
    private(set) var hasLoadedTabs = false
    var byID: [CGWindowID: (name: String, detail: String)] = [:]
    var scope: SwitcherScope
    var shownItems: [SwitcherItem] = []
    var shownCommands: [SwitcherCommand] = []
    var displayRows: [CommandBarRow] = []
    var quickOpenItem: SwitcherQuickOpen?
    /// Backwards-compatible window list for tests and callers inspecting matched parent tiles.
    var shown: [Tile] { shownItems.map(\.tile) }
    var totalRowCount: Int { displayRows.count }
    var isCommandMode: Bool { field.stringValue.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
    var currentDisplayRow: CommandBarRow? { displayRows.indices.contains(pick) ? displayRows[pick] : nil }
    var isQuickOpenSelected: Bool {
        if case .quickOpen = currentDisplayRow { return true }
        return false
    }
    var currentCommand: SwitcherCommand? {
        if case .command(let cmd) = currentDisplayRow { return cmd }
        return nil
    }
    var pick = 0, wasApp: NSRunningApplication?
    /// Latest modal-time frames keyed by tile ID so arrowing Down -> Up stays current without mutating occluded
    /// background tile layers underneath the static 4K modal blur.
    var modalPreviewCache: [CGWindowID: (surface: Any, rect: CGRect)] = [:]
    private var indexGen = 0
    private var rowPool: [SwitcherRow] = []
    var currentItem: SwitcherItem? {
        if case .item(let item) = currentDisplayRow { return item }
        return nil
    }
    var current: Tile? { currentItem?.tile }

    init(_ v: CanvasView) {
        self.v = v
        self.scope = SwitcherScope(rawValue: Settings.shared.string(.switcherScope)) ?? .all
        let n = CGFloat(min(max(v.ordered.count, 4), 7))
        let H = 108 + 44 * n  // top search field + scope pill row + rows + footer padding
        let (p, content) = glass(NSSize(width: 660, height: H), radius: Tokens.Radius.switcher)
        let ink = v.ink
        panel = p
        rows = SwitcherRows(frame: NSRect(x: 8, y: 8, width: 324, height: 44 * n))
        empty = textLabel("", Tokens.body, ink.withAlphaComponent(Tokens.inkSecondary))
        position = textLabel("", Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary))
        position.alignment = .right
        previewCaption = textLabel("", Tokens.caption, ink.withAlphaComponent(Tokens.inkSecondary))
        previewCaption.alignment = .center
        hintBar = textLabel(Copy.CommandBar.hint, Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary))
        hintBar.alignment = .center
        quickOpenHeading = textLabel(
            "", (14, .semibold, -0.1), ink.withAlphaComponent(Tokens.inkPrimary), align: .center)
        quickOpenLegend = textLabel(
            "\u{21A9} Open new window\n\u{2325}\u{21A9} Split beside active\n\u{21E7}\u{21A9} Open in Private",
            Tokens.caption, ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
        commandHeading = textLabel(
            "", (14, .semibold, -0.1), ink.withAlphaComponent(Tokens.inkPrimary), align: .center)
        commandSubtitle = textLabel(
            "", Tokens.caption, ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
        commandCap = textLabel(
            "", Tokens.keyCap, ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
        commandTarget = textLabel(
            "", Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary), align: .center)
        scopePill = ScopePillView(frame: NSRect(x: 16, y: H - 88, width: 196, height: 24), ink: ink, initial: scope)
        super.init()
        scopePill.onSelect = { [weak self] next in self?.setScope(next, animated: true) }
        rows.onStep = { [weak self] d in self?.move(d) }
        searchIcon.frame = NSRect(x: 18, y: H - 41, width: 18, height: 18)
        searchIcon.image = Self.searchIconImage
        searchIcon.imageScaling = .scaleNone
        searchIcon.imageAlignment = .alignCenter
        searchIcon.contentTintColor = ink.withAlphaComponent(Tokens.inkTertiary)
        configureCenteredInput(
            field, font: Tokens.font(Tokens.switcherField), textColor: ink.withAlphaComponent(Tokens.inkPrimary),
            placeholder: Copy.Switcher.placeholder, placeholderColor: ink.withAlphaComponent(Tokens.inkTertiary),
            tracking: Tokens.switcherField.tracking)
        field.delegate = self
        (field as? SwitcherField)?.onScopeShortcut = { [weak self] s in self?.setScope(s, animated: false) }
        field.setAccessibilityLabel(Copy.Switcher.placeholder)
        field.frame = NSRect(x: 42, y: H - 54, width: 284, height: 44)
        position.frame = NSRect(x: 220, y: H - 84, width: 104, height: 16)
        let across = NSBox(frame: NSRect(x: 0, y: H - 96, width: 340, height: 1))
        let down = NSBox(frame: NSRect(x: 340, y: 0, width: 1, height: H))
        across.boxType = .separator
        down.boxType = .separator
        if highContrast {
            across.boxType = .custom
            across.borderWidth = 0
            across.fillColor = ink.withAlphaComponent(0.50)
            down.boxType = .custom
            down.borderWidth = 0
            down.fillColor = ink.withAlphaComponent(0.50)
        }
        let slotH = max(136, H - 96)
        let ph = min((288 * CanvasView.tileSize.height / CanvasView.tileSize.width).rounded(), min(210, slotH))
        let py = 54 + ((H - 88 - ph) / 2).rounded()
        previewWrap.frame = CGRect(x: 356, y: py, width: 288, height: ph)
        previewWrap.cornerRadius = Tokens.Radius.tile
        previewWrap.cornerCurve = .continuous
        if !solidMaterials {
            previewWrap.shadowColor = NSColor.black.cgColor
            previewWrap.shadowOpacity = Settings.shared.theme.light ? 0.16 : 0.42
            previewWrap.shadowRadius = 14
            previewWrap.shadowOffset = CGSize(width: 0, height: -4)
            // without a path each new live picture made the shadow anew
            previewWrap.shadowPath = CGPath(
                roundedRect: previewWrap.bounds, cornerWidth: Tokens.Radius.tile, cornerHeight: Tokens.Radius.tile,
                transform: nil)
        }
        preview.frame = previewWrap.bounds
        preview.contentsGravity = .resizeAspect
        preview.cornerRadius = Tokens.Radius.tile
        preview.cornerCurve = .continuous
        preview.masksToBounds = true
        preview.borderWidth = highContrast ? 1 : Tokens.hairline
        preview.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : Tokens.previewEdge).cgColor
        preview.actions = ["contents": NSNull()]
        previewWrap.addSublayer(preview)
        content.layer!.addSublayer(previewWrap)

        let cardH = min(slotH, max(ph, 180))
        let cardY = 54 + ((H - 88 - cardH) / 2).rounded()
        quickOpenCard.frame = CGRect(x: 356, y: cardY, width: 288, height: cardH)
        quickOpenCard.wantsLayer = true
        quickOpenCard.layer!.cornerRadius = Tokens.Radius.tile
        quickOpenCard.layer!.cornerCurve = .continuous
        quickOpenCard.layer!.backgroundColor = ink.withAlphaComponent(0.05).cgColor
        quickOpenCard.layer!.borderWidth = highContrast ? 1 : Tokens.hairline
        quickOpenCard.layer!.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.12).cgColor
        quickOpenCard.isHidden = true
        var qy = cardH - 18
        qy -= 32
        quickOpenIcon.frame = NSRect(x: (288 - 32) / 2, y: qy, width: 32, height: 32)
        quickOpenIcon.imageScaling = .scaleProportionallyUpOrDown
        qy -= 10 + 38
        quickOpenHeading.maximumNumberOfLines = 2
        quickOpenHeading.lineBreakMode = .byTruncatingMiddle
        quickOpenHeading.frame = NSRect(x: 16, y: qy, width: 256, height: 38)
        qy -= 12 + 54
        quickOpenLegend.maximumNumberOfLines = 3
        quickOpenLegend.frame = NSRect(x: 16, y: qy, width: 256, height: 54)
        quickOpenCard.addSubview(quickOpenIcon)
        quickOpenCard.addSubview(quickOpenHeading)
        quickOpenCard.addSubview(quickOpenLegend)

        commandCard.frame = CGRect(x: 356, y: cardY, width: 288, height: cardH)
        commandCard.wantsLayer = true
        commandCard.layer!.cornerRadius = Tokens.Radius.tile
        commandCard.layer!.cornerCurve = .continuous
        commandCard.layer!.backgroundColor = ink.withAlphaComponent(0.05).cgColor
        commandCard.layer!.borderWidth = highContrast ? 1 : Tokens.hairline
        commandCard.layer!.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.12).cgColor
        commandCard.isHidden = true
        var cy = cardH - 18
        cy -= 52
        commandIconWell.frame = NSRect(x: (288 - 52) / 2, y: cy, width: 52, height: 52)
        commandIconWell.wantsLayer = true
        commandIconWell.layer!.cornerRadius = 14
        commandIconWell.layer!.cornerCurve = .continuous
        commandIconWell.layer!.backgroundColor = ink.withAlphaComponent(highContrast ? 0.18 : 0.08).cgColor
        commandIconWell.layer!.borderWidth = highContrast ? 1 : Tokens.hairline
        commandIconWell.layer!.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.12).cgColor
        commandIcon.frame = NSRect(x: 12, y: 12, width: 28, height: 28)
        commandIcon.imageAlignment = .alignCenter
        commandIcon.imageScaling = .scaleProportionallyDown
        commandIcon.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        commandIconWell.addSubview(commandIcon)
        cy -= 10 + 20
        commandHeading.frame = NSRect(x: 16, y: cy, width: 256, height: 20)
        cy -= 4 + 18
        commandSubtitle.frame = NSRect(x: 16, y: cy, width: 256, height: 18)
        cy -= 10 + 20
        commandCap.wantsLayer = true
        commandCap.layer!.cornerRadius = Tokens.Radius.keyCap
        commandCap.layer!.cornerCurve = .continuous
        commandCap.layer!.backgroundColor = ink.withAlphaComponent(Tokens.keyCapFill).cgColor
        commandCap.layer!.borderWidth = highContrast ? 1 : 0
        commandCap.layer!.borderColor = highContrast ? ink.withAlphaComponent(0.50).cgColor : nil
        commandCap.frame = NSRect(x: (288 - 64) / 2, y: cy, width: 64, height: 20)
        cy -= 6 + 16
        commandTarget.frame = NSRect(x: 16, y: cy, width: 256, height: 16)
        commandCard.addSubview(commandIconWell)
        commandCard.addSubview(commandHeading)
        commandCard.addSubview(commandSubtitle)
        commandCard.addSubview(commandCap)
        commandCard.addSubview(commandTarget)

        previewCaption.frame = NSRect(x: 352, y: 34, width: 296, height: 16)
        hintBar.frame = NSRect(x: 346, y: 12, width: 308, height: 16)
        empty.frame = NSRect(x: 20, y: H - 126, width: 300, height: 18)
        closeBtn.frame = NSRect(x: 628, y: H - 32, width: 22, height: 22)
        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        closeBtn.dress("xmark", "Close command bar")
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.layer!.cornerRadius = 6
        closeBtn.layer!.cornerCurve = .continuous
        closeBtn.toolTip = "Close (Esc)"
        closeBtn.setAccessibilityLabel("Close command bar")
        closeBtn.target = closeBtn
        closeBtn.action = #selector(Press.fire)
        closeBtn.act = { [weak self] in self?.v.closeModal() }

        for s in [
            searchIcon, field, scopePill, position, across, down, rows, empty, quickOpenCard, commandCard,
            previewCaption, hintBar, closeBtn,
        ]
            as [NSView]
        {
            content.addSubview(s)
        }
        // Pool a fixed array of 7 reusable SwitcherRow views so keystrokes/arrows/scrolls allocate zero views or tracking areas.
        rowPool = (0..<7).map { _ in
            let r = SwitcherRow(frame: NSRect(x: 0, y: 0, width: 324, height: 44))
            r.isHidden = true
            rows.addSubview(r)
            return r
        }
        rebuildIndex()
        if scope == .tabs && tabItems.isEmpty {
            loadTabs(force: true)
        } else {
            loadTabsIfEnabled()
        }
    }

    func setScope(_ next: SwitcherScope, animated: Bool = true) {
        guard scope != next else { return }
        scope = next
        scopePill.update(next, animated: animated)
        if next == .tabs && tabItems.isEmpty && !hasLoadedTabs {
            loadTabs(force: true)
        }
        filter()
    }

    func rebuildIndex() {
        let all = v.ordered
        windowItems = all.map { t in
            let l = lines(t)
            return .window(tile: t, name: l.name, detail: l.detail, text: l.text, used: t.used)
        }
        byID = Dictionary(uniqueKeysWithValues: windowItems.map { ($0.tile.id, ($0.name, $0.detail)) })
        // Populate any instant bridge/hook tabs synchronously on frame 0.
        var instantTabs: [SwitcherItem] = []
        for t in all where !v.isConcealed(t) {
            let wt = byID[t.id]?.name ?? ""
            #if HOOKS
                if let hooked = Switcher.testTabsProvider?(t) {
                    instantTabs += makeTabItems(hooked, tile: t, windowName: wt)
                    continue
                }
            #endif
            if BrowserRegistry.shared.isBridgeConnected {
                let bTabs = BrowserRegistry.shared.bridgeTabs(
                    forWindowID: t.id, title: t.window?.title ?? wt, bundleID: t.app?.bundleIdentifier)
                instantTabs += makeTabItems(bTabs, tile: t, windowName: wt)
            }
        }
        if !instantTabs.isEmpty { tabItems = instantTabs }
        allCommands = buildCommands()
    }

    private func targetTileForCommand() -> Tile? {
        v.inside ?? v.pointed() ?? v.focus ?? v.ordered.first
    }

    private func buildCommands() -> [SwitcherCommand] {
        let target = targetTileForCommand()
        let isCompanion = target.map { v.isCompanionTile($0) } ?? false
        let targetName: String? = target.map { t in
            let base = byID[t.id]?.name ?? v.baseName(t)
            return base.isEmpty ? Copy.Strip.fallback(t.number) : String(base.prefix(24))
        }
        let concealed = target.map { v.isConcealed($0) } ?? false
        let recording = v.isRecordingWindow
        let watching = target.map { v.pageWatchMode(for: $0.id) != nil } ?? false
        let lensCap = Copy.cap(
            Copy.Key(id: "filterLenses", title: "Filter Lenses", key: "\\", mods: .hot, group: nil, symbol: nil))
        let cap = { (id: String) -> String in Copy.cap(Copy.key(id)) }
        var cmds: [SwitcherCommand] = [
            SwitcherCommand(
                id: "splitLast",
                title: v.splitPair != nil ? "Exit Split" : "Split with Last Window",
                subtitle: v.splitPair != nil ? "Return to canvas" : "50/50 side-by-side",
                symbol: "square.split.2x1",
                shortcutCap: cap("splitLast"),
                keywords: "split pair last mru side by side compare dual",
                targetLabel: nil),
            SwitcherCommand(
                id: "screenshot",
                title: "Screenshot Window",
                subtitle: "Capture window PNG",
                symbol: "camera",
                shortcutCap: cap("screenshot"),
                keywords: "capture png snap image screenshot photo",
                targetLabel: targetName),
            SwitcherCommand(
                id: "screenshotScreen",
                title: "Capture Screen (Real Display)",
                subtitle: "Screenshot primary display only",
                symbol: "display",
                shortcutCap: nil,
                keywords: "capture screen display desktop screenshot real monitor",
                targetLabel: nil),
        ]
        if recording {
            cmds.append(
                SwitcherCommand(
                    id: "stopRecording",
                    title: "Stop Recording",
                    subtitle: "Finish window video",
                    symbol: "stop.circle",
                    shortcutCap: cap("recordVideo"),
                    keywords: "stop record video capture movie finish",
                    targetLabel: nil))
        } else {
            cmds.append(
                SwitcherCommand(
                    id: "recordVideo",
                    title: "Record Window Video",
                    subtitle: "Record H.264 clip",
                    symbol: "record.circle",
                    shortcutCap: cap("recordVideo"),
                    keywords: "record video movie capture clip screen",
                    targetLabel: targetName))
        }
        cmds += [
            SwitcherCommand(
                id: "ocr",
                title: Copy.key("ocrWindow").title,
                subtitle: "Recognize text in window",
                symbol: "text.viewfinder",
                shortcutCap: cap("ocrWindow"),
                keywords: "ocr copy text read recognize extract scan",
                targetLabel: targetName),
            SwitcherCommand(
                id: "toggleConceal",
                title: concealed ? "Show Contents" : "Hide Contents",
                subtitle: concealed ? "Reveal hidden window" : "Blur for screen share",
                symbol: concealed ? "eye" : "eye.slash",
                shortcutCap: cap("conceal"),
                keywords: "hide show conceal reveal blur privacy share",
                targetLabel: targetName),
            SwitcherCommand(
                id: "rename",
                title: "Rename Window",
                subtitle: "Set a custom title",
                symbol: "pencil",
                shortcutCap: cap("rename"),
                keywords: "rename title label name edit",
                targetLabel: targetName),
            SwitcherCommand(
                id: "muteTab",
                title: "Mute / Unmute Tab",
                subtitle: "Toggle audible tab sound",
                symbol: "speaker.slash",
                shortcutCap: nil,
                keywords: "mute unmute sound audio tab quiet silence",
                targetLabel: nil),
            SwitcherCommand(
                id: "parkWorkspace",
                title: "Park Workspace",
                subtitle: "Save and close open windows",
                symbol: "archivebox",
                shortcutCap: nil,
                keywords: "park archive save workspace close stash",
                targetLabel: nil),
        ]
        if !isCompanion {
            cmds += [
                SwitcherCommand(
                    id: "switchBrowser",
                    title: "Switch Browser",
                    subtitle: "Reopen page in another browser",
                    symbol: "arrow.triangle.2.circlepath",
                    shortcutCap: nil,
                    keywords: "switch browser chrome safari firefox brave edge arc",
                    targetLabel: targetName),
                // Distilled 1.11.0 workbench tools
                SwitcherCommand(
                    id: "tabDrawer",
                    title: "Tab Drawer",
                    subtitle: "Browse and jump tabs",
                    symbol: "square.on.square",
                    shortcutCap: nil,
                    keywords: "tab drawer list strip tabs sidebar",
                    targetLabel: targetName),
            ]
        }
        cmds += [
            SwitcherCommand(
                id: "filterLenses",
                title: "Filter Lenses",
                subtitle: "Filter canvas by browser or profile",
                symbol: "line.3.horizontal.decrease.circle",
                shortcutCap: lensCap,
                keywords: "filter lens browser profile focus dim",
                targetLabel: nil),
            SwitcherCommand(
                id: "wipeCompare",
                title: "Wipe Compare",
                subtitle: "Overlay divider comparison",
                symbol: "rectangle.split.2x1",
                shortcutCap: nil,
                keywords: "wipe compare diff overlay slider split",
                targetLabel: nil),
            SwitcherCommand(
                id: "canvasZones",
                title: "Canvas Zones",
                subtitle: "Group windows into a zone",
                symbol: "rectangle.dashed",
                shortcutCap: nil,
                keywords: "zone canvas group frame area label",
                targetLabel: nil),
            SwitcherCommand(
                id: "pageCutout",
                title: "Pin Live Cutout",
                subtitle: "Pin a live cropped region",
                symbol: "crop",
                shortcutCap: nil,
                keywords: "cutout crop pin live region widget",
                targetLabel: targetName),
            SwitcherCommand(
                id: "pageWatch",
                title: watching ? "Stop Watching" : "Watch for Changes",
                subtitle: watching ? "Clear active change watch" : "Alert when page updates",
                symbol: "eye",
                shortcutCap: nil,
                keywords: "watch monitor change alert reload notify",
                targetLabel: targetName),
            SwitcherCommand(
                id: "scenes",
                title: "Saved Scenes",
                subtitle: "Restore or save layouts",
                symbol: "bookmark",
                shortcutCap: cap("scenes"),
                keywords: "scenes layout snapshot save restore preset",
                targetLabel: nil),
        ]
        cmds.append(
            SwitcherCommand(
                id: "pullWindow",
                title: Copy.Companion.pullHere,
                subtitle: "Adopt a desktop window onto the canvas",
                symbol: "arrow.down.backward.square",
                shortcutCap: nil,
                keywords: "pull bring back desktop window companion app restore",
                targetLabel: nil))
        return cmds
    }

    private func makeTabItems(_ tabs: [BrowserTab], tile t: Tile, windowName: String) -> [SwitcherItem] {
        tabs.map { tab in
            let dom = tab.domain.isEmpty ? "" : tab.domain
            let parts = ["Tab", dom, "in \(windowName)"].filter { !$0.isEmpty }
            let detail = parts.joined(separator: " \u{00B7} ")
            let text = "\(tab.title) \(dom) \(windowName) \(tab.audible ? "audio playing" : "")"
            return .tab(
                tile: t, tab: tab, windowName: windowName, detail: detail, text: text,
                used: t.used - (tab.active ? 0 : 0.01))
        }
    }

    /// Lazily reads open browser tab strips on `axQueue` when enabled (or forced on demand when the user selects
    /// the Tabs scope) and the MV3 ExtensionBridge is off.
    func loadTabsIfEnabled() {
        loadTabs(force: false)
    }

    func loadTabs(force: Bool = false) {
        guard force || Settings.shared.bool(.switcherTabs) else { return }
        guard !isLoadingTabs else { return }
        #if HOOKS
            if Switcher.testTabsProvider != nil { return }
        #endif
        guard !BrowserRegistry.shared.isBridgeConnected else { return }
        indexGen += 1
        let gen = indexGen
        let targets = v.ordered.filter { !$0.isWeb && $0.ax != nil && $0.pid != nil && !v.isConcealed($0) }.prefix(24)
            .map {
                (
                    id: $0.id, title: $0.window?.title ?? "", winName: byID[$0.id]?.name ?? "", ax: $0.ax,
                    pid: $0.pid!, bundle: $0.app?.bundleIdentifier, used: $0.used
                )
            }
        guard !targets.isEmpty else {
            isLoadingTabs = false
            hasLoadedTabs = true
            return
        }
        isLoadingTabs = true
        hasLoadedTabs = true
        axQueue.async { [weak self] in
            var collected:
                [(id: CGWindowID, tab: BrowserTab, winName: String, detail: String, text: String, used: Double)] = []
            for entry in targets {
                let tabs: [BrowserTab]
                #if HOOKS
                    if let loader = Switcher.testAsyncTabsLoader {
                        tabs = loader(entry.id)
                    } else {
                        tabs = BrowserRegistry.shared.tabs(
                            for: entry.id, windowTitle: entry.title, ax: entry.ax, pid: entry.pid,
                            bundleID: entry.bundle)
                    }
                #else
                    tabs = BrowserRegistry.shared.tabs(
                        for: entry.id, windowTitle: entry.title, ax: entry.ax, pid: entry.pid, bundleID: entry.bundle)
                #endif
                for tab in tabs {
                    let dom = tab.domain.isEmpty ? "" : tab.domain
                    let parts = ["Tab", dom, "in \(entry.winName)"].filter { !$0.isEmpty }
                    let detail = parts.joined(separator: " \u{00B7} ")
                    let text = "\(tab.title) \(dom) \(entry.winName) \(tab.audible ? "audio playing" : "")"
                    collected.append(
                        (
                            id: entry.id, tab: tab, winName: entry.winName, detail: detail, text: text,
                            used: entry.used - (tab.active ? 0 : 0.01)
                        ))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.indexGen == gen, self.v.switcher === self else { return }
                self.isLoadingTabs = false
                let alive = Dictionary(uniqueKeysWithValues: self.windowItems.map { ($0.tile.id, $0.tile) })
                self.tabItems = collected.compactMap { row in
                    guard let tile = alive[row.id] else { return nil }
                    return .tab(
                        tile: tile, tab: row.tab, windowName: row.winName, detail: row.detail, text: row.text,
                        used: row.used)
                }
                self.filter(isLiveRefresh: true)
            }
        }
    }

    /// A tile's two lines: your name for it, else its page title (without its own trailing dots); then profile + audio.
    func lines(_ t: Tile) -> (name: String, detail: String, text: String) {
        let title = v.isConcealed(t) ? Copy.Strip.hiddenTitle : t.window?.title ?? ""
        let own = v.tileNames[String(t.id)]
        let who = t.incognito ? Copy.Strip.incognito : t.profile ?? t.appName ?? ""
        let sound = t.media.says
        let n = own ?? (title.isEmpty ? Copy.Strip.fallback(t.number) : withoutDots(title))
        return (
            n,
            [own == nil || own == title ? "" : title, who, sound].filter { !$0.isEmpty }.joined(
                separator: " \u{00B7} "), "\(n) \(title) \(who) \(sound)"
        )
    }

    private func candidateItems() -> [SwitcherItem] {
        switch scope {
        case .all: windowItems + tabItems
        case .windows: windowItems
        case .tabs: tabItems
        }
    }

    private static func itemKey(_ item: SwitcherItem) -> String {
        switch item {
        case .window(let t, _, _, _, _): return "w:\(t.id)"
        case .tab(let t, let tab, _, _, _, _): return "t:\(t.id):\(tab.id)"
        }
    }

    private static func rowKey(_ row: CommandBarRow) -> String {
        switch row {
        case .item(let item): return itemKey(item)
        case .command(let cmd): return "c:\(cmd.id)"
        case .quickOpen: return "qo"
        }
    }

    func filter(isLiveRefresh: Bool = false) {
        let prevKey: String? = currentDisplayRow.map(Self.rowKey)
        let prevOrder: [String: Int] =
            isLiveRefresh && !shownItems.isEmpty
            ? Dictionary(uniqueKeysWithValues: shownItems.enumerated().map { (Self.itemKey($0.element), $0.offset) })
            : [:]
        let q = field.stringValue
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        let commandMode = trimmed.hasPrefix(">")

        // Swap leading glyph immediately on frame 0 so `>` mode reads like a command palette.
        searchIcon.image = commandMode ? Self.commandIconImage : Self.searchIconImage

        if commandMode {
            shownItems = []
            quickOpenItem = nil
            let order = commandBarOrder(allCommands, q)
            shownCommands = order.map { allCommands[$0] }
            displayRows = shownCommands.map { .command($0) }
        } else {
            let pool = candidateItems()
            let order = switcherOrder(pool.map { (text: $0.searchText, used: $0.used) }, q)
            var nextItems = order.map { pool[$0] }
            // On live background refreshes while the user is typing/navigating, keep already-visible rows in their
            // existing slots and append newly arrived matches after them so nothing jumps under the cursor or Enter key.
            if !prevOrder.isEmpty {
                let kept = nextItems.filter { prevOrder[Self.itemKey($0)] != nil }.sorted {
                    (prevOrder[Self.itemKey($0)] ?? Int.max) < (prevOrder[Self.itemKey($1)] ?? Int.max)
                }
                let added = nextItems.filter { prevOrder[Self.itemKey($0)] == nil }
                nextItems = kept + added
            }
            shownItems = nextItems
            let classified = classifyQuickOpenQuery(q)
            let isURLQuery: Bool = {
                if case .url = classified { return true }
                return false
            }()
            if !trimmed.isEmpty && !isURLQuery && (scope != .tabs || shownItems.isEmpty) {
                let cmdOrder = commandBarOrder(allCommands, q)
                shownCommands = cmdOrder.prefix(3).map { allCommands[$0] }
            } else {
                shownCommands = []
            }
            if isURLQuery, let classified {
                let bid = v.preferredBrowserForURL()
                quickOpenItem = SwitcherQuickOpen(
                    kind: classified, browserID: bid, browserName: BrowserRegistry.shared.shortName(bid))
            } else if shownItems.isEmpty && shownCommands.isEmpty, let classified {
                let bid = v.preferredBrowserForURL()
                quickOpenItem = SwitcherQuickOpen(
                    kind: classified, browserID: bid, browserName: BrowserRegistry.shared.shortName(bid))
            } else {
                quickOpenItem = nil
            }
            var built: [CommandBarRow] = shownItems.map { .item($0) }
            built += shownCommands.map { .command($0) }
            if let qo = quickOpenItem { built.append(.quickOpen(qo)) }
            displayRows = built
        }

        if let prevKey,
            let kept = displayRows.firstIndex(where: { Self.rowKey($0) == prevKey })
        {
            pick = kept
        } else if commandMode || (shownItems.isEmpty && !displayRows.isEmpty) {
            pick = 0
        } else {
            let topIsFocus =
                shownItems.first.map {
                    if case .window(let t, _, _, _, _) = $0 { return t === v.focus }
                    return false
                } ?? false
            pick = switcherFirstPick(rows: shownItems.count, query: q, topIsFocus: topIsFocus)
        }
        show()
        let said: String
        if let cmd = currentCommand {
            said = "Action: \(cmd.title)"
        } else if isQuickOpenSelected, let qo = quickOpenItem {
            said = "Quick open: \(qo.title)"
        } else {
            said =
                currentItem.map { [$0.name, $0.detail].filter { !$0.isEmpty }.joined(separator: ", ") }
                ?? empty.stringValue
        }
        if !said.isEmpty {
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [.announcement: said, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    func move(_ d: Int) {
        let count = totalRowCount
        guard count > 0 else { return }
        let was = pick
        pick = min(max(pick + d, 0), count - 1)
        show()
        if pick != was { haptic(.pass) }
        let announced: String?
        if let cmd = currentCommand {
            announced = "Action: \(cmd.title)"
        } else if isQuickOpenSelected, let qo = quickOpenItem {
            announced = "Quick open: \(qo.title)"
        } else if let item = currentItem {
            announced = [item.name, item.detail].filter { !$0.isEmpty }.joined(separator: ", ")
        } else {
            announced = nil
        }
        if let announced {
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [
                    .announcement: announced,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }

    func show() {
        let total = totalRowCount
        let fit = min(Int(rows.bounds.height / 44), rowPool.count)
        let start = max(0, min(pick - fit / 2, total - fit))
        let ink = v.ink
        let q = field.stringValue
        let bodyFont = Tokens.font(Tokens.body)
        let matchFont = NSFont.systemFont(ofSize: Tokens.body.size, weight: .semibold)
        let onAccentColor = NSColor(cgColor: Tokens.onAccent(v)) ?? .alternateSelectedControlTextColor
        let visibleSections = Set(displayRows.compactMap(\.sectionTitle))
        let showSections = visibleSections.count > 1
        var poolIdx = 0
        var prevSection: String?
        for n in start..<min(total, start + fit) {
            let on = n == pick
            let fg: NSColor = on ? onAccentColor : ink
            let y = rows.bounds.height - CGFloat(poolIdx + 1) * 44
            let r = rowPool[poolIdx]
            let row = displayRows[n]
            let sec = row.sectionTitle
            let header = showSections && sec != prevSection ? sec : nil
            let divider = poolIdx > 0 && sec != prevSection
            prevSection = sec
            poolIdx += 1
            switch row {
            case .item(let item):
                r.configure(
                    y: y, item: item, on: on, scope: scope, query: q,
                    sectionHeader: header, showDivider: divider,
                    v: v, ink: ink, fg: fg, bodyFont: bodyFont, matchFont: matchFont
                ) { [weak self] in
                    guard let self else { return }
                    withExtendedLifetime(self) {
                        self.pick = n
                        self.go()
                    }
                }
            case .command(let cmd):
                r.configureCommand(
                    y: y, command: cmd, on: on, query: q,
                    sectionHeader: header, showDivider: divider,
                    v: v, ink: ink, fg: fg, bodyFont: bodyFont, matchFont: matchFont
                ) { [weak self] in
                    guard let self else { return }
                    withExtendedLifetime(self) {
                        self.pick = n
                        self.go()
                    }
                }
            case .quickOpen(let qo):
                r.configureQuickOpen(
                    y: y, quickOpen: qo, on: on, showDivider: divider,
                    v: v, ink: ink, fg: fg, bodyFont: bodyFont
                ) { [weak self] in
                    guard let self else { return }
                    withExtendedLifetime(self) {
                        self.pick = n
                        self.go()
                    }
                }
            }
        }
        while poolIdx < rowPool.count {
            let r = rowPool[poolIdx]
            if !r.isHidden { r.isHidden = true }
            r.onClick = nil
            poolIdx += 1
        }
        empty.stringValue =
            total > 0
            ? ""
            : isCommandMode
                ? Copy.CommandBar.noActionMatch
                : scope == .tabs && tabItems.isEmpty
                    ? (isLoadingTabs
                        ? "Loading tabs\u{2026}"
                        : field.stringValue.isEmpty
                            ? "No open browser tabs."
                            : "No tab matches \"\(field.stringValue)\" (Tabs scope).")
                    : field.stringValue.isEmpty
                        ? "No windows yet. Type a URL, search, or > for actions."
                        : scope == .all
                            ? Copy.Switcher.noMatch(field.stringValue)
                            : "\(Copy.Switcher.noMatch(field.stringValue)) (\(scope.rawValue) scope)"
        position.stringValue =
            isCommandMode
            ? (total > fit
                ? "\(Copy.CommandBar.actionsSection) \u{00B7} \(Copy.Switcher.position(pick + 1, total))"
                : Copy.CommandBar.actionsSection)
            : (total > fit ? Copy.Switcher.position(pick + 1, total) : "")

        if let cmd = currentCommand {
            previewWrap.isHidden = true
            preview.isHidden = true
            quickOpenCard.isHidden = true
            commandCard.isHidden = false
            commandIcon.image = SwitcherRow.commandSymbol(cmd.symbol, pointSize: 22)
            commandHeading.stringValue = cmd.title
            commandSubtitle.stringValue = cmd.subtitle
            if let cap = cmd.shortcutCap, !cap.isEmpty {
                commandCap.stringValue = cap
                let cw = commandCap.intrinsicContentSize.width.rounded(.up) + 14
                commandCap.frame = NSRect(x: (288 - cw) / 2, y: commandCap.frame.origin.y, width: cw, height: 20)
                commandCap.isHidden = false
            } else {
                commandCap.isHidden = true
            }
            if let target = cmd.targetLabel, !target.isEmpty {
                commandTarget.stringValue = target
                commandTarget.isHidden = false
            } else {
                commandTarget.isHidden = true
            }
            previewCaption.stringValue = ""
            previewCaption.isHidden = true
        } else if isQuickOpenSelected, let qo = quickOpenItem {
            commandCard.isHidden = true
            previewWrap.isHidden = true
            preview.isHidden = true
            quickOpenCard.isHidden = false
            quickOpenHeading.stringValue = qo.headline
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: qo.browserID) {
                quickOpenIcon.image = NSWorkspace.shared.icon(forFile: appURL.path)
            } else {
                quickOpenIcon.image = NSImage(
                    systemSymbolName: qo.isURL ? "globe" : "magnifyingglass", accessibilityDescription: nil)
            }
            previewCaption.stringValue = "In \(qo.browserName)"
            previewCaption.isHidden = false
        } else {
            commandCard.isHidden = true
            quickOpenCard.isHidden = true
            previewWrap.isHidden = currentItem == nil
            preview.isHidden = currentItem == nil
            let (previewSurface, previewRect) =
                current.map { t -> (Any?, CGRect) in
                    if let hit = modalPreviewCache[t.id] { return (hit.surface, hit.rect) }
                    return v.latestSurface(for: t)
                } ?? (nil, CGRect(x: 0, y: 0, width: 1, height: 1))
            preview.contents = previewSurface
            preview.contentsRect = previewRect
            if case .tab(_, let tab, let winName, _, _, _) = currentItem {
                let cap = tab.domain.isEmpty ? "in \(winName)" : "\(tab.domain) \u{00B7} in \(winName)"
                previewCaption.stringValue = cap
                previewCaption.isHidden = false
            } else {
                previewCaption.stringValue = ""
                previewCaption.isHidden = true
            }
        }
    }

    private func executeQuickOpen(_ qo: SwitcherQuickOpen, incognito: Bool, split: Bool) {
        let v = self.v
        let anchor: Tile? =
            split
            ? (v.focus ?? v.ordered.first(where: \.staged))
            : nil
        v.closeModal(restoreFocus: false)
        #if HOOKS
            if let handler = Switcher.testQuickOpenHandler {
                handler(qo.url, qo.browserID, incognito, anchor)
                return
            }
        #endif
        if qo.isURL && !incognito && !split {
            v.openOrFocusURL(qo.url) { url in
                v.openURLInBrowser(url, browserID: qo.browserID, incognito: false, splitWith: nil)
            }
        } else {
            v.openURLInBrowser(qo.url, browserID: qo.browserID, incognito: incognito, splitWith: anchor)
        }
        log("switcher: quick open (\(qo.isURL ? "url" : "search"), incognito=\(incognito), split=\(split))")
    }

    private func executeCommand(_ cmd: SwitcherCommand) {
        let v = self.v
        let target = targetTileForCommand()
        let inPlace =
            ["screenshot", "screenshotScreen", "recordVideo", "stopRecording", "ocr", "muteTab", "pageWatch"].contains(
                cmd.id)
        v.closeModal(restoreFocus: inPlace)
        #if HOOKS
            if let handler = Switcher.testCommandHandler {
                handler(cmd.id)
                return
            }
        #endif
        switch cmd.id {
        case "splitLast":
            v.toggleSplitWithLast()
        case "screenshot":
            v.captureWindowScreenshot(for: target)
        case "screenshotScreen":
            v.captureScreenScreenshot()
        case "recordVideo":
            v.toggleWindowRecording(for: target)
        case "stopRecording":
            v.stopWindowRecording()
        case "ocr":
            v.ocrWindowText(for: target)
        case "toggleConceal":
            if let target { v.toggleConcealed([target]) } else { v.showToast(Copy.CommandBar.noTargetWindow) }
        case "rename":
            if let target { v.rename(target) } else { v.showToast(Copy.CommandBar.noTargetWindow) }
        case "muteTab":
            if !BrowserRegistry.shared.isBridgeConnected {
                v.showToast(Copy.CommandBar.muteNeedsBridge)
            } else {
                let audible = ExtensionBridge.shared.audibleTabs()
                let chosen =
                    target.flatMap { t in audible.first(where: { $0.windowID == t.id }) }
                    ?? audible.first
                if let chosen {
                    _ = ExtensionBridge.shared.toggleMute(chosen.id)
                } else {
                    v.showToast("No tab is playing audio.")
                }
            }
        case "parkWorkspace":
            v.parkWorkspaceItem()
        case "switchBrowser":
            if let target, !v.isCompanionTile(target), let menu = v.switchBrowserMenu(for: target) {
                let viewRect = v.cam.toView(target.layer.frame)
                let pt = NSPoint(
                    x: max(20, min(v.bounds.width - 20, viewRect.midX)),
                    y: max(20, min(v.bounds.height - 20, viewRect.midY)))
                menu.withIcons.popUp(positioning: nil, at: pt, in: v)
            } else {
                v.showToast(Copy.CommandBar.noTargetWindow)
            }
        case "pullWindow":
            v.showPullWindowMenu()
        case "tabDrawer":
            v.wbTabDrawerItem()
        case "filterLenses":
            v.wbFilterLensesItem()
        case "wipeCompare":
            v.wbWipeCompareItem()
        case "canvasZones":
            v.wbNewZoneItem()
        case "pageCutout":
            v.wbPageCutoutItem()
        case "pageWatch":
            v.wbToggleWatchItem()
        case "scenes":
            v.openScenes()
        default:
            break
        }
        log("command bar: ran \(cmd.id)")
    }

    func go(focusMode: Bool = false) {
        if let cmd = currentCommand {
            executeCommand(cmd)
            return
        }
        if isQuickOpenSelected, let qo = quickOpenItem {
            executeQuickOpen(qo, incognito: focusMode, split: false)
            return
        }
        guard let item = currentItem else { return }
        let t = item.tile
        let tab = item.browserTab
        let v = self.v
        log(
            "switcher: go to \(tab == nil ? "window" : "tab in window") \(t.id)\(focusMode ? " (focus)" : ""), scope \(scope.rawValue), row \(pick + 1) of \(shownItems.count)"
        )
        v.closeModal(restoreFocus: false)
        if focusMode { v.focusWindow(t) } else { v.jump(to: t) }
        if let tab, let pid = t.pid {
            let ax = t.ax
            let bundle = t.app?.bundleIdentifier
            axQueue.async {
                _ = BrowserRegistry.shared.activateTab(tab, ax: ax, pid: pid, bundleID: bundle)
            }
        }
    }

    /// Opens the selected window side-by-side in Split with the active tile (`⌥↩` in Switcher), or opens the
    /// Quick Open URL side-by-side in Split when Quick Open is selected.
    func openInSplit() {
        if let cmd = currentCommand {
            executeCommand(cmd)
            return
        }
        if isQuickOpenSelected, let qo = quickOpenItem {
            executeQuickOpen(qo, incognito: false, split: true)
            return
        }
        guard let item = currentItem else { return }
        let target = item.tile
        let tab = item.browserTab
        let v = self.v
        v.closeModal(restoreFocus: false)
        if let existing = v.split(of: target) {
            v.openSplit(existing, on: target)
        } else if let anchor = (v.focus.flatMap { $0 !== target ? $0 : nil })
            ?? v.ordered.first(where: { $0 !== target && $0.staged }),
            v.page == nil,
            v.splitHasRoom(),
            let pair = v.makeSplit(anchor, target, .even, mid: anchor.layer.position)
        {
            v.openSplit(pair, on: target)
        } else if v.page != nil {
            v.showToast(Copy.Toast.pageStays)
            return
        } else {
            v.showToast(
                !v.splitHasRoom()
                    ? "Not enough room to split. Switched to window."
                    : "No second window to split with. Switched to window.")
            v.jump(to: target)
        }
        if let tab, let pid = target.pid {
            let ax = target.ax
            let bundle = target.app?.bundleIdentifier
            axQueue.async {
                _ = BrowserRegistry.shared.activateTab(tab, ax: ax, pid: pid, bundleID: bundle)
            }
        }
        log("switcher: open in split with window \(target.id)")
    }

    func closeCurrent() {
        guard let item = currentItem else { return }
        haptic(.press)
        if let tab = item.browserTab {
            if tab.id.hasPrefix("ext:"), BrowserRegistry.shared.isBridgeConnected {
                _ = BrowserRegistry.shared.closeBridgeTab(tab)
                tabItems.removeAll { $0.browserTab?.id == tab.id }
                let oldPick = pick
                filter()
                if !shownItems.isEmpty {
                    pick = min(oldPick, shownItems.count - 1)
                    show()
                }
            } else {
                // AX-discovered tabs have no safe close handle: never fall through and close the whole parent window.
                haptic(.limit)
                let message = "Cannot close this tab from here. Turn on the optional browser extension in Settings."
                v.showToast(message)
                NSAccessibility.post(
                    element: panel, notification: .announcementRequested,
                    userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
            return
        }
        let t = item.tile
        v.requestClose(
            [t],
            onImmediateClose: { [weak self] in
                guard let self else { return }
                self.windowItems.removeAll { $0.tile.id == t.id }
                self.tabItems.removeAll { $0.tile.id == t.id }
                self.byID[t.id] = nil
                let oldPick = self.pick
                self.filter()
                if !self.shownItems.isEmpty {
                    self.pick = min(oldPick, self.shownItems.count - 1)
                    self.show()
                }
            })
    }

    func controlTextDidChange(_ n: Notification) { filter() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        if sel == #selector(NSResponder.deleteToBeginningOfLine(_:)), mods.contains(.command) {
            closeCurrent()
            return true
        }
        if sel == #selector(NSResponder.insertTab(_:)) {
            setScope(scope.next(), animated: false)
            return true
        }
        if sel == #selector(NSResponder.insertBacktab(_:)) {
            setScope(scope.prev(), animated: false)
            return true
        }
        if mods.contains(.command), let chars = NSApp.currentEvent?.charactersIgnoringModifiers {
            if chars == "1" {
                setScope(.all, animated: false)
                return true
            } else if chars == "2" {
                setScope(.windows, animated: false)
                return true
            } else if chars == "3" {
                setScope(.tabs, animated: false)
                return true
            }
        }
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            withExtendedLifetime(self) {
                if mods.contains(.option) {
                    openInSplit()
                } else {
                    go(focusMode: mods.contains(.shift))
                }
            }
        case #selector(NSResponder.cancelOperation(_:)):
            let v = self.v
            let back = wasApp
            v.closeModal(restoreFocus: back == nil)
            log("switcher: closed with Escape")
            back?.activate()
        default: return false
        }
        return true
    }
}

extension CanvasView {
    private final class BackdropPoolEntry {
        weak var owner: CanvasView?
        var backdrop: Backdrop
        var gen: Int = 0
        weak var priorResponder: NSResponder?
        weak var priorTile: Tile?
        var switcherLODWork: DispatchWorkItem?
        var switcherLODGen: UInt64 = 0
        init(owner: CanvasView, backdrop: Backdrop) {
            self.owner = owner
            self.backdrop = backdrop
        }
    }
    private static var pooledBackdrops: [ObjectIdentifier: BackdropPoolEntry] = [:]

    /// True while Switcher's 80 ms deferred `updateLOD` work item is armed (exposed for offscreen perf tests).
    var hasPendingSwitcherLODWork: Bool {
        Self.pooledBackdrops[ObjectIdentifier(self)]?.switcherLODWork != nil
    }

    private func obtainBackdrop(solid: Bool, light: Bool) -> Backdrop {
        Self.pooledBackdrops = Self.pooledBackdrops.filter { $0.value.owner != nil }
        let key = ObjectIdentifier(self)
        if let entry = Self.pooledBackdrops[key], entry.backdrop.isSolid == solid {
            entry.gen &+= 1
            let b = entry.backdrop
            b.layer?.removeAllAnimations()
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.001
                $0.allowsImplicitAnimation = false
                b.animator().alphaValue = 1
            }
            b.alphaValue = 1
            if b.superview != nil { b.removeFromSuperview() }
            b.configure(frame: bounds, light: light)
            return b
        }
        let b = Backdrop(frame: bounds, solid: solid, light: light)
        Self.pooledBackdrops[key] = BackdropPoolEntry(owner: self, backdrop: b)
        return b
    }

    // MARK: modal surfaces

    /// Shows `panel` over the backdrop: the camera stops where it is, every tile drops to 1 picture a second
    /// (updateLOD at rest), the world scales to 0.985 (the lens). top: the panel's top edge as a part of the
    /// window's height from the top; nil = in the middle.
    func openModal(_ kind: ModalKind, _ panel: NSView, top: CGFloat? = nil) {
        let rawResponder = window?.firstResponder
        let savedResponder: NSResponder? =
            if let tv = rawResponder as? NSTextView, tv.isFieldEditor, let owner = tv.delegate as? NSResponder {
                owner
            } else {
                rawResponder
            }
        let priorTile = inside ?? away
        closeNewWindowPopover(animated: false, restoreFocus: false)
        closeTabDrawer(animated: false, restoreFocus: false)
        cancelCutoutCrop()
        dismissWipeCompare()
        dismissQuickPeek()
        closeModal(animated: false, restoreFocus: false)
        endDirect(keep: true)
        leavePip()
        hideNearShade()
        hideHead()
        syncFocusGrabber()
        motion = .rest  // locked: the blur is over still content
        held = false
        rawL = nil
        leaveTile()
        endRename(commit: true, restoreFocus: false)
        peekAt(nil)
        let b = obtainBackdrop(solid: solidMaterials, light: HotSettings.shared.themeLight)
        let poolEntry = Self.pooledBackdrops[ObjectIdentifier(self)]
        poolEntry?.priorResponder = savedResponder
        poolEntry?.priorTile = priorTile
        poolEntry?.switcherLODWork?.cancel()
        poolEntry?.switcherLODWork = nil
        poolEntry?.switcherLODGen &+= 1
        b.panel = panel
        b.onClick = { [weak self] in
            self?.closeModal()
            log("modal: closed by a click outside")
        }
        panel.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        // The switcher is used a hundred times a day: its panel and backdrop are there on the first frame,
        // with no lens move. The sheet and the first-run card are rare: they fade in over 200 ms and grow
        // from 0.97 on a spring.
        let quick = kind == .switcher
        b.alphaValue = quick ? 1 : 0
        panel.alphaValue = quick ? 1 : 0  // The switcher shows and closes with no motion.
        b.wantsLayer = true
        panel.wantsLayer = true
        b.layer?.zPosition = 60
        panel.layer?.zPosition = 61
        addSubview(b)
        addSubview(panel)
        modal = (kind, b, panel, top)
        layoutModal()
        if quick {
            b.layoutSubtreeIfNeeded()
            panel.layoutSubtreeIfNeeded()
        }
        if !quick {
            NSAnimationContext.runAnimationGroup {
                $0.duration = Tokens.backdropIn
                $0.timingFunction = easeOut
                b.animator().alphaValue = 1
                panel.animator().alphaValue = 1
            }
        }
        // The sheet and first-run card only. backdrop: the lens to 0.985; panel.open (not the switcher):
        // 0.97 to 1 on a spring (0.28 s, damping 1). Reduce Motion: the fades only.
        if !calm, !quick {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Tokens.backdropIn)
            CATransaction.setAnimationTimingFunction(easeOut)
            lens.setAffineTransform(CGAffineTransform(scaleX: 0.985, y: 0.985))
            CATransaction.commit()
            if let l = panel.layer {
                let a = Tokens.spring("transform", Tokens.panelOpen)
                a.fromValue = NSValue(caTransform3D: scaled(l, 0.97))
                a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                l.add(a, forKey: "open")
            }
        }
        modalAt = CACurrentMediaTime()
        if quick {
            // Delay deferred updateLOD by 80 ms (cancelled on close or modal gen change) so Frame 0 of Backdrop +
            // Switcher composites cleanly without synchronous unlid/layout contention.
            let expectedGen = poolEntry?.switcherLODGen ?? 0
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                    let entry = Self.pooledBackdrops[ObjectIdentifier(self)],
                    entry.switcherLODGen == expectedGen,
                    self.modal?.kind == .switcher
                else { return }
                entry.switcherLODWork = nil
                self.updateLOD(force: true)
            }
            poolEntry?.switcherLODWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        } else {
            // A full pass at rest: the rates stay for 2 s, then every tile drops to 1 picture a second.
            updateLOD(force: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if let s = self, s.modal != nil, CACurrentMediaTime() - s.modalAt >= 2 { s.updateLOD(force: true) }
        }
        // VoiceOver goes into the panel: what lay behind it left its list
        NSAccessibility.post(element: self, notification: .layoutChanged, userInfo: [.uiElements: [panel]])
        log("modal: \(kind) open")
    }
    /// Repositions the active modal panel (honoring its top anchor and notch clearance) inside current canvas bounds.
    func layoutModal() {
        guard let m = modal else { return }
        if m.backdrop.frame != bounds { m.backdrop.frame = bounds }
        let s = m.panel.frame.size
        let safeMinX = bounds.minX + 16
        let safeMaxX = bounds.maxX - 16
        let safeMinY = bounds.minY + 16
        let safeMaxY = max(safeMinY, bounds.maxY - 16 - notchOverlap)
        let rawX = ((bounds.width - s.width) / 2).rounded()
        let rawY = (m.top.map { bounds.height * (1 - $0) - s.height } ?? (bounds.height - s.height) / 2).rounded()
        let x = min(max(safeMinX, rawX), max(safeMinX, safeMaxX - s.width))
        let y = min(max(safeMinY, rawY), max(safeMinY, safeMaxY - s.height))
        let origin = NSPoint(x: x, y: y)
        if m.panel.frame.origin != origin { m.panel.setFrameOrigin(origin) }
    }
    /// Closes the modal panel: it and the backdrop fade (140 ms), the lens comes back. The pictures come back
    /// with the next pass at rest (the 0.1 s timer), or with the flight that follows (glide's pass), never by a
    /// stream change in the middle of a move.
    func closeModal(animated: Bool = true, restoreFocus: Bool = true) {
        guard let m = modal else { return }
        modal = nil
        syncFocusGrabber()
        let cachedPreviews = switcher?.modalPreviewCache ?? [:]
        switcher?.modalPreviewCache.removeAll()
        switcher = nil
        if m.kind == .switcher { cancelCloseProbes() }
        if !cachedPreviews.isEmpty {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (id, entry) in cachedPreviews {
                if let t = tiles[id], t.paused != .concealed, t.sizing == nil, t.morphHold == nil {
                    show(t, entry.surface)
                    if t.unveil || isWaking(t) || t.paused == .stale || t.frostSpot != nil { firstPicture(t) }
                    t.pickFilter(cam.scale * (window?.backingScaleFactor ?? 2))
                }
            }
            CATransaction.commit()
        }
        scenesPanel = nil
        closeConfirm = nil
        tour = nil
        shortcutScroll = nil
        if let active = issueSession {
            issueSession = nil
            active.cleanup()
        }
        if m.kind == .firstRun {
            firstRunClosed = shownState == .firstRun
            firstRunAsked = false
            grantViews = []
        }
        // Clear backdrop click handler immediately so clicking a fading backdrop cannot dismiss a new modal.
        m.backdrop.onClick = nil
        m.backdrop.panel = nil
        let poolKey = ObjectIdentifier(self)
        let poolEntry = Self.pooledBackdrops[poolKey]
        poolEntry?.switcherLODWork?.cancel()
        poolEntry?.switcherLODWork = nil
        poolEntry?.switcherLODGen &+= 1
        let restoreTo = poolEntry?.priorResponder
        let restoreTile = poolEntry?.priorTile
        poolEntry?.priorResponder = nil
        poolEntry?.priorTile = nil
        if let restoreTo,
            restoreTo !== m.panel,
            let vResp = restoreTo as? NSView,
            vResp.window === window,
            !vResp.isDescendant(of: m.panel)
        {
            window?.makeFirstResponder(vResp)
        } else {
            window?.makeFirstResponder(self)
        }
        if restoreFocus, hold == .free, let t = restoreTile, tiles[t.id] === t, t.staged, t.paused == nil,
            focus === t, full?.id == t.id || inSplit(t) || centred === t || cam.near(tileView(t))
        {
            hold = .away(t, nil)
            if window?.isVisible == true { t.app?.activate() }
        }
        let views: [NSView] = [m.backdrop, m.panel]
        if animated, m.kind != .switcher {
            let key = ObjectIdentifier(self)
            let fadeGen = Self.pooledBackdrops[key]?.gen
            NSAnimationContext.runAnimationGroup({
                $0.duration = Tokens.panelClose
                $0.timingFunction = easeOut
                views.forEach { $0.animator().alphaValue = 0 }
            }) { [weak self] in
                let reused =
                    self?.modal?.backdrop === m.backdrop
                    || (fadeGen != nil && Self.pooledBackdrops[key]?.gen != fadeGen)
                views.forEach { v in
                    // Keep pooled backdrop attached if a new modal immediately reused it.
                    if v === m.backdrop, reused { return }
                    if v === m.backdrop { m.backdrop.setBlurActive(false) }
                    v.removeFromSuperview()
                }
            }
        } else {
            m.backdrop.setBlurActive(false)
            views.forEach { $0.removeFromSuperview() }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.backdropOut)
        CATransaction.setAnimationTimingFunction(easeOut)
        CATransaction.setDisableActions(!animated || calm)
        lens.setAffineTransform(.identity)
        CATransaction.commit()
        updateNearShade()
        NSAccessibility.post(element: self, notification: .layoutChanged)
        settled = false
        // a flight's raise and activation that waited for this panel (tick). A pick's jump replaces it
        // before that tick
        if afterFlight != nil || afterFlightPending { wake() }
    }

    // MARK: the switcher

    func openSwitcher(_ q: String = "") {
        if modal?.kind == .switcher { return closeModal() }
        let s = Switcher(self)
        s.wasApp = familyFront ? NSWorkspace.shared.frontmostApplication : nil
        // Populate rows, icons, and preview before attaching so Frame 0 never flashes an empty panel.
        s.field.stringValue = q
        s.filter()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        openModal(.switcher, s.panel, top: 0.28)
        switcher = s
        s.panel.layoutSubtreeIfNeeded()
        // Plain letters go to the field only while Chukki has the keyboard: the app comes to the front first.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(s.field)
        if let editor = s.field.currentEditor() as? NSTextView {
            editor.typingAttributes[.kern] = Tokens.switcherField.tracking
            editor.selectedRange = NSRange(location: (q as NSString).length, length: 0)
        }
        CATransaction.commit()
        log("switcher: open, query of \(q.count) letters, \(s.shown.count) rows, row \(s.pick + 1) picked")
    }

    // MARK: history

    /// Back and Forward in the menu: off at the ends of the history. A step on a copy moves nothing.
    func canGo(_ d: Int) -> Bool {
        var h = history
        return h.step(d, alive: { tiles[$0]?.staged == true }) != nil
    }
    /// The hot keys [ and ]: the window you worked in before, or after. Closed windows are skipped. viewOnly:
    /// the view goes there and no Chrome window is touched (do=back, do=forward).
    func goHistory(_ d: Int, viewOnly: Bool = false) {
        guard let id = history.step(d, alive: { self.tiles[$0]?.staged == true }), let t = tiles[id] else {
            return log("history: nothing \(d < 0 ? "back" : "forward")")
        }
        log("history: \(d < 0 ? "back" : "forward") to window \(t.id)\(viewOnly ? ", the view only" : "")")
        leaveTile()
        if viewOnly { return glide(to: tileView(t)) }
        historyMove = true
        jump(to: t)
        historyMove = false  // a step through the history is not a new entry in it
    }
}

/// A title without its own trailing dots ("...", "…", "."), so a cut adds one ellipsis, not "......".
func withoutDots(_ title: String) -> String {
    var s = Substring(title)
    while let c = s.last, c == "." || c == "\u{2026}" || c == " " { s.removeLast() }
    return s.isEmpty ? title : String(s)  // a title of dots alone stays as it is
}
