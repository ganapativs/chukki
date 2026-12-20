// Switcher (DESIGN.md section 6, Teleport): the hot key J, the toolbar's magnifying glass or View > Go to Window…;
// type part of a name, title or profile, Return flies there. Also the modal pieces the switcher, shortcut sheet and
// first-run card share: backdrop and lens; and the history of windows you worked in ([ and ], View > Back and
// Forward).
import AppKit
import Carbon.HIToolbox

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

enum ModalKind { case switcher, sheet, firstRun }

/// The blur under a modal panel, over the whole window: the full-screen material, dimmed (black 0.30, Paper 0.10),
/// so the panel's glass is not glass on grey glass. A click on it closes the panel; scroll and pinch stop here, so
/// the camera stays still under the blur. Reduce Transparency: a solid scrim (black 0.35).
final class Backdrop: NSView {
    var onClick: (() -> Void)?
    init(frame: NSRect, solid: Bool, light: Bool) {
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
        let d = NSView(frame: bounds)
        d.wantsLayer = true
        d.layer!.backgroundColor = Tokens.veil(light: light).cgColor
        d.autoresizingMask = [.width, .height]
        addSubview(d)
    }
    required init?(coder: NSCoder) { fatalError() }
    // the blur inside takes no clicks of its own
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }
    override func mouseDown(with e: NSEvent) { onClick?() }
    override func rightMouseDown(with e: NSEvent) { onClick?() }
    override func scrollWheel(with e: NSEvent) {}
    override func magnify(with e: NSEvent) {}
    override func smartMagnify(with e: NSEvent) {}
}

/// One row of the switcher: a click goes there.
final class SwitcherRow: NSView {
    var onClick: (() -> Void)?
    var ink = NSColor.white, picked = false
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
    override func mouseEntered(with e: NSEvent) { if !picked { tint(layer!, ink, 0.06, Tokens.hoverIn) } }
    override func mouseExited(with e: NSEvent) { if !picked { tint(layer!, ink, 0, Tokens.hoverOut) } }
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

/// The switcher's panel, 640 wide and as tall as its rows (4 to 7, counted at open): the field and the rows on the
/// left, the picked window's picture on the right (its tile's own picture: no new stream), plus a subtle shortcut
/// hint strip below the preview.
final class Switcher: NSObject, NSTextFieldDelegate {
    unowned let v: CanvasView
    let panel: NSView, field = NSTextField(), rows: SwitcherRows, preview = CALayer(), previewWrap = CALayer()
    let empty: NSTextField, position: NSTextField, hintBar: NSTextField
    // Pre-computed per-tile search index built once at open so keystrokes and arrows never rebuild strings.
    var indexed: [(tile: Tile, name: String, detail: String, text: String)] = []
    var byID: [CGWindowID: (name: String, detail: String)] = [:]
    // the family app that had the keys (Chrome, X): Escape gives them back
    var shown: [Tile] = [], pick = 0, wasApp: NSRunningApplication?
    var current: Tile? { shown.indices.contains(pick) ? shown[pick] : nil }

