// Settings window: the standard Mac settings window, 5 toolbar panes (Appearance, Canvas, Music, Shortcuts, General)
// laid out at 660 pt width with compact visual cards and 2-column groupings so panes fit laptop screens cleanly.
// SwiftUI forms in an AppKit window. Every change applies at once.
import SwiftUI

enum SettingsWindow {
    static var window: NSWindow?
    // open=settings <pane> in settings.request
    static let paneNames = ["appearance", "canvas", "music", "shortcuts", "general"]
    static var shownAt = 0.0  // a window asked for before this does not take the keyboard from Settings (mayFront)
    static var closeToken: NSObjectProtocol?
    private static var releaseWork: DispatchWorkItem?
    /// The window and its 5 panes; built at the first open, and again after `release`.
    static func make() -> NSWindow {
        let tabs = Panes()
        tabs.tabStyle = .toolbar
        let c = Copy.Pref.self
        let panes: [(String, String, AnyView)] = [
            (c.appearance, "paintpalette", AnyView(AppearancePane())),
            (c.canvas, "square.grid.3x3", AnyView(CanvasPane())),
            (c.music, "music.note", AnyView(MusicPane())),
            (c.shortcuts, "keyboard", AnyView(ShortcutsPane())),
            (c.general, "gearshape", AnyView(GeneralPane())),
        ]
        for (title, icon, pane) in panes {
            let h = NSHostingController(
                rootView: SettingsScrollWrap(content: pane.formStyle(.grouped)))
            h.title = title
            let item = NSTabViewItem(viewController: h)
            item.label = title
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        let w = NSWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable]
        w.toolbarStyle = .preference
        w.isReleasedWhenClosed = false
        // it opens over the full-screen canvas, not on another Space
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        tabs.fit(animate: false)
        w.center()
        // 30 s after it closes the window and its panes are let go (the swatches stay in
        // AppearancePane.cache): a window you opened once is not 5 SwiftUI trees for the rest of the run.
        closeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: w, queue: .main
        ) { _ in
            Backgrounds.settingsOpen = false
            Backgrounds.clearActivePlate()
            releaseWork?.cancel()
            let work = DispatchWorkItem { release() }
            releaseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
        }
        return w
    }
    /// Not while it shows. Also asked by macOS's memory warning (CanvasView.relieve).
    static func release() {
        releaseWork?.cancel()
        releaseWork = nil
        if let w = window {
            guard !w.isVisible, !NSApp.isHidden else { return }
            window = nil
            closeToken.map(NotificationCenter.default.removeObserver)
            closeToken = nil
        }
        AppearancePane.cache.removeAll()
        AppearancePane.lastCacheKey = ""
        AppearancePane.clearDrawGenerations()
        if !Settings.shared.theme.multiPlane { Backgrounds.clearCache() }
    }
    /// Command-comma, the gear in the toolbar, or open=settings [pane] in settings.request (pane: an index of
    /// paneNames; nil keeps the one shown).
    static func show(pane: Int? = nil) {
        shownAt = CACurrentMediaTime()
        releaseWork?.cancel()
        releaseWork = nil
        SoundFX.warm()
        Backgrounds.settingsOpen = true
        let w = window ?? make()
        window = w
        if let pane, let tabs = w.contentViewController as? Panes, tabs.tabViewItems.indices.contains(pane) {
            tabs.selectedTabViewItemIndex = pane
        }
        // With the keyboard in a tile the system's "main" screen is the hidden display, and center() put
        // Settings there, unseen. From the hidden display, or no screen, it comes to the canvas's screen, a
        // little above the middle; on any real screen it stays where you put it.
        let d = NSApp.delegate as? AppDelegate
        let on = w.screen.flatMap {
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        }
        if let s = d?.window?.screen ?? NSScreen.screens.first,
            on == nil || (on.map { d?.canvas?.stageIDs.contains($0) == true } ?? false)
        {
            let v = s.visibleFrame
            let f = w.frame
            w.setFrameOrigin(
                NSPoint(x: (v.midX - f.width / 2).rounded(), y: (v.minY + (v.height - f.height) * 2 / 3).rounded()))
        }
        (w.contentViewController as? Panes)?.fit(animate: false)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

/// Measures a Settings pane's natural height and wraps it in a vertical ScrollView clamped to the screen's
/// visible height so short panes fit tightly with zero scrollbars and tall panes never overflow off-screen.
private struct SettingsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct SettingsScrollWrap<Content: View>: View {
    let content: Content
    @State private var measured: CGFloat = 340
    var maxPaneHeight: CGFloat {
        let vis =
            (SettingsWindow.window?.screen ?? (NSApp.delegate as? AppDelegate)?.window?.screen ?? NSScreen.screens.first)?
            .visibleFrame.height ?? 820
        return min(660, max(340, vis - 120))
    }
    var body: some View {
        let clamped = measured > 0 ? min(measured, maxPaneHeight) : min(500, maxPaneHeight)
        ScrollView(.vertical, showsIndicators: measured > maxPaneHeight + 2) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: SettingsHeightKey.self, value: geo.size.height)
                    })
        }
        .frame(width: 684, height: clamped)
        .onPreferenceChange(SettingsHeightKey.self) { h in
            if h > 0, abs(h - measured) > 1 {
                measured = h
                Panes.refit()
            }
        }
    }
}

