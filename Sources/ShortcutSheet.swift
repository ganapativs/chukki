// Shortcut sheet (DESIGN.md section 7): ⌘?, the hot key /, the toolbar's keyboard button or Help > Keyboard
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
                                ShortcutRow(k: $0, command: s.withCommand, compact: compact)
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
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                    )
                    .fixedSize()
            }
        }
        .frame(height: compact ? 19 : 20)
        .accessibilityElement(children: .combine)
    }
}

extension CanvasView {
    /// The sheet over the backdrop. Again (the same key or button) closes it, as do Escape and a click outside.
    func openShortcuts() {
        if modal?.kind == .sheet { return closeModal() }
        // 840: each of the 3 columns gets 242 points, room for the longest row ("New Incognito Window" and
        // its cap) without a cut. Height: the list's own.
        let sheetW = min(840, max(360, bounds.width - 48))
        let list = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 20) {
                Text(Copy.Sheet.title).font(Font(Tokens.font(Tokens.sheetTitle))).tracking(Tokens.sheetTitle.tracking)
                ShortcutList(columns: sheetW >= 720 ? 3 : 2)
            }.padding(28).frame(width: sheetW, alignment: .topLeading))
        let fitH = list.fittingSize.height.rounded(.up)
        let maxH = max(280, bounds.height - 48)
        let sheetH = min(fitH, maxH)
        let (panel, content) = glass(NSSize(width: sheetW, height: sheetH), radius: Tokens.Radius.sheet)
        if fitH > maxH {
            let scroll = NSScrollView(frame: content.bounds)
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.autoresizingMask = [.width, .height]
            list.frame = NSRect(x: 0, y: 0, width: sheetW, height: fitH)
            scroll.documentView = list
            content.addSubview(scroll)
        } else {
            list.frame = content.bounds
            list.autoresizingMask = [.width, .height]
            content.addSubview(list)
        }
        openModal(.sheet, panel)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)  // Escape comes here (keyDown)
        log("shortcuts: sheet open")
    }
}