    init(_ v: CanvasView) {
        self.v = v
        let n = CGFloat(min(max(v.ordered.count, 4), 7))
        let H = 80 + 44 * n  // 24 above the field, 30 field, 18 to the rows, 8 below them
        let (p, content) = glass(NSSize(width: 640, height: H), radius: Tokens.Radius.switcher)
        let ink = v.ink
        panel = p
        rows = SwitcherRows(frame: NSRect(x: 8, y: 8, width: 304, height: 44 * n))
        empty = textLabel("", Tokens.body, ink.withAlphaComponent(Tokens.inkSecondary))
        position = textLabel("", Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary))
        position.alignment = .right
        hintBar = textLabel(
            "\u{21A9} Open   \u{21E7}\u{21A9} Focus   \u{2318}\u{232B} Close   \u{238B} Dismiss",
            Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary))
        hintBar.alignment = .center
        super.init()
        rows.onStep = { [unowned self] d in self.move(d) }
        // Crisp leading search glyph anchors the command palette visually.
        let searchIcon = NSImageView(frame: NSRect(x: 18, y: H - 48, width: 18, height: 18))
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        searchIcon.contentTintColor = ink.withAlphaComponent(Tokens.inkTertiary)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Tokens.font(Tokens.switcherField)
        field.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        field.delegate = self
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(
            string: Copy.Switcher.placeholder,
            attributes: [
                .font: Tokens.font(Tokens.switcherField), .kern: Tokens.switcherField.tracking,
                .foregroundColor: ink.withAlphaComponent(Tokens.inkTertiary),
            ])
        field.setAccessibilityLabel(Copy.Switcher.placeholder)
        field.frame = NSRect(x: 42, y: H - 54, width: 202, height: 30)
        position.frame = NSRect(x: 244, y: H - 47, width: 60, height: 16)
        let across = NSBox(frame: NSRect(x: 0, y: H - 68, width: 320, height: 1))
        let down = NSBox(frame: NSRect(x: 320, y: 0, width: 1, height: H))
        across.boxType = .separator
        down.boxType = .separator
        // The preview in the tiles' own shape (288 wide), centred in its slot with soft ambient elevation.
        let slotH = max(140, H - 56)
        let ph = min((288 * CanvasView.tileSize.height / CanvasView.tileSize.width).rounded(), min(216, slotH))
        let py = 36 + ((H - 52 - ph) / 2).rounded()
        previewWrap.frame = CGRect(x: 336, y: py, width: 288, height: ph)
        previewWrap.cornerRadius = Tokens.Radius.tile
        previewWrap.cornerCurve = .continuous
        if !solidMaterials {
            previewWrap.shadowColor = NSColor.black.cgColor
            previewWrap.shadowOpacity = Settings.shared.theme.light ? 0.16 : 0.42
            previewWrap.shadowRadius = 14
            previewWrap.shadowOffset = CGSize(width: 0, height: -4)
        }
        preview.frame = previewWrap.bounds
        preview.contentsGravity = .resizeAspect
        preview.cornerRadius = Tokens.Radius.tile
        preview.cornerCurve = .continuous
        preview.masksToBounds = true
        preview.borderWidth = Tokens.hairline
        preview.borderColor = ink.withAlphaComponent(Tokens.previewEdge).cgColor
        preview.actions = ["contents": NSNull()]
        previewWrap.addSublayer(preview)
        content.layer!.addSublayer(previewWrap)
        hintBar.frame = NSRect(x: 326, y: 12, width: 308, height: 16)
        empty.frame = NSRect(x: 20, y: H - 98, width: 284, height: 18)
        for s in [searchIcon, field, position, across, down, rows, empty, hintBar] as [NSView] { content.addSubview(s) }
        rebuildIndex()
    }

    func rebuildIndex() {
        let all = v.ordered
        indexed = all.map { t in
            let l = lines(t)
            return (t, l.name, l.detail, l.text)
        }
        byID = Dictionary(uniqueKeysWithValues: indexed.map { ($0.tile.id, ($0.name, $0.detail)) })
    }

    /// A tile's two lines: your name for it, else its page title (without its own trailing dots: the cut adds
    /// one ellipsis); then the title (when your name took its place and differs from it), the profile, and
    /// "Playing audio" when the strip shows its sound mark (typing "audio" lists them).
    func lines(_ t: Tile) -> (name: String, detail: String, text: String) {
        let title = t.window?.title ?? ""
        let own = v.tileNames[String(t.id)]
        let who = t.incognito ? Copy.Strip.incognito : t.profile ?? t.appName ?? ""  // typing "X" finds X
        let sound = t.media.says
        let n = own ?? (title.isEmpty ? Copy.Strip.fallback(t.number) : withoutDots(title))
        return (
            n,
            [own == nil || own == title ? "" : title, who, sound].filter { !$0.isEmpty }.joined(
                separator: " \u{00B7} "), "\(n) \(title) \(who) \(sound)"
        )
    }
    private func cachedLines(_ t: Tile) -> (name: String, detail: String) {
        if let hit = byID[t.id] { return hit }
        let x = lines(t)
        return (x.name, x.detail)
    }
    func filter() {
        let q = field.stringValue
        shown = switcherOrder(indexed.map { (text: $0.text, used: $0.tile.used) }, q).map { indexed[$0].tile }
        pick = switcherFirstPick(rows: shown.count, query: q, topIsFocus: shown.first.map { $0 === v.focus } ?? false)
        show()
        let said =
            current.map {
                let l = cachedLines($0)
                return [l.name, l.detail].filter { !$0.isEmpty }.joined(separator: ", ")
            } ?? empty.stringValue  // VoiceOver hears the row Return takes, or that nothing matches.
        if !said.isEmpty {
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [.announcement: said, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    /// Arrows or a scroll: the next row. VoiceOver reads the new pick out (the field keeps the keyboard, so
    /// nothing else would say it).
    func move(_ d: Int) {
        guard !shown.isEmpty else { return }
        let was = pick
        pick = min(max(pick + d, 0), shown.count - 1)
        show()
        if pick != was { haptic(.pass) }
        if let t = current {
            let l = cachedLines(t)
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [
                    .announcement: [l.name, l.detail].filter { !$0.isEmpty }.joined(separator: ", "),
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }
    /// At rest only (the camera is locked): the rows around the pick (as many as the panel holds), the picture
    /// of the pick, and "4 of 14" when more rows wait.
    func show() {
        rows.subviews.forEach { $0.removeFromSuperview() }
        let fit = Int(rows.bounds.height / 44)
        let start = max(0, min(pick - fit / 2, shown.count - fit))
        let ink = v.ink
        let q = field.stringValue
        let bodyFont = Tokens.font(Tokens.body)
        let matchFont = NSFont.systemFont(ofSize: Tokens.body.size, weight: .semibold)
        for (n, t) in shown.enumerated().dropFirst(start).prefix(fit) {
            let on = n == pick
            let fg = on ? NSColor.alternateSelectedControlTextColor : ink
            let l = cachedLines(t)
            let r = SwitcherRow(
                frame: NSRect(x: 0, y: rows.bounds.height - CGFloat(n - start + 1) * 44, width: 304, height: 44))
            r.wantsLayer = true
            r.layer!.cornerRadius = Tokens.Radius.button
            r.layer!.cornerCurve = .continuous
            r.layer!.backgroundColor = on ? Tokens.accentFill(v) : nil
            r.ink = fg
            r.picked = on
            r.onClick = { [unowned self] in
                withExtendedLifetime(self) {
                    self.pick = n
                    self.go()
                }
            }
            var x: CGFloat = 12
            if let c = v.colour(t) {
                let d = CALayer()
                d.frame = CGRect(x: x, y: 18, width: 8, height: 8)
                d.cornerRadius = 4
                d.backgroundColor = c.cgColor
                r.layer!.addSublayer(d)
            }
            x += 14  // the dot's column always: every key cap at one x
            if t.number >= 1, t.number <= 9 {
                let cap = textLabel(
                    Copy.jumpCap(t.number), Tokens.keyCap, fg.withAlphaComponent(on ? 1 : Tokens.inkSecondary))
                cap.alignment = .center
                cap.wantsLayer = true
                cap.layer!.cornerRadius = Tokens.Radius.keyCap
                cap.layer!.backgroundColor = fg.withAlphaComponent(on ? 0.22 : Tokens.keyCapFill).cgColor
                let w = cap.intrinsicContentSize.width.rounded(.up) + 10
                cap.frame = NSRect(x: x, y: 13, width: w, height: 18)
                r.addSubview(cap)
                x += w + 8
            }
            if let m = v.letter(t) {  // The profile's letter, as in the strip
                let o = textLabel(m, Tokens.monoLetter, fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary))
                o.alignment = .center
                o.wantsLayer = true
                o.layer!.cornerRadius = 8
                o.layer!.backgroundColor = fg.withAlphaComponent(on ? 0.22 : Tokens.monogram).cgColor
                o.frame = NSRect(x: x, y: 14, width: 16, height: 16)
                r.addSubview(o)
                x += 22
            }
            let a = textLabel(l.name, Tokens.body, fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary))
            if !q.isEmpty {
                a.attributedStringValue = highlightedTitle(
                    l.name, query: q, base: fg.withAlphaComponent(on ? 0.85 : Tokens.inkSecondary),
                    match: fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary), font: bodyFont, boldFont: matchFont)
            }
            let b = textLabel(l.detail, Tokens.caption, fg.withAlphaComponent(on ? 0.8 : Tokens.inkSecondary))
            a.frame = NSRect(x: x, y: l.detail.isEmpty ? 13 : 21, width: 292 - x, height: 17)
            b.frame = NSRect(x: x, y: 5, width: 292 - x, height: 15)
            r.addSubview(a)
            r.addSubview(b)
            r.setAccessibilityElement(true)
            r.setAccessibilityRole(.button)
            r.setAccessibilitySelected(on)
            r.setAccessibilityLabel([l.name, l.detail].filter { !$0.isEmpty }.joined(separator: ", "))
            rows.addSubview(r)
        }
        empty.stringValue =
            !shown.isEmpty
            ? "" : field.stringValue.isEmpty ? Copy.State.emptyTitle : Copy.Switcher.noMatch(field.stringValue)
        position.stringValue = shown.count > fit ? Copy.Switcher.position(pick + 1, shown.count) : ""
        previewWrap.isHidden = current == nil
        preview.isHidden = current == nil
        preview.contents = current?.layer.contents
        // a grown picture: its window's part
        preview.contentsRect = current?.layer.contentsRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    /// Return or a click: the panel closes, the view flies to the window and it gets the keyboard.
    /// Shift-Return jumps straight into Focus mode.
    func go(focusMode: Bool = false) {
        guard let t = current else { return }
        let v = self.v
        log(
            "switcher: go to window \(t.id)\(focusMode ? " (focus)" : ""), row \(pick + 1) of \(shown.count), query of \(field.stringValue.count) letters"
        )  // the text of a query is not kept on disk
        v.closeModal()  // this switcher goes with it: nothing below reads self
        if focusMode { v.focusWindow(t) } else { v.jump(to: t) }
    }
    func closeCurrent() {
        guard let t = current else { return }
        haptic(.press)
        indexed.removeAll { $0.tile.id == t.id }
        byID[t.id] = nil
        v.closeWindow(t)
        let oldPick = pick
        filter()
        if !shown.isEmpty {
            pick = min(oldPick, shown.count - 1)
            show()
        }
    }
    func controlTextDidChange(_ n: Notification) { filter() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        if sel == #selector(NSResponder.deleteToBeginningOfLine(_:)), mods.contains(.command) {
            closeCurrent()
            return true
        }
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)):
            withExtendedLifetime(self) { go(focusMode: mods.contains(.shift)) }
        case #selector(NSResponder.cancelOperation(_:)):
            let v = self.v
            let back = wasApp
            v.closeModal()
            log("switcher: closed with Escape")
            back?.activate()  // the keyboard goes back where it was
        default: return false
        }
        return true
    }
}

