// Shortcut sheet (DESIGN.md section 7): ⌃⌥/ (or ⌘?), the toolbar's keyboard button or Help > Keyboard
// Shortcuts. 840 wide and as tall as its list, over the backdrop, with every key of Copy.keys and the gestures in
// six groups and three columns. The Shortcuts pane of Settings shows the same list (ShortcutList) in 3 compact columns.
import SwiftUI

/// The heads and the gestures use the theme's second ink. The system's grey was 3.2:1 on Ember's glass (measured on
/// screen).
var quiet: Color { Color(nsColor: .textColor).opacity(Tokens.inkSecondary) }
/// The level under it: the system draws lines and button fills from it. Left out, they take the text's colour.
var hair: Color { Color(nsColor: .textColor).opacity(0.07) }
extension View {
    /// What the tour and the report put on their glass; their test pictures have it too.
    func onGlass() -> some View { foregroundStyle(.primary, quiet, hair).buttonBorderShape(.capsule) }
}

/// Top "5 Essentials" summary strip above the full shortcut sheet so newcomers immediately learn the core 5 moves.
struct EssentialsShortcutBar: View {
    @ObservedObject var s = Settings.shared

    var body: some View {
        let mod = s.effectiveWithCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
        let essentials: [(title: String, cap: String)] = [
            ("Overview", "\u{2325}Tab"),
            ("Go to Window", "\(mod)K"),
            ("Focus Mode", "\(mod)\u{21A9}"),
            ("Split Focus", "\(mod)D"),
            ("Zen Mode", "\(mod)Z"),
        ]
        VStack(alignment: .leading, spacing: 6) {
            Text("5 ESSENTIALS")
                .font(Font(Tokens.font(Tokens.sheetHead)))
                .tracking(Tokens.sheetHead.tracking)
                .foregroundStyle(quiet)
            HStack(spacing: 10) {
                ForEach(essentials, id: \.title) { item in
                    HStack(spacing: 6) {
                        Text(item.cap)
                            .font(.system(size: Tokens.keyCap.size, weight: .semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 6)
                            .frame(minHeight: 18)
                            .background(
                                RoundedRectangle(cornerRadius: Tokens.Radius.keyCap, style: .continuous)
                                    .fill(Color.primary.opacity(Tokens.keyCapFill))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Tokens.Radius.keyCap, style: .continuous)
                                            .strokeBorder(
                                                Color.primary.opacity(highContrast ? 0.50 : 0.14),
                                                lineWidth: highContrast ? 1 : 0.5))
                            )
                        Text(item.title)
                            .font(.system(size: Tokens.caption.size, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// The groups of Copy.groups in `columns` columns, each row a command and its key cap, or a gesture and its symbol.
/// The caps follow Settings > Shortcuts.
struct ShortcutList: View {
    @ObservedObject var s = Settings.shared
    let columns: Int
    var columnSpacing: CGFloat = 28
    var compact = false

    var body: some View {
        let per = (Copy.groups.count + columns - 1) / columns
        HStack(alignment: .top, spacing: columnSpacing) {
            ForEach(0..<columns, id: \.self) { c in
                VStack(alignment: .leading, spacing: compact ? 14 : 18) {
                    ForEach(Array(Copy.groups.dropFirst(c * per).prefix(per)), id: \.self) { g in
                        VStack(alignment: .leading, spacing: compact ? 5 : 6) {
                            Text(g).font(Font(Tokens.font(Tokens.sheetHead))).tracking(Tokens.sheetHead.tracking)
                                .foregroundStyle(quiet)  // one size per rank: heads small, rows body
                            ForEach(Copy.keys.filter { $0.group == g }, id: \.id) {
                                ShortcutRow(k: $0, command: s.effectiveWithCommand, compact: compact)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

private struct ShortcutRow: View {
    let k: Copy.Key
    let command: Bool
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 3 : 8) {
            Text(k.title)
                .font(.system(size: compact ? 11 : Tokens.body.size))
                .lineLimit(1)
            Spacer(minLength: compact ? 3 : 8)
            if let sym = k.symbol {
                HStack(spacing: 2.5) {
                    Image(systemName: sym)
                    Text(k.key).lineLimit(1)
                }
                .font(.system(size: compact ? 9.8 : Tokens.caption.size))
                .foregroundStyle(quiet)
                .fixedSize()
            } else {
                Text(Copy.cap(k, command: command))
                    .font(.system(size: compact ? 10.5 : Tokens.keyCap.size, weight: .semibold))
                    .monospacedDigit()
                    .padding(.horizontal, compact ? 5 : 6)
                    .frame(minHeight: compact ? 17 : 18)
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.Radius.keyCap, style: .continuous)
                            .fill(Color.primary.opacity(Tokens.keyCapFill))
                            .overlay(
                                RoundedRectangle(cornerRadius: Tokens.Radius.keyCap, style: .continuous)
                                    .strokeBorder(
                                        Color.primary.opacity(highContrast ? 0.50 : 0.14),
                                        lineWidth: highContrast ? 1 : 0.5))
                    )
                    .fixedSize()
            }
        }
        .frame(height: compact ? 19 : 20)
        .accessibilityElement(children: .combine)
    }
}

/// Quick & modal shortcuts block shared by ShortcutSheet and Settings > Shortcuts.
struct QuickShortcutList: View {
    @ObservedObject var s = Settings.shared
    let columns: Int
    var compact = false

    var body: some View {
        let items = Copy.quickShortcuts(command: s.effectiveWithCommand)
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: compact ? 12 : 16), count: max(1, columns))
        VStack(alignment: .leading, spacing: compact ? 5 : 6) {
            Text(Copy.quickShortcutsTitle)
                .font(Font(Tokens.font(Tokens.sheetHead))).tracking(Tokens.sheetHead.tracking)
                .foregroundStyle(quiet)
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: compact ? 5 : 6) {
                ForEach(items) { item in
                    HStack(spacing: compact ? 4 : 6) {
                        Text(item.title)
                            .font(.system(size: compact ? 10.5 : Tokens.caption.size))
                            .foregroundStyle(quiet)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(item.cap)
                            .font(.system(size: compact ? 10 : Tokens.keyCap.size, weight: .semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 5)
                            .frame(minHeight: compact ? 16 : 17)
                            .background(
                                RoundedRectangle(cornerRadius: Tokens.Radius.keyCap, style: .continuous)
                                    .fill(Color.primary.opacity(Tokens.keyCapFill))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Tokens.Radius.keyCap, style: .continuous)
                                            .strokeBorder(
                                                Color.primary.opacity(highContrast ? 0.50 : 0.14),
                                                lineWidth: highContrast ? 1 : 0.5))
                            )
                            .fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

extension CanvasView {
    /// The sheet over the backdrop. Again (the same key or button) closes it, as do Escape and a click outside.
    func openShortcuts() {
        if modal?.kind == .sheet { return closeModal() }
        // 840: each of the 3 columns gets 242 points, room for the longest row ("New Incognito Window" and
        // its cap) without a cut. Height: the list's own.
        let sheetW = min(840, max(360, bounds.width - 48))
        let cols = sheetW >= 720 ? 3 : 2
        let list = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    Text(Copy.Sheet.title).font(Font(Tokens.font(Tokens.sheetTitle))).tracking(
                        Tokens.sheetTitle.tracking)
                    Spacer()
                    Button { [weak self] in
                        self?.closeModal()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(quiet)
                    .help("Close (Esc)")
                    .accessibilityLabel("Close keyboard shortcuts")
                }
                EssentialsShortcutBar()
                ShortcutList(columns: cols)
                QuickShortcutList(columns: cols)
            }.padding(28).frame(width: sheetW, alignment: .topLeading))
        let fitH = list.fittingSize.height.rounded(.up)
        let maxH = max(280, bounds.height - 48)
        let sheetH = min(fitH, maxH)
        let (panel, content) = glass(NSSize(width: sheetW, height: sheetH), radius: Tokens.Radius.sheet)
        panel.setAccessibilityElement(false)
        panel.setAccessibilityRole(.sheet)
        panel.setAccessibilityLabel(Copy.Sheet.title)
        if fitH > maxH {
            let scroll = NSScrollView(frame: content.bounds)
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.autoresizingMask = [.width, .height]
            list.frame = NSRect(x: 0, y: 0, width: sheetW, height: fitH)
            scroll.documentView = list
            content.addSubview(scroll)
            shortcutScroll = scroll
        } else {
            list.frame = content.bounds
            list.autoresizingMask = [.width, .height]
            content.addSubview(list)
            shortcutScroll = nil
        }
        openModal(.sheet, panel)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)  // Escape comes here (keyDown)
        log("shortcuts: sheet open")
    }
    /// Handles keyboard scrolling for an overflowing ShortcutSheet. Returns true when handled.
    func scrollShortcutSheet(keyCode: Int) -> Bool {
        guard let scroll = shortcutScroll, let doc = scroll.documentView else { return false }
        let clip = scroll.contentView
        let maxY = max(0, doc.bounds.height - clip.bounds.height)
        guard maxY > 0 else { return false }
        let curY = clip.bounds.origin.y
        let delta: CGFloat? =
            switch keyCode {
            case 125: 48  // Down
            case 126: -48  // Up
            case 121, 49: clip.bounds.height * 0.85  // Page Down / Space
            case 116: -clip.bounds.height * 0.85  // Page Up
            default: nil
            }
        guard let delta else { return false }
        let nextY = min(max(curY + delta, 0), maxY)
        clip.scroll(to: NSPoint(x: 0, y: nextY))
        scroll.reflectScrolledClipView(clip)
        return true
    }
}