/// The window is as tall as the pane's controls; its top edge stays put when you switch panes, as in the system's
/// own settings windows.
final class Panes: NSTabViewController {
    override func tabView(_ t: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(t, didSelect: item)
        fit(animate: !calm)
    }
    /// The pane grew or shrank (a row shows for Dusk only, a note for Glass): the window follows, after
    /// SwiftUI's layout.
    static func refit() {
        DispatchQueue.main.async { (SettingsWindow.window?.contentViewController as? Panes)?.fit(animate: !calm) }
    }
    func fit(animate: Bool) {
        guard let w = view.window, tabViewItems.indices.contains(selectedTabViewItemIndex),
            let v = tabViewItems[selectedTabViewItemIndex].viewController?.view
        else { return }
        let vis = w.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 860)
        var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: v.fittingSize))
        f.size.height = min(f.height, max(280, vis.height - 48))
        let y = min(max(w.frame.maxY - f.height, vis.minY + 12), vis.maxY - f.height - 12)
        let x = min(max(w.frame.minX, vis.minX + 12), max(vis.minX + 12, vis.maxX - f.width - 12))
        w.setFrame(
            NSRect(x: x, y: y, width: f.width, height: f.height),
            display: true, animate: animate && w.isVisible)
    }
}

extension Settings {
    func on(_ k: String) -> Binding<Bool> {
        Binding(
            get: { self.bool(k) },
            set: {
                haptic(.change)
                self.set(k, $0)
            })
    }
    func pick(_ k: String) -> Binding<String> {
        Binding(
            get: { self.string(k) },
            set: {
                haptic(.change)
                self.set(k, $0)
            })
    }
}

struct AppearancePane: View {
    @ObservedObject var s = Settings.shared
    /// The drawn swatches, kept for the next open: the pane opens complete. Drawn once at
    /// launch (AppDelegate), Glass excepted.
    static var cache: [String: NSImage] = [:]
    static var lastCacheKey = ""
    private static var drawGenByTheme: [String: Int] = [:]
    @State private var pictures: [String: NSImage] = AppearancePane.cache
    @State private var categoryFilter: ThemeCategory? = nil
    @State private var lastParallaxSnap = -1
    @State private var lastAngleSnap = -1

    private var filteredThemes: [Theme] {
        guard let cat = categoryFilter else { return Theme.all }
        return Theme.all.filter { $0.category == cat }
    }

    private let swatchColumns = Array(
        repeating: GridItem(.flexible(minimum: 96, maximum: 152), spacing: 10),
        count: 4
    )