extension CanvasView {
    // MARK: modal surfaces

    /// Shows `panel` over the backdrop: the camera stops where it is, every tile drops to 1 picture a second
    /// (updateLOD at rest), the world scales to 0.985 (the lens). top: the panel's top edge as a part of the
    /// window's height from the top; nil = in the middle.
    func openModal(_ kind: ModalKind, _ panel: NSView, top: CGFloat? = nil) {
        closeModal(animated: false)
        motion = .rest  // locked: the blur is over still content
        leaveTile()
        endRename(commit: true)
        peekAt(nil)
        let b = Backdrop(frame: bounds, solid: solidMaterials, light: Settings.shared.theme.light)
        b.onClick = { [weak self] in
            self?.closeModal()
            log("modal: closed by a click outside")
        }
        let s = panel.frame.size
        let y = top.map { bounds.height * (1 - $0) - s.height } ?? (bounds.height - s.height) / 2
        // a window narrower than the panel: its left edge stays on screen
        panel.frame.origin = NSPoint(x: max(16, ((bounds.width - s.width) / 2).rounded()), y: max(16, y.rounded()))
        panel.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        // The switcher is used a hundred times a day: its panel and backdrop are there on the first frame,
        // with no lens move. The sheet and the first-run card are rare: they fade in over 200 ms and grow
        // from 0.97 on a spring.
        let quick = kind == .switcher
        b.alphaValue = quick ? 1 : 0
        panel.alphaValue = quick ? 1 : 0  // The switcher shows and closes with no motion.
        b.wantsLayer = true
        panel.wantsLayer = true
        b.layer?.zPosition = 8
        panel.layer?.zPosition = 9
        addSubview(b)
        addSubview(panel)
        modal = (kind, b, panel)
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
        updateLOD(force: true)  // a full pass, at rest: the rates stay for 2 s, then every tile to 1 picture a second
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if let s = self, s.modal != nil, CACurrentMediaTime() - s.modalAt >= 2 { s.updateLOD(force: true) }
        }
        // VoiceOver goes into the panel: what lay behind it left its list
        NSAccessibility.post(element: self, notification: .layoutChanged, userInfo: [.uiElements: [panel]])
        log("modal: \(kind) open")
    }
    /// Closes the modal panel: it and the backdrop fade (140 ms), the lens comes back. The pictures come back
    /// with the next pass at rest (the 0.1 s timer), or with the flight that follows (glide's pass), never by a
    /// stream change in the middle of a move.
    func closeModal(animated: Bool = true) {
        guard let m = modal else { return }
        modal = nil
        switcher = nil
        if m.kind == .firstRun {
            firstRunClosed = shownState == .firstRun
            firstRunAsked = false
            grantViews = []
        }
        window?.makeFirstResponder(self)
        let views: [NSView] = [m.backdrop, m.panel]
        if animated, m.kind != .switcher {
            NSAnimationContext.runAnimationGroup({
                $0.duration = Tokens.panelClose
                $0.timingFunction = easeOut
                views.forEach { $0.animator().alphaValue = 0 }
            }) { views.forEach { $0.removeFromSuperview() } }
        } else {
            views.forEach { $0.removeFromSuperview() }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.backdropOut)
        CATransaction.setAnimationTimingFunction(easeOut)
        CATransaction.setDisableActions(!animated || calm)
        lens.setAffineTransform(.identity)
        CATransaction.commit()
        NSAccessibility.post(element: self, notification: .layoutChanged)
        settled = false
        // a flight's raise and activation that waited for this panel (tick). A pick's jump replaces it
        // before that tick
        if afterFlight != nil { wake() }
    }

    // MARK: the switcher

    func openSwitcher(_ q: String = "") {
        if modal?.kind == .switcher { return closeModal() }
        let s = Switcher(self)
        s.wasApp = familyFront ? NSWorkspace.shared.frontmostApplication : nil
        openModal(.switcher, s.panel, top: 0.28)
        switcher = s
        // Plain letters go to the field only while Chukki has the keyboard: the app comes to the front first.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(s.field)
        (s.field.currentEditor() as? NSTextView)?.typingAttributes[.kern] = Tokens.switcherField.tracking
        s.field.stringValue = q
        s.filter()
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
