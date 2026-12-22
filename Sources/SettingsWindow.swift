// Settings window: the standard Mac settings window, 5 toolbar panes for the 26 controls of DESIGN.md section 7.
// SwiftUI forms in an AppKit window. Every change applies at once.
import SwiftUI

enum SettingsWindow {
    static var window: NSWindow?
    // open=settings <pane> in settings.request
    static let paneNames = ["appearance", "canvas", "music", "shortcuts", "general"]
    static var shownAt = 0.0  // a window asked for before this does not take the keyboard from Settings (mayFront)
    static var closeToken: NSObjectProtocol?
    /// The window and its 5 panes; built at the first open, and again after `release`.
    static func make() -> NSWindow {
        let tabs = Panes()
        tabs.tabStyle = .toolbar
        let c = Copy.Pref.self
        let panes: [(String, String, AnyView)] = [
            (c.appearance, "paintpalette", AnyView(AppearancePane())),
            (c.canvas, "square.grid.3x3", AnyView(CanvasPane())), (c.music, "music.note", AnyView(MusicPane())),
            (c.shortcuts, "keyboard", AnyView(ShortcutsPane())), (c.general, "gearshape", AnyView(GeneralPane())),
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
        ) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 30) { release() } }
        return w
    }
    /// Not while it shows. Also asked by macOS's memory warning (CanvasView.relieve).
    static func release() {
        guard let w = window, !w.isVisible, !NSApp.isHidden else { return }
        window = nil
        closeToken.map(NotificationCenter.default.removeObserver)
        closeToken = nil
    }
    /// Command-comma, the gear in the toolbar, or open=settings [pane] in settings.request (pane: an index of
    /// paneNames; nil keeps the one shown).
    static func show(pane: Int? = nil) {
        shownAt = CACurrentMediaTime()
        if window == nil { window = make() }
        if let pane { (window!.contentViewController as? Panes)?.selectedTabViewItemIndex = pane }
        // With the keyboard in a tile the system's "main" screen is the hidden display, and center() put
        // Settings there, unseen. From the hidden display, or no screen, it comes to the canvas's screen, a
        // little above the middle; on any real screen it stays where you put it.
        let d = NSApp.delegate as? AppDelegate
        let on = window!.screen.flatMap {
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        }
        if let s = d?.window?.screen ?? NSScreen.screens.first, on == nil || d?.canvas?.stageIDs.contains(on!) == true {
            let v = s.visibleFrame
            let f = window!.frame
            window!.setFrameOrigin(
                NSPoint(x: (v.midX - f.width / 2).rounded(), y: (v.minY + (v.height - f.height) * 2 / 3).rounded()))
        }
        (window!.contentViewController as? Panes)?.fit(animate: false)
        NSApp.activate(ignoringOtherApps: true)
        window!.makeKeyAndOrderFront(nil)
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
    @State private var measured: CGFloat = 320
    var maxPaneHeight: CGFloat {
        let vis =
            (SettingsWindow.window?.screen ?? (NSApp.delegate as? AppDelegate)?.window?.screen ?? NSScreen.screens.first)?
            .visibleFrame.height ?? 800
        return min(620, max(320, vis - 130))
    }
    var body: some View {
        let clamped = measured > 0 ? min(measured, maxPaneHeight) : min(480, maxPaneHeight)
        ScrollView(.vertical, showsIndicators: measured > maxPaneHeight + 2) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: SettingsHeightKey.self, value: geo.size.height)
                    })
        }
        .frame(width: 580, height: clamped)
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
        guard let w = view.window, let v = tabViewItems[selectedTabViewItemIndex].viewController?.view else { return }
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
    }  // a toggle is a step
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
    @State private var pictures: [String: NSImage] = AppearancePane.cache
    var body: some View {
        let th = s.theme
        let g = s.gradient
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // a switch that can do nothing now shows off; your choice is kept
        let noRipple = calm || s.gridStyle == .off || th.name == "Halftone"
        Form {
            Section(Copy.Pref.theme) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(156), spacing: 14), count: 3), spacing: 16) {
                    ForEach(Theme.all, id: \.name) { t in
                        Swatch(theme: t, picture: pictures[t.name], selected: t.name == th.name) {
                            s.set(.theme, t.name)
                        }
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 4)
                if th.name == "Glass", !s.glassNote.isEmpty {
                    Text(s.glassNote).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section {
                if th.name == "Dusk" {  // the only theme the gradient changes
                    LabeledContent(Copy.Pref.gradient) {
                        HStack(spacing: 8) {
                            ForEach(0..<3, id: \.self) { i in
                                ColorPicker(Copy.Pref.colour(i + 1), selection: color(i), supportsOpacity: false)
                                    .labelsHidden()
                            }
                            Slider(value: angle, in: 0...345, step: 15).frame(width: 110).accessibilityLabel(
                                Copy.Pref.angle)
                            // always there: the wells stay where they are when you pick
                            // a first colour
                            Button(Copy.Pref.reset) { s.set(.gradient, Gradient.dusk.text) }.disabled(g == .dusk)
                            Text("\(Int(g.angle))\u{00B0}").monospacedDigit().foregroundStyle(.secondary).frame(
                                width: 34, alignment: .trailing)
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
                            Button(Copy.Pref.reset) { s.set(Settings.tintKey(th), "") }.disabled(
                                s.string(Settings.tintKey(th)).isEmpty)
                        }
                    }
                }
                if th.name == "Halftone" {  // the dither's cell: live, the picture is made again off the main thread
                    Picker(Copy.Pref.cell, selection: s.pick("halftoneCell")) {
                        ForEach(Settings.looks["halftoneCell"] ?? [], id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Picker(selection: Binding(get: { s.gridStyle.rawValue }, set: { s.set(.gridStyle, $0) })) {
                    ForEach(GridStyle.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                } label: {
                    Text(Copy.Pref.grid)
                    if th.name == "Void" { Text(Copy.Pref.gridNone) }
                }
                .pickerStyle(.segmented).disabled(th.name == "Void")
                Toggle(isOn: Binding(get: { !calm }, set: { s.on("motion").wrappedValue = $0 })) {
                    Text(Copy.Pref.motion)
                    Text(still ? Copy.Pref.motionSystem : Copy.Pref.motionNote)
                }.disabled(still)  // the Mac's own setting wins
                Toggle(isOn: calm ? .constant(false) : s.on("depth")) {
                    Text(Copy.Pref.depth)
                    if calm { Text(Copy.Pref.depthCalm) }
                }.disabled(calm)
                Toggle(isOn: noRipple ? .constant(false) : s.on("ripple")) {
                    Text(Copy.Pref.ripple)
                    if calm {
                        Text(Copy.Pref.depthCalm)
                    } else if th.name == "Halftone" {
                        Text(Copy.Pref.rippleLight)
                    } else if s.gridStyle == .off {
                        Text(th.name == "Void" ? Copy.Pref.gridNone : Copy.Pref.rippleNone)
                    }
                }.disabled(noRipple)  // no grid, nothing to move; Halftone's click moves its light (poke)
            }
        }
        .onAppear { render(nil) }
        .onChange(of: s.string(.gradient)) { _, _ in render("Dusk") }
        .onChange(of: s.string(Settings.tintKey(th))) { _, _ in render(s.theme.name) }
        .onChange(of: s.string(.halftoneCell)) { _, _ in render("Halftone") }
        .onChange(of: s.string(.gridStyle)) { _, _ in render(s.theme.name) }
        .onChange(of: th.name) { old, _ in
            render(old)
            Panes.refit()
        }  // the old theme's swatch goes back to its own grid; the colour and cell rows come or go
        .onChange(of: s.glassNote) { _, _ in Panes.refit() }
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
    /// Each theme's real background in small, drawn off the main thread (Glass reads the desktop picture).
    /// only: the one swatch that changed.
    func render(_ only: String?) {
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
        Backgrounds.queue.async {
            var made: [String: NSImage] = [:]
            for t in themes {
                let grid = t.gridStyle(t.name == current && !stored.isEmpty ? stored : nil)
                if let img = Backgrounds.swatch(t, size: size, scale: 2, gradient: g, grid: grid, cell: cell) {
                    made[t.name] = NSImage(cgImage: img, size: size)
                }
            }
            DispatchQueue.main.async {
                cache.merge(made) { $1 }
                then(made)
            }
        }
    }
}

/// One theme: its picture (Backgrounds.swatch), its name. Selected: a 2 point accent ring 3 points out. Focused by
/// the keyboard: the same ring in the text's colour, in place of the system's square focus ring, so there is one
/// shape for "this one".
struct Swatch: View {
    static let size = CGSize(width: 150, height: 100)
    let theme: Theme, picture: NSImage?, selected: Bool, pick: () -> Void
    @FocusState private var focused: Bool
    @State private var over = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.swatch, style: .continuous)
        Button(action: {
            focused = true
            pick()
        }) {  // the focus goes with the click: never a full ring on one card and a weak one on another
            VStack(spacing: 6) {
                Group { if let picture { Image(nsImage: picture).resizable() } else { Color(nsColor: theme.base) } }
                    .frame(width: Swatch.size.width, height: Swatch.size.height)
                    .clipShape(shape)
                    // Void and Paper keep an edge on any window colour
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline))
                    .padding(3)
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.Radius.swatch + 3, style: .continuous).strokeBorder(
                            focused && NSApp.isFullKeyboardAccessEnabled
                                ? Color.primary.opacity(0.75)
                                // the pointer rests on it: the ring's place, in ink
                                : selected ? Color.accentColor : Color.primary.opacity(over ? 0.25 : 0), lineWidth: 2))
                Text(theme.name).font(.system(size: Tokens.caption.size, weight: .medium)).foregroundStyle(
                    selected ? .primary : .secondary)  // one weight: nothing shifts on select
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { o in withAnimation(.easeOut(duration: o ? Tokens.hoverIn : Tokens.hoverOut)) { over = o } }
        // the window is kept, and no exit comes
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in over = false }
        .focused($focused)
        .accessibilityLabel(Copy.Pref.themeLabel(theme.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Canvas: how windows behave on it. Snap and guides; the profile and size of a new window; the battery.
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
    var body: some View {
        let chosen = s.string(.newWindowProfile)
        Form {
            Section {
                BrowserSelectorSection(s: s, limitNote: $browserLimitNote)
            } header: {
                let all = BrowserRegistry.shared.allInstalledBrowsers()
                let onCount = all.filter { BrowserRegistry.shared.isBrowserEnabled($0.bundleID) }.count
                HStack(spacing: 8) {
                    Text(Copy.Pref.browsers)
                    Text("\(onCount) of \(all.count)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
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
            Section(Copy.Pref.clicks) {
                Toggle(isOn: s.on("clickFocus")) {
                    Text(Copy.Pref.clickFocus)
                    Text(Copy.Pref.clickFocusNote)
                }
            }
            Section(Copy.Pref.snapping) {
                Toggle(Copy.Pref.snap, isOn: s.on("snapGrid"))
                Toggle(Copy.Pref.guides, isOn: s.on("guides"))
            }
            Section(Copy.Pref.map) {
                Toggle(isOn: s.on("showMap")) {
                    Text(Copy.Pref.showMap)
                    Text(Copy.Pref.showMapNote)
                }
                if s.bool(.showMap) {
                    Toggle(isOn: s.on("mapOpen")) {
                        Text(Copy.Pref.mapOpen)
                        Text(Copy.Pref.mapNote)
                    }
                }
                Picker(selection: s.pick("focusBackdrop")) {
                    ForEach(Settings.focusBackdrops.indices, id: \.self) {
                        Text(Copy.Pref.focusBackdrops[$0]).tag(Settings.focusBackdrops[$0])
                    }
                } label: {
                    Text(Copy.Pref.focusBackdrop)
                    Text(Copy.Pref.focusBackdropNote)
                }
                .pickerStyle(.segmented)
                Toggle(Copy.Pref.clock, isOn: s.on("clock"))
                Toggle(isOn: s.on("switcherTabs")) {
                    Text(Copy.Pref.switcherTabs)
                    Text(Copy.Pref.switcherTabsNote)
                }
                Picker(Copy.Pref.switcherScope, selection: s.pick("switcherScope")) {
                    ForEach(Settings.switcherScopes.indices, id: \.self) {
                        Text(Copy.Pref.switcherScopes[$0]).tag(Settings.switcherScopes[$0])
                    }
                }
                .pickerStyle(.segmented)
                Picker(selection: s.pick("toolbarPlace")) {
                    ForEach(Settings.toolbarPlaces.indices, id: \.self) {
                        Text(Copy.Pref.toolbarPlaces[$0]).tag(Settings.toolbarPlaces[$0])
                    }
                } label: {
                    Text(Copy.Pref.toolbarPlace)
                    Text(Copy.Pref.toolbarPlaceNote)
                }
                .pickerStyle(.segmented)
                Toggle(isOn: s.on("miniVideo")) {
                    Text(Copy.Pref.video)
                    Text(Copy.Pref.videoNote)
                }
            }
            Section(Copy.Pref.newWindows) {
                Picker(selection: s.pick("newWindowProfile")) {
                    Text(Copy.Pref.askEachTime).tag("")
                    ForEach(profiles + (chosen.isEmpty || profiles.contains(chosen) ? [] : [chosen]), id: \.self) {
                        Text($0).tag($0)
                    }
                } label: {
                    Text(Copy.Pref.newWith)
                    Text(Copy.Pref.newWithNote)
                }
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
            Section(Copy.Pref.smartRules) {
                Toggle(Copy.Pref.autoStackMedia, isOn: s.on("autoStackMedia"))
                Toggle(Copy.Pref.autoStackDomain, isOn: s.on("autoStackDomain"))
                Toggle(Copy.Pref.autoColorProfile, isOn: s.on("autoColorProfile"))
                ForEach(rules.rules) { rule in
                    HStack {
                        Toggle(isOn: Binding(get: { rule.enabled }, set: { _ in rules.toggle(id: rule.id) })) {
                            Text("\(rule.matchKind.rawValue): \(rule.pattern)")
                            Text(rule.action.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(action: { rules.remove(id: rule.id) }) {
                            Image(systemName: "trash").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                }
                HStack(spacing: 8) {
                    Picker("", selection: $newRuleKind) {
                        ForEach(RuleMatchKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 90)
                    TextField("", text: $newRulePattern, prompt: Text("github.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let p = newRulePattern.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !p.isEmpty else { return }
                        rules.add(
                            SmartRule(
                                id: UUID().uuidString, name: p, enabled: true, matchKind: newRuleKind, pattern: p,
                                action: .stackGroup(p)))
                        newRulePattern = ""
                        Panes.refit()
                    }
                    Button(Copy.Pref.applyRulesNow) {
                        (NSApp.delegate as? AppDelegate)?.canvas?.applySmartRules(interactive: true)
                    }
                }
            }
            Section(Copy.Pref.performance) {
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
        .onAppear {  // Chrome's profiles, from Chrome's own Profiles menu (ChromeAX.swift), asked off the main thread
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
                            .foregroundStyle(.tertiary)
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
    }
}

struct ShortcutsPane: View {
    @ObservedObject var s = Settings.shared
    var body: some View {
        Form {
            Section {
                Picker(Copy.Pref.keysUse, selection: s.pick("hotKeyMods")) {
                    ForEach(Settings.mods.indices, id: \.self) { Text(Copy.Pref.mods[$0]).tag(Settings.mods[$0]) }
                }
                .pickerStyle(.radioGroup)
            }
            Section {
                ScrollView { ShortcutList(columns: 2).padding(.vertical, 6) }.scrollDisabled(false).frame(height: 460)
                // the shortcut sheet's own list (ShortcutSheet.swift); 35 rows in a column are
                // taller than a small laptop's screen
            }
        }
    }
}

struct GeneralPane: View {
    @ObservedObject var s = Settings.shared
    var body: some View {
        Form {
            Section {
                Toggle(Copy.Pref.login, isOn: s.on("openAtLogin"))
                if !s.loginError.isEmpty { Text(s.loginError).font(.callout).foregroundStyle(.red) }
                Toggle(Copy.Pref.fullScreen, isOn: s.on("fullScreen"))
            }
            Section {
                Picker(
                    selection: Binding(
                        get: { s.string(.haptics) },
                        set: {
                            s.set(.haptics, $0)
                            haptic($0 == "All" ? .land : .snap)
                        })
                ) {  // your finger is still on the trackpad: it feels the choice
                    ForEach(Settings.feels.indices, id: \.self) { Text(Copy.Pref.feels[$0]).tag(Settings.feels[$0]) }
                } label: {
                    Text(Copy.Pref.haptics)
                    Text(Copy.Pref.hapticsNote)
                }
                .pickerStyle(.segmented)
            }
            Section(Copy.Pref.about) {
                UpdateRow()
                Toggle(isOn: s.on("updates")) {
                    Text(Copy.Update.daily)
                    Text(Copy.Update.dailyNote)
                }
                // the first-run card again, over the canvas
                Button(Copy.Pref.checkPermissions) { (NSApp.delegate as? AppDelegate)?.checkPermissions() }
            }
        }
        .onAppear { s.readLogin() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            s.readLogin()
        }  // back from System Settings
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
            case .found: Text(Updates.signed(Bundle.main.bundleURL) ? Copy.Update.note : Copy.Update.ownBuild)
            case .updating: Text(Copy.Update.note)
            case .failed: Text(Copy.Update.failed)
            default: EmptyView()
            }
        }
        .onChange(of: u.state) { _, _ in Panes.refit() }
    }
}