    var body: some View {
        let th = s.theme
        let g = s.gradient
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // a switch that can do nothing now shows off; your choice is kept
        let noRipple = calm || s.gridStyle == .off || th.name == "Halftone"
        let variantIdx = s.bgVariantIndex
        let parallaxVal = Double(Int(s.string(.bgParallax)) ?? 60)
        let lightAngleVal = Double(s.bgLightAngle(for: th))
        let isMesh: Bool = {
            if case .mesh = th.backdrop { return true }
            return false
        }()
        let showsVariant = th.multiPlane || isMesh
        let showsWorldTuning =
            th.name == "Dusk" || !th.colours.isEmpty || th.name == "Halftone" || showsVariant || th.multiPlane
        let visibleThemes = filteredThemes

        Form {
            Section {
                HStack(spacing: 6) {
                    categoryPill(title: Copy.Pref.filterAll, target: nil)
                    ForEach(ThemeCategory.allCases, id: \.self) { cat in
                        categoryPill(title: cat.displayName, target: cat)
                    }
                    Spacer()
                }
                .padding(.top, 2)
                LazyVGrid(columns: swatchColumns, spacing: 12) {
                    ForEach(visibleThemes, id: \.name) { t in
                        Swatch(theme: t, picture: pictures[t.name], selected: t.name == th.name) {
                            haptic(.change)
                            s.set(.theme, t.name)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                if th.name == "Glass", !s.glassNote.isEmpty {
                    Text(s.glassNote).font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                HStack(spacing: 8) {
                    Text(Copy.Pref.theme)
                    Text("\(th.name) \u{00B7} \(th.light ? "Light" : "Dark")")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    Spacer()
                    Text(
                        categoryFilter == nil
                            ? "\(Theme.all.count)" : "\(visibleThemes.count) of \(Theme.all.count)"
                    )
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            if showsWorldTuning {
                Section(Copy.Pref.worldTuning) {
                    if th.name == "Dusk" {  // the only theme the gradient changes
                        LabeledContent(Copy.Pref.gradient) {
                            HStack(spacing: 8) {
                                ForEach(0..<3, id: \.self) { i in
                                    ColorPicker(Copy.Pref.colour(i + 1), selection: color(i), supportsOpacity: false)
                                        .labelsHidden()
                                }
                                Slider(value: angle, in: 0...345, step: 15)
                                    .frame(width: 110)
                                    .accessibilityLabel(Copy.Pref.angle)
                                Button(Copy.Pref.reset) { s.set(.gradient, Gradient.dusk.text) }.disabled(g == .dusk)
                                Text("\(Int(g.angle))\u{00B0}")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                    if !th.colours.isEmpty {  // the other themes' own colours; Glass and Void have none
                        LabeledContent(Copy.Pref.eqColours) {
                            HStack(spacing: 8) {
                                ForEach(s.wells(th).indices, id: \.self) { i in
                                    ColorPicker(Copy.Pref.colour(i + 1), selection: well(th, i), supportsOpacity: false)
                                        .labelsHidden()
                                }
                                Button(Copy.Pref.reset) {
                                    haptic(.change)
                                    s.set(Settings.tintKey(th), "")
                                }
                                .disabled(s.string(Settings.tintKey(th)).isEmpty)
                            }
                        }
                    }
                    if th.name == "Halftone" {
                        Picker(Copy.Pref.cell, selection: s.pick("halftoneCell")) {
                            ForEach(Settings.looks["halftoneCell"] ?? [], id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if showsVariant {
                        LabeledContent(Copy.Pref.variant) {
                            HStack(spacing: 5) {
                                ForEach(0..<8, id: \.self) { idx in
                                    let active = variantIdx == idx
                                    Button {
                                        haptic(.snap)
                                        s.set(.bgVariant, String(idx))
                                    } label: {
                                        Text("\(idx + 1)")
                                            .font(
                                                .system(size: 11, weight: active ? .semibold : .medium)
                                                    .monospacedDigit()
                                            )
                                            .foregroundStyle(
                                                active ? Color.chukkiOnAccent : Color.primary.opacity(0.75)
                                            )
                                            .frame(width: 22, height: 22)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.07))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(Copy.Pref.variant) \(idx + 1)")
                                }
                                Button {
                                    let next = (variantIdx + 3) % 8
                                    haptic(.change)
                                    s.set(.bgVariant, String(next))
                                } label: {
                                    Label(Copy.Pref.shuffle, systemImage: "shuffle")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                                .controlSize(.small)
                                .padding(.leading, 4)
                            }
                        }
                    }
                    if th.multiPlane {
                        LabeledContent {
                            HStack(spacing: 8) {
                                Slider(
                                    value: Binding(
                                        get: { calm ? 0 : parallaxVal },
                                        set: { next in
                                            let stepped = Int(next.rounded())
                                            if stepped % 25 == 0, stepped != lastParallaxSnap {
                                                lastParallaxSnap = stepped
                                                haptic(.snap)
                                            }
                                            s.set(.bgParallax, String(stepped))
                                        }
                                    ),
                                    in: 0...100,
                                    step: 5
                                )
                                .frame(width: 170)
                                Text("\(calm ? 0 : Int(parallaxVal))%")
                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 38, alignment: .trailing)
                            }
                        } label: {
                            Text(Copy.Pref.parallax)
                            if calm { Text(Copy.Pref.parallaxCalm) }
                        }
                        .disabled(calm)

                        LabeledContent(Copy.Pref.lightAngle) {
                            HStack(spacing: 8) {
                                Slider(
                                    value: Binding(
                                        get: { lightAngleVal },
                                        set: { next in
                                            let stepped = Int(next.rounded())
                                            if stepped % 90 == 0, stepped != lastAngleSnap {
                                                lastAngleSnap = stepped
                                                haptic(.snap)
                                            }
                                            s.set(.bgLightAngle, String(stepped))
                                        }
                                    ),
                                    in: 0...345,
                                    step: 15
                                )
                                .frame(width: 170)
                                Button(Copy.Pref.reset) {
                                    haptic(.change)
                                    s.set(.bgLightAngle, "")
                                }
                                .disabled(s.string(.bgLightAngle).isEmpty)
                                Text("\(Int(lightAngleVal))\u{00B0}")
                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 38, alignment: .trailing)
                            }
                        }
                    }
                }
            }

            Section(Copy.Pref.surfaceMotion) {
                Picker(
                    selection: Binding(
                        get: { s.gridStyle.rawValue },
                        set: {
                            haptic(.change)
                            s.set(.gridStyle, $0)
                        })
                ) {
                    ForEach(GridStyle.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                } label: {
                    Text(Copy.Pref.grid)
                    if th.name == "Void" { Text(Copy.Pref.gridNone) }
                }
                .pickerStyle(.segmented)
                .disabled(th.name == "Void")

                Toggle(isOn: Binding(get: { !calm }, set: { s.on("motion").wrappedValue = $0 })) {
                    Text(Copy.Pref.motion)
                    Text(still ? Copy.Pref.motionSystem : Copy.Pref.motionNote)
                }
                .disabled(still)

                Toggle(isOn: calm ? .constant(false) : s.on("depth")) {
                    Text(Copy.Pref.depth)
                    if calm { Text(Copy.Pref.depthCalm) }
                }
                .disabled(calm)

                Toggle(isOn: noRipple ? .constant(false) : s.on("ripple")) {
                    Text(Copy.Pref.ripple)
                    if calm {
                        Text(Copy.Pref.depthCalm)
                    } else if th.name == "Halftone" {
                        Text(Copy.Pref.rippleLight)
                    } else if s.gridStyle == .off {
                        Text(th.name == "Void" ? Copy.Pref.gridNone : Copy.Pref.rippleNone)
                    }
                }
                .disabled(noRipple)
            }
        }
        .onAppear { render(nil) }
        .onChange(of: s.string(.gradient)) { _, _ in render("Dusk") }
        .onChange(of: s.string(Settings.tintKey(th))) { _, _ in render(s.theme.name) }
        .onChange(of: s.string(.halftoneCell)) { _, _ in render("Halftone") }
        .onChange(of: s.string(.gridStyle)) { _, _ in render(s.theme.name) }
        .onChange(of: s.string(.bgVariant)) { _, _ in render(nil) }
        .onChange(of: s.string(.bgLightAngle)) { _, _ in render(s.theme.name) }
        .onChange(of: th.name) { old, _ in
            render(old)
            Panes.refit()
        }
        .onChange(of: s.glassNote) { _, _ in Panes.refit() }
    }

    private func categoryPill(title: String, target: ThemeCategory?) -> some View {
        let active = categoryFilter == target
        return Button {
            guard categoryFilter != target else { return }
            haptic(.pass)
            categoryFilter = target
            Panes.refit()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.chukkiOnAccent : Color.primary.opacity(0.75))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    Capsule().fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    func color(_ i: Int) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: s.gradient.colors[i]) },
            set: {
                var g = s.gradient
                g.colors[i] = NSColor($0)
                s.set(.gradient, g.text)
            })
    }
    func well(_ t: Theme, _ i: Int) -> Binding<Color> {
        Binding(
            get: {
                let c = s.wells(t)
                return Color(nsColor: i < c.count ? c[i] : .black)
            },
            set: {
                var c = s.wells(t)
                guard i < c.count else { return }
                c[i] = NSColor($0)
                s.set(Settings.tintKey(t), c.map(hexText).joined(separator: ","))
            })
    }
    var angle: Binding<Double> {
        Binding(
            get: { Double(s.gradient.angle) },
            set: {
                var g = s.gradient
                g.angle = CGFloat($0)
                s.set(.gradient, g.text)
            })
    }
    static func clearDrawGenerations() {
        drawGenByTheme.removeAll()
    }
    /// Each theme's real background in small, drawn off the main thread (Glass reads the desktop picture).
    /// only: the one swatch that changed.
    func render(_ only: String?) {
        let key =
            "\(s.string(.gradient))|\(s.string(.halftoneCell))|\(s.string(.gridStyle))|\(s.theme.name)|\(s.string(.bgVariant))|\(s.string(.bgLightAngle))|\(s.string(Settings.tintKey(s.theme)))"
        if only == nil, AppearancePane.lastCacheKey == key,
            Theme.all.allSatisfy({ AppearancePane.cache[$0.name] != nil })
        {
            if pictures.count != AppearancePane.cache.count { pictures = AppearancePane.cache }
            return
        }
        if only == nil {
            AppearancePane.lastCacheKey = key
        } else {
            AppearancePane.lastCacheKey = ""
        }
        AppearancePane.draw(Theme.all.filter { only == nil || $0.name == only }) { pictures.merge($0) { $1 } }
    }
    /// Draws these themes' swatches into the cache, then hands them to `then` on the main thread.
    static func draw(_ themes: [Theme], then: @escaping ([String: NSImage]) -> Void = { _ in }) {
        let s = Settings.shared
        let g = s.gradient
        let cell = s.halftoneCell
        let stored = s.string(.gridStyle)
        let current = s.theme.name
        let size = Swatch.size
        let themes = themes.map(s.wear)
        // Always render swatches at crisp 2x (~304x202 px) so mixed/3x displays never bloat swatch RAM.
        let scale: CGFloat = 2
        var expected: [String: Int] = [:]
        for t in themes {
            let next = (drawGenByTheme[t.name] ?? 0) + 1
            drawGenByTheme[t.name] = next
            expected[t.name] = next
        }
        Backgrounds.queue.async {
            var made: [String: NSImage] = [:]
            for t in themes {
                let grid = t.gridStyle(t.name == current && !stored.isEmpty ? stored : nil)
                if let img = Backgrounds.swatch(t, size: size, scale: scale, gradient: g, grid: grid, cell: cell) {
                    made[t.name] = NSImage(cgImage: img, size: size)
                }
            }
            DispatchQueue.main.async {
                let fresh = made.filter { name, _ in
                    guard let gen = expected[name] else { return false }
                    return drawGenByTheme[name] == gen
                }
                guard !fresh.isEmpty else { return }
                cache.merge(fresh) { $1 }
                then(fresh)
            }
        }
    }
}

/// One theme: its picture (Backgrounds.swatch), its name. Selected: a 2 point accent ring 3 points out. Focused by
/// the keyboard: the same ring in the text's colour, in place of the system's square focus ring, so there is one
/// shape for "this one". Scales fluidly across 4 columns without clipping at narrow or wide widths.
struct Swatch: View {
    static let size = CGSize(width: 152, height: 101)
    let theme: Theme, picture: NSImage?, selected: Bool, pick: () -> Void
    @FocusState private var focused: Bool
    @State private var over = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.swatch, style: .continuous)
        Button(action: {
            focused = true
            pick()
        }) {
            VStack(spacing: 5) {
                Group {
                    if let picture {
                        Image(nsImage: picture).resizable()
                    } else {
                        Color(nsColor: theme.base)
                    }
                }
                .aspectRatio(1.5, contentMode: .fit)
                .frame(maxWidth: Swatch.size.width)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline))
                .padding(3)
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.swatch + 3, style: .continuous).strokeBorder(
                        focused && NSApp.isFullKeyboardAccessEnabled
                            ? Color.primary.opacity(0.75)
                            : selected ? Color.accentColor : Color.primary.opacity(over ? 0.25 : 0),
                        lineWidth: 2))
                Text(theme.name)
                    .font(.system(size: Tokens.caption.size, weight: .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { o in withAnimation(.easeOut(duration: o ? Tokens.hoverIn : Tokens.hoverOut)) { over = o } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in over = false }
        .focused($focused)
        .accessibilityLabel(Copy.Pref.themeLabel(theme.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Canvas: installed browsers, workspace snapping and chrome placement, Switcher and new-window defaults, Smart Rules,
/// and live Performance & Memory Budget.
struct CanvasPane: View {
    @ObservedObject var s = Settings.shared
    @ObservedObject var bridge = ExtensionBridge.shared
    @ObservedObject var rules = SmartRulesStore.shared
    @State private var profiles: [String] = []
    @State private var bridgeNote = ""
    @State private var bridgeExtID = ""
    @State private var newRulePattern = ""
    @State private var newRuleKind: RuleMatchKind = .domain
    @State private var browserLimitNote = false
    @State private var showBridge: Bool
    @State private var showSmartRules: Bool
    @State private var showPerformance: Bool
    @State private var memoryMB: Int = footprintMB()

    init(expandAll: Bool = false) {
        _showBridge = State(initialValue: expandAll)
        _showSmartRules = State(initialValue: expandAll)
        _showPerformance = State(initialValue: expandAll)
    }

    var body: some View {
        let chosen = s.string(.newWindowProfile)
        Form {
            Section {
                BrowserSelectorSection(s: s, limitNote: $browserLimitNote)
            } header: {
                let all = BrowserRegistry.shared.allInstalledBrowsers()
                let onCount = all.filter { BrowserRegistry.shared.isBrowserEnabled($0.bundleID) }.count
                let runningCount = all.filter { $0.isRunning && BrowserRegistry.shared.isBrowserEnabled($0.bundleID) }
                    .count
                HStack(spacing: 8) {
                    Text(Copy.Pref.browsers)
                    Text("\(onCount) of \(all.count) active")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    if runningCount > 0 {
                        HStack(spacing: 4) {
                            Circle().fill(Color.green.opacity(0.85)).frame(width: 5, height: 5)
                            Text("\(runningCount) running")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if onCount < all.count {
                        Button(Copy.Pref.enableAll) {
                            haptic(.change)
                            browserLimitNote = false
                            BrowserRegistry.shared.enableAllInstalledBrowsers()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5, weight: .medium))
                    }
                }
            }

            Section(Copy.Pref.workspaceLayout) {
                HStack(spacing: 20) {
                    Toggle(Copy.Pref.snap, isOn: s.on("snapGrid"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider().frame(height: 16)
                    Toggle(Copy.Pref.guides, isOn: s.on("guides"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Toggle(isOn: s.on("clickFocus")) {
                    Text(Copy.Pref.clickFocus)
                    Text(Copy.Pref.clickFocusNote)
                }
                Picker(selection: s.pick("toolbarPlace")) {
                    ForEach(Settings.toolbarPlaces.indices, id: \.self) {
                        Text(Copy.Pref.toolbarPlaces[$0]).tag(Settings.toolbarPlaces[$0])
                    }
                } label: {
                    Text(Copy.Pref.toolbarPlace)
                    Text(Copy.Pref.toolbarPlaceNote)
                }
                .pickerStyle(.segmented)

                Picker(selection: s.pick("focusBackdrop")) {
                    ForEach(Settings.focusBackdrops.indices, id: \.self) {
                        Text(Copy.Pref.focusBackdrops[$0]).tag(Settings.focusBackdrops[$0])
                    }
                } label: {
                    Text(Copy.Pref.focusBackdrop)
                    Text(Copy.Pref.focusBackdropNote)
                }
                .pickerStyle(.segmented)

                HStack(spacing: 20) {
                    Toggle(Copy.Pref.showMap, isOn: s.on("showMap"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider().frame(height: 16)
                    Toggle(Copy.Pref.clock, isOn: s.on("clock"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if s.bool(.showMap) {
                    Toggle(isOn: s.on("mapOpen")) {
                        Text(Copy.Pref.mapOpen)
                        Text(Copy.Pref.mapNote)
                    }
                }
                Toggle(isOn: s.on("miniVideo")) {
                    Text(Copy.Pref.video)
                    Text(Copy.Pref.videoNote)
                }
            }

            Section(Copy.Pref.newWindows) {
                Picker(Copy.Pref.switcherScope, selection: s.pick("switcherScope")) {
                    ForEach(Settings.switcherScopes.indices, id: \.self) {
                        Text(Copy.Pref.switcherScopes[$0]).tag(Settings.switcherScopes[$0])
                    }
                }
                .pickerStyle(.segmented)

                Toggle(isOn: s.on("switcherTabs")) {
                    Text(Copy.Pref.switcherTabs)
                    Text(Copy.Pref.switcherTabsNote)
                }

                Picker(selection: s.pick("newWindowProfile")) {
                    Text(Copy.Pref.askEachTime).tag("")
                    ForEach(profiles + (chosen.isEmpty || profiles.contains(chosen) ? [] : [chosen]), id: \.self) {
                        Text($0).tag($0)
                    }
                } label: {
                    Text(Copy.Pref.newWith)
                    Text(Copy.Pref.newWithNote)
                }

                SettingsExpandRow(
                    title: Copy.Pref.extBridge,
                    isExpanded: $showBridge
                ) {
                    Text(s.bool(.extensionBridge) ? "On" : "Off")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                if showBridge {
                    Toggle(isOn: s.on("extensionBridge")) {
                        Text(Copy.Pref.extBridge)
                        Text(
                            bridge.lastStatus.isEmpty
                                ? Copy.Pref.extBridgeNote : "\(bridge.lastStatus) \u{00B7} \(Copy.Pref.extBridgeNote)")
                    }
                    if s.bool(.extensionBridge) {
                        HStack(spacing: 8) {
                            TextField("Extension ID", text: $bridgeExtID)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 210)
                                .accessibilityLabel("Chrome extension ID")
                            Button(Copy.Pref.extInstall) {
                                let id = bridgeExtID.trimmingCharacters(in: .whitespacesAndNewlines)
                                let origin = id.isEmpty ? "" : "chrome-extension://\(id)/"
                                switch ExtensionBridge.installNativeHostManifest(allowedOrigins: [origin]) {
                                case .success: bridgeNote = Copy.Pref.extInstalled
                                case .failure(let err): bridgeNote = err.localizedDescription
                                }
                            }
                            Button(Copy.Pref.extReveal) {
                                let url =
                                    Bundle.main.resourceURL?.appendingPathComponent("extension")
                                    ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/extension")
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            if !bridgeNote.isEmpty {
                                Text(bridgeNote).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }

            Section {
                SettingsExpandRow(
                    title: Copy.Pref.smartRules,
                    isExpanded: $showSmartRules
                ) {
                    Text("\(rules.rules.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if showSmartRules {
                    HStack(spacing: 20) {
                        Toggle(Copy.Pref.autoStackMedia, isOn: s.on("autoStackMedia"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider().frame(height: 16)
                        Toggle(Copy.Pref.autoStackDomain, isOn: s.on("autoStackDomain"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Toggle(Copy.Pref.autoColorProfile, isOn: s.on("autoColorProfile"))
                    Toggle(isOn: s.on("autoRescueDRM")) {
                        Text(Copy.Pref.autoRescueDRM)
                        Text(Copy.Pref.autoRescueDRMNote)
                    }
                    ForEach(rules.rules) { rule in
                        HStack {
                            Toggle(isOn: Binding(get: { rule.enabled }, set: { _ in rules.toggle(id: rule.id) })) {
                                Text("\(rule.matchKind.rawValue): \(rule.pattern)")
                                Text(rule.action.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(action: { rules.remove(id: rule.id) }) {
                                Image(systemName: "trash").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Delete rule \(rule.pattern)")
                        }
                    }
                    HStack(spacing: 8) {
                        Picker("", selection: $newRuleKind) {
                            ForEach(RuleMatchKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().frame(width: 96)
                        TextField("", text: $newRulePattern, prompt: Text("github.com"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Smart rule pattern")
                        Button("Add") {
                            let p = newRulePattern.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !p.isEmpty else { return }
                            haptic(.press)
                            rules.add(
                                SmartRule(
                                    id: UUID().uuidString, name: p, enabled: true, matchKind: newRuleKind, pattern: p,
                                    action: .stackGroup(p)))
                            newRulePattern = ""
                            Panes.refit()
                        }
                        Button(Copy.Pref.applyRulesNow) {
                            haptic(.press)
                            (NSApp.delegate as? AppDelegate)?.canvas?.applySmartRules(interactive: true)
                        }
                    }
                }
            }

            Section {
                SettingsExpandRow(
                    title: Copy.Pref.performance,
                    isExpanded: $showPerformance,
                    onToggle: { memoryMB = footprintMB() }
                ) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(memoryMB < 185 ? Color.green.opacity(0.85) : Color.orange.opacity(0.85))
                            .frame(width: 6, height: 6)
                        Text(Copy.Pref.memoryBadge(memoryMB))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .accessibilityLabel("Memory footprint: \(Copy.Pref.memoryBadge(memoryMB))")
                }
                if showPerformance {
                    Picker(selection: s.pick("liveWindows")) {
                        ForEach(Settings.lives, id: \.self) { Text($0).tag($0) }
                    } label: {
                        Text(Copy.Pref.live)
                        Text(Copy.Pref.liveNote)
                    }
                    .pickerStyle(.segmented)

                    Picker(Copy.Pref.every, selection: s.pick("saverEvery")) {
                        ForEach(Settings.everies.indices, id: \.self) {
                            Text(Copy.Pref.everies[$0]).tag(Settings.everies[$0])
                        }
                    }

                    Toggle(isOn: s.on("batterySaver")) {
                        Text(Copy.Pref.saver)
                        Text(Copy.Pref.saverNote)
                    }
                }
            }
        }
        .onAppear {
            refreshStats()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            guard let w = n.object as? NSWindow, w === SettingsWindow.window else { return }
            refreshStats()
        }
    }

    private func refreshStats() {
        memoryMB = footprintMB()
        guard
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first?
                .processIdentifier
        else { return }
        axQueue.async {
            let p = chromeProfiles(pid).map(\.name).filter { !$0.isEmpty }
            DispatchQueue.main.async { profiles = p }
        }
    }
}

/// Clean sibling-row disclosure button avoiding SwiftUI `DisclosureGroup` badge-vs-picker overlap in grouped Forms.
private struct SettingsExpandRow<Trailing: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    var onToggle: (() -> Void)? = nil
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Button {
            haptic(.pass)
            withAnimation(calm ? nil : .spring(response: 0.22, dampingFraction: 0.92)) {
                isExpanded.toggle()
            }
            onToggle?()
            Panes.refit()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                trailing()
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
    }
}

/// Tactile 2-column installed-browser selector with live app icons, running badges, and mini switches.
private struct BrowserSelectorSection: View {
    @ObservedObject var s: Settings
    @Binding var limitNote: Bool

    var body: some View {
        let installed = BrowserRegistry.shared.allInstalledBrowsers()
        let enabledSet = BrowserRegistry.shared.enabledBundleIDs
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(installed, id: \.bundleID) { b in
                    BrowserToggleCard(
                        browser: b,
                        isOn: enabledSet.contains(b.bundleID)
                    ) {
                        let next = !enabledSet.contains(b.bundleID)
                        if BrowserRegistry.shared.setBrowserEnabled(b.bundleID, enabled: next) {
                            haptic(.change)
                            limitNote = false
                        } else {
                            haptic(.limit)
                            limitNote = true
                        }
                    }
                }
            }
            Text(limitNote ? Copy.Pref.browsersKeepOne : Copy.Pref.browsersNote)
                .font(.caption)
                .foregroundStyle(limitNote ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .padding(.vertical, 2)
    }
}

private struct BrowserToggleCard: View {
    let browser: BrowserDescriptor
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    private var engineLabel: String {
        switch browser.engine {
        case .chromium: "Chromium"
        case .webkit: "WebKit"
        case .gecko: "Gecko"
        }
    }

    var body: some View {
        let icon = NSWorkspace.shared.icon(forFile: browser.url.path)
        HStack(spacing: 9) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .saturation(isOn ? 1 : 0.15)
                .opacity(isOn ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                Text(browser.shortName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isOn ? .primary : .secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if browser.isRunning {
                        Circle()
                            .fill(Color.green.opacity(isOn ? 0.9 : 0.45))
                            .frame(width: 5, height: 5)
                        Text("Running")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(engineLabel)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 4)
            Toggle(
                "",
                isOn: Binding(
                    get: { isOn },
                    set: { want in if want != isOn { action() } }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isOn
                        ? Color.accentColor.opacity(hovering ? 0.14 : 0.08)
                        : Color.primary.opacity(hovering ? 0.06 : 0.03)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isOn
                        ? Color.accentColor.opacity(0.32)
                        : Color.primary.opacity(hovering ? 0.14 : 0.08),
                    lineWidth: Tokens.hairline
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture { action() }
        .onHover { over in
            withAnimation(.easeOut(duration: over ? Tokens.hoverIn : Tokens.hoverOut)) { hovering = over }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(browser.fullName), \(isOn ? "enabled" : "disabled")")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

struct ShortcutsPane: View {
    @ObservedObject var s = Settings.shared
    var body: some View {
        Form {
            Section {
                Picker(Copy.Pref.keysUse, selection: s.pick("hotKeyMods")) {
                    ForEach(Settings.mods.indices, id: \.self) {
                        Text(Copy.Pref.mods[$0]).tag(Settings.mods[$0])
                    }
                }
                .pickerStyle(.radioGroup)
            }
            Section {
                ShortcutList(columns: 2, columnSpacing: 22, compact: true)
                    .padding(.vertical, 6)
            }
        }
    }
}

struct GeneralPane: View {
    @ObservedObject var s = Settings.shared
    @State private var lastVolSnap = -1

    private var volDouble: Double {
        Double(Int(s.string(.soundVolume)) ?? 70)
    }
    private var soundIsOff: Bool {
        s.string(.soundFX) == "Off"
    }
    private var speakerSymbol: String {
        if soundIsOff || volDouble < 1 { return "speaker.slash.fill" }
        if volDouble < 45 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }

    var body: some View {
        let allFeedbackOff = s.string(.haptics) == "Off" && soundIsOff
        Form {
            Section(Copy.Pref.feedback) {
                Picker(
                    selection: Binding(
                        get: { s.string(.haptics) },
                        set: {
                            s.set(.haptics, $0)
                            if $0 != "Off" {
                                previewFeedback($0 == "All" ? .land : .snap)
                            }
                        })
                ) {
                    ForEach(Settings.feels.indices, id: \.self) {
                        Text(Copy.Pref.feels[$0]).tag(Settings.feels[$0])
                    }
                } label: {
                    Text(Copy.Pref.haptics)
                    Text(Copy.Pref.hapticsNote)
                }
                .pickerStyle(.segmented)

                Picker(
                    selection: Binding(
                        get: { s.string(.soundFX) },
                        set: {
                            s.set(.soundFX, $0)
                            if $0 != "Off" {
                                SoundFX.preview($0 == "All" ? .land : .snap)
                            }
                        })
                ) {
                    ForEach(Settings.feels.indices, id: \.self) {
                        Text(Copy.Pref.feels[$0]).tag(Settings.feels[$0])
                    }
                } label: {
                    Text(Copy.Pref.soundFX)
                    Text(Copy.Pref.soundFXNote)
                }
                .pickerStyle(.segmented)

                LabeledContent(Copy.Pref.soundVolume) {
                    HStack(spacing: 8) {
                        Image(systemName: speakerSymbol)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                        Slider(
                            value: Binding(
                                get: { volDouble },
                                set: { next in
                                    let stepped = Int(next.rounded())
                                    s.set(.soundVolume, String(stepped))
                                    if stepped % 25 == 0, stepped != lastVolSnap, stepped > 0 {
                                        lastVolSnap = stepped
                                        SoundFX.preview(.press)
                                    }
                                }
                            ),
                            in: 0...100,
                            step: 5
                        )
                        .frame(width: 170)
                        Text("\(Int(volDouble))%")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
                .disabled(soundIsOff)

                LabeledContent(Copy.Pref.testFeedback) {
                    HStack(spacing: 6) {
                        FeelTestButton(label: "Tap", symbol: "hand.tap", feel: .press)
                        FeelTestButton(label: "Snap", symbol: "scope", feel: .snap)
                        FeelTestButton(label: "Glide", symbol: "wind", feel: .change)
                        FeelTestButton(
                            label: "Limit", symbol: "arrow.left.and.line.vertical.and.arrow.right", feel: .limit)
                        FeelTestButton(label: "Dock", symbol: "square.stack.3d.down.right", feel: .land)
                    }
                }
                .disabled(allFeedbackOff)
            }

            Section(Copy.Pref.startup) {
                Toggle(Copy.Pref.login, isOn: s.on("openAtLogin"))
                if !s.loginError.isEmpty {
                    Text(s.loginError).font(.callout).foregroundStyle(.red)
                }
                Toggle(Copy.Pref.fullScreen, isOn: s.on("fullScreen"))
            }

            Section(Copy.Pref.about) {
                UpdateRow()
                Toggle(isOn: s.on("updates")) {
                    Text(Copy.Update.daily)
                    Text(Copy.Update.dailyNote)
                }
                HStack(spacing: 10) {
                    Button {
                        haptic(.change)
                        SettingsWindow.window?.close()
                        let del = NSApp.delegate as? AppDelegate
                        del?.back()
                        del?.canvas?.openOnboarding()
                    } label: {
                        Label(Copy.Pref.replayTour, systemImage: "sparkles.rectangle.stack")
                    }
                    Button(Copy.Pref.checkPermissions) {
                        haptic(.press)
                        (NSApp.delegate as? AppDelegate)?.checkPermissions()
                    }
                    Button {
                        haptic(.press)
                        SettingsWindow.window?.close()
                        (NSApp.delegate as? AppDelegate)?.reportIssue()
                    } label: {
                        Label(Copy.Issue.buttonTitle, systemImage: "ladybug")
                    }
                    Spacer()
                }
            }
        }
        .onAppear { s.readLogin() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            s.readLogin()
        }
    }
}

private struct FeelTestButton: View {
    let label: String
    let symbol: String
    let feel: Feel
    @State private var pressed = false
    @State private var hovering = false

    var body: some View {
        Button {
            previewFeedback(feel)
            if !calm {
                withAnimation(.easeOut(duration: 0.08)) { pressed = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.85)) { pressed = false }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(pressed ? 0.16 : hovering ? 0.10 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(hovering ? 0.20 : 0.10), lineWidth: Tokens.hairline)
            )
            .scaleEffect(pressed && !calm ? 0.95 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { over in
            withAnimation(.easeOut(duration: over ? Tokens.hoverIn : Tokens.hoverOut)) { hovering = over }
        }
        .accessibilityLabel("Test \(label) feedback")
    }
}

/// The version, and one button: check, then update.
struct UpdateRow: View {
    @ObservedObject var u = Updates.shared
    var body: some View {
        LabeledContent {
            switch u.state {
            case .checking: Button(Copy.Update.checking) {}.disabled(true)
            case .updating: Button(Copy.Update.updating) {}.disabled(true)
            case .found(let v): Button(Copy.Update.to(v)) { u.install() }.buttonStyle(.borderedProminent)
            case .failed: Button(Copy.Update.get) { NSWorkspace.shared.open(Updates.page) }
            default: Button(Copy.Update.check) { Task { await u.check() } }
            }
        } label: {
            Text("\(Copy.Pref.version) \(Copy.Pref.versionDisplay)")
            switch u.state {
            case .newest: Text(Copy.Update.newest)
            case .noAnswer: Text(Copy.Update.noAnswer)
            case .found: Text(Updates.isCurrentBundleSigned ? Copy.Update.note : Copy.Update.ownBuild)
            case .updating: Text(Copy.Update.note)
            case .failed: Text(Copy.Update.failed)
            default: EmptyView()
            }
        }
        .onChange(of: u.state) { _, _ in Panes.refit() }
    }
}
