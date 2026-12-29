// Settings window: the standard Mac settings window, 5 toolbar panes (Appearance, Canvas, Music, Shortcuts, General)
// laid out at 660 pt width with compact visual cards and 2-column groupings so panes fit laptop screens cleanly.
// SwiftUI forms in an AppKit window. Every change applies at once.
import SwiftUI
import UniformTypeIdentifiers

enum SettingsWindow {
    static var window: NSWindow?
    // open=settings <pane> in settings.request
    static let paneNames = ["appearance", "canvas", "music", "shortcuts", "general"]
    static var shownAt = 0.0  // a window asked for before this does not take the keyboard from Settings (mayFront)
    static var closeToken: NSObjectProtocol?
    private static var releaseWork: DispatchWorkItem?
    /// Tracks which pane indices have already materialized their SwiftUI hosting controller.
    private(set) static var materializedPanes: Set<Int> = []
    private static var isMaking = false
    /// The window and its 5 panes; built at the first open, and again after `release`.
    /// Non-selected tabs instantiate their SwiftUI `NSHostingController` lazily on `willSelect` to cut open stalls.
    static func make(initialPane: Int = 0) -> NSWindow {
        let tabs = Panes()
        tabs.tabStyle = .toolbar
        let c = Copy.Pref.self
        let specs: [(String, String, () -> AnyView)] = [
            (c.appearance, "paintpalette", { AnyView(AppearancePane()) }),
            (c.canvas, "square.grid.3x3", { AnyView(CanvasPane()) }),
            (c.music, "music.note", { AnyView(MusicPane()) }),
            (c.shortcuts, "keyboard", { AnyView(ShortcutsPane()) }),
            (c.general, "gearshape", { AnyView(GeneralPane()) }),
        ]
        materializedPanes.removeAll()
        isMaking = true
        defer { isMaking = false }
        let activeIdx = specs.indices.contains(initialPane) ? initialPane : 0
        for (idx, (title, icon, builder)) in specs.enumerated() {
            let container = LazyPaneContainer(title: title, paneIndex: idx, builder: builder)
            if idx == activeIdx {
                container.ensureLoaded()
                materializedPanes.insert(idx)
            }
            let item = NSTabViewItem(viewController: container)
            item.label = title
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        tabs.selectedTabViewItemIndex = activeIdx
        let w = NSWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable]
        w.toolbarStyle = .preference
        w.isReleasedWhenClosed = false
        // it opens over the full-screen canvas, not on another Space
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.center()
        // 30 s after it closes the window and its panes are let go (the swatches stay in
        // AppearancePane.cache): a window you opened once is not 5 SwiftUI trees for the rest of the run.
        closeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: w, queue: .main
        ) { _ in
            Backgrounds.settingsOpen = false
            SettingsSearchState.shared.reset()
            releaseWork?.cancel()
            let work = DispatchWorkItem { release() }
            releaseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
        }
        return w
    }
    static func makePaneController(title: String, paneIndex: Int = 0, builder: () -> AnyView) -> NSViewController {
        let h = NSHostingController(
            rootView: SettingsScrollWrap(paneIndex: paneIndex, content: builder().formStyle(.grouped))
                .buttonBorderShape(.capsule))
        h.title = title
        return h
    }
    static func materializePane(at idx: Int, in tabs: Panes) {
        guard !isMaking, !materializedPanes.contains(idx), tabs.tabViewItems.indices.contains(idx),
            let container = tabs.tabViewItems[idx].viewController as? LazyPaneContainer
        else { return }
        container.ensureLoaded()
        materializedPanes.insert(idx)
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
        materializedPanes.removeAll()
        SettingsSearchState.shared.reset()
        AppearancePane.cache.removeAll()
        AppearancePane.lastCacheKey = ""
        AppearancePane.clearDrawGenerations()
        let active = Settings.shared.theme
        if active.isCustom {
            Backgrounds.clearSwatchCache()
        } else {
            Backgrounds.clearCache()
        }
    }
    /// Command-comma, the gear in the toolbar, or open=settings [pane] in settings.request (pane: an index of
    /// paneNames; nil keeps the one shown).
    static func show(pane: Int? = nil) {
        shownAt = CACurrentMediaTime()
        releaseWork?.cancel()
        releaseWork = nil
        SoundFX.warm()
        Backgrounds.settingsOpen = true
        let w = window ?? make(initialPane: pane ?? 0)
        window = w
        if let pane, let tabs = w.contentViewController as? Panes, tabs.tabViewItems.indices.contains(pane) {
            materializePane(at: pane, in: tabs)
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
    /// Presents an `NSOpenPanel` as a sheet on Settings when visible so it never blocks the rest of the app.
    static func presentOpenPanel(_ panel: NSOpenPanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let w = SettingsWindow.window, w.isVisible {
            panel.beginSheetModal(for: w, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}

/// Appearance-aware semantic colours keyed to Settings' own Light/Dark `ColorScheme` rather than the canvas theme.
enum SettingsSemanticColor {
    static func warning(_ scheme: ColorScheme) -> Color {
        Color(nsColor: Tokens.semanticText(named: "Orange", light: scheme == .light))
    }
    static func danger(_ scheme: ColorScheme) -> Color {
        Color(nsColor: Tokens.danger(light: scheme == .light))
    }
    static func success(_ scheme: ColorScheme) -> Color {
        Color(nsColor: Tokens.semanticText(named: "Green", light: scheme == .light))
    }
}

/// Consistent keyboard focus ring for custom `.buttonStyle(.plain)` controls across Settings and sheets.
struct SettingsFocusRingModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isCapsule: Bool
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .focused($isFocused)
            .overlay {
                let show = isFocused && NSApp.isFullKeyboardAccessEnabled
                if isCapsule {
                    Capsule()
                        .strokeBorder(show ? Color.accentColor : Color.clear, lineWidth: 1.5)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(show ? Color.accentColor : Color.clear, lineWidth: 1.5)
                }
            }
            .allowsHitTesting(false)
    }
}

extension View {
    func settingsFocusRing(cornerRadius: CGFloat = Tokens.Radius.button) -> some View {
        modifier(SettingsFocusRingModifier(cornerRadius: cornerRadius, isCapsule: false))
    }
    func settingsCapsuleFocusRing() -> some View {
        modifier(SettingsFocusRingModifier(cornerRadius: 0, isCapsule: true))
    }
}

/// Measures a Settings pane's natural height and wraps it in a vertical ScrollView clamped to the screen's
/// visible height so short panes fit tightly with zero scrollbars and tall panes never overflow off-screen.
private struct SettingsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension View {
    /// A few choices side by side, as round as the buttons: the system rounds them fully only at this size.
    func choices() -> some View { pickerStyle(.segmented).controlSize(.large) }
    /// The name of such a row with no note under it: on the middle line of its choices.
    func besideChoices() -> some View { frame(minHeight: 28) }
}

/// Subtle HIG-native info button that opens a readable popover with plain-English help and an example or shortcut.
/// Keyboard-focusable, VoiceOver accessible, zero visual clutter at rest.
struct SettingsHelpButton: View {
    let title: String
    let bodyText: String
    @State private var isPresented = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    init(title: String, body: String) {
        self.title = title
        self.bodyText = body
    }

    var body: some View {
        Button {
            haptic(.pass)
            isPresented.toggle()
        } label: {
            Image(systemName: isPresented ? "questionmark.circle.fill" : "questionmark.circle")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(
                    isPresented || isHovered || isFocused
                        ? Color.primary.opacity(0.88) : Color.secondary.opacity(0.62)
                )
                .frame(width: 20, height: 20)
                .contentShape(Circle())
                .scaleEffect(isPresented && !calm ? 0.94 : 1.0)
                .animation(calm ? nil : .easeOut(duration: Tokens.press), value: isPresented)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($isFocused)
        .overlay(
            Circle()
                .strokeBorder(
                    isFocused && NSApp.isFullKeyboardAccessEnabled ? Color.accentColor : Color.clear,
                    lineWidth: 1.5
                )
        )
        .onHover { over in
            withAnimation(calm ? nil : .easeOut(duration: over ? Tokens.hoverIn : Tokens.hoverOut)) {
                isHovered = over
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow) === SettingsWindow.window { isHovered = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isHovered = false
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(bodyText)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
        .help("About \(title)")
        .accessibilityLabel("Help: \(title)")
        .accessibilityHint("Shows an explanation for \(title).")
    }
}

/// Label paired with an optional subtitle and `SettingsHelpButton`, for Pickers and LabeledContent rows.
struct SettingsRowLabel: View {
    let title: String
    var note: String? = nil
    var helpBody: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 4) {
                Text(title)
                if let helpBody {
                    SettingsHelpButton(title: title, body: helpBody)
                }
            }
            if let note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Toggle row that places `SettingsHelpButton` outside `Toggle`'s clickable label so clicking `?` never flips
/// the switch.
struct SettingsToggleRow: View {
    let title: String
    var note: String? = nil
    var noteColor: Color? = nil
    var helpBody: String? = nil
    let isOn: Binding<Bool>
    var isDisabled: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 4) {
                    Text(title)
                        .foregroundStyle(isDisabled ? .secondary : .primary)
                    if let helpBody {
                        SettingsHelpButton(title: title, body: helpBody)
                    }
                }
                if let note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(noteColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(isDisabled)
                .accessibilityLabel(title)
        }
    }
}

/// Pure validator for unpacked Chromium extension IDs pasted into the optional bridge setup.
enum ExtensionIDValidation {
    static let placeholder = String(repeating: "a", count: 32)

    enum Status: Equatable {
        case empty
        case valid(id: String)
        case invalid(String)
    }

    static func normalize(_ raw: String) -> String {
        var id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.lowercased().hasPrefix("chrome-extension://") {
            id = String(id.dropFirst("chrome-extension://".count))
        }
        return id.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func check(_ raw: String) -> Status {
        let id = normalize(raw)
        if id.isEmpty { return .empty }
        if id.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return .invalid("Remove spaces from the Extension ID.")
        }
        if id.unicodeScalars.contains(where: { $0.value >= 0x41 && $0.value <= 0x5A }) {
            return .invalid("Use lowercase letters a to p only (no uppercase letters).")
        }
        if id.unicodeScalars.contains(where: { $0.value < 0x61 || $0.value > 0x70 }) {
            return .invalid("Extension IDs contain only lowercase letters a to p.")
        }
        if id.unicodeScalars.count != 32 {
            return .invalid("Must be exactly 32 characters (currently \(id.unicodeScalars.count)).")
        }
        if id == placeholder {
            return .invalid("Replace the placeholder ID with your unpacked extension ID from Chrome.")
        }
        return .valid(id: id)
    }
}
/// Static index entry for native Settings search across all 5 panes and key canvas actions.
struct SettingsSearchEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let paneIndex: Int
    let section: String
    let expandSection: String?
    let keywords: [String]
    let shortcutKeyID: String?
    let anchorID: String
    let isAction: Bool

    init(
        id: String,
        title: String,
        subtitle: String,
        paneIndex: Int,
        section: String,
        expandSection: String? = nil,
        keywords: [String] = [],
        shortcutKeyID: String? = nil,
        anchorID: String? = nil,
        isAction: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.paneIndex = paneIndex
        self.section = section
        self.expandSection = expandSection
        self.keywords = keywords
        self.shortcutKeyID = shortcutKeyID
        self.anchorID = anchorID ?? id
        self.isAction = isAction
    }

    var paneTitle: String {
        switch paneIndex {
        case 0: return Copy.Pref.appearance
        case 1: return Copy.Pref.canvas
        case 2: return Copy.Pref.music
        case 3: return Copy.Pref.shortcuts
        case 4: return Copy.Pref.general
        default: return Copy.Pref.general
        }
    }

    var paneSymbol: String {
        switch paneIndex {
        case 0: return "paintpalette"
        case 1: return "square.grid.3x3"
        case 2: return "music.note"
        case 3: return "keyboard"
        case 4: return "gearshape"
        default: return "gearshape"
        }
    }
}

/// Static search catalog indexing every control across all 5 panes plus key canvas actions without materializing views.
enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = [
        // Pane 0: Appearance
        SettingsSearchEntry(
            id: "appearance.theme",
            title: Copy.Pref.theme,
            subtitle: "Choose a studio theme, Desktop picture, or your own wallpaper images.",
            paneIndex: 0,
            section: Copy.Pref.theme,
            keywords: [
                "world", "theme", "wallpaper", "background", "chukki", "graphite", "blueprint", "dusk", "ember",
                "tide", "dawn", "paper", "topo", "wave", "halftone", "desktop", "void", "dark", "light", "custom",
                "photo", "image", "import", "upload",
            ]
        ),
        SettingsSearchEntry(
            id: "appearance.finish",
            title: Copy.Pref.finish,
            subtitle: "Sharp, Clear, or Frosted glass finish, plus blur strength and tint.",
            paneIndex: 0,
            section: Copy.Pref.customize,
            keywords: ["finish", "blur", "glass", "frosted", "clear", "sharp", "strength", "tint", "translucency"]
        ),
        SettingsSearchEntry(
            id: "appearance.seeThrough",
            title: Copy.Pref.seeThrough,
            subtitle: Copy.Pref.seeThroughNote,
            paneIndex: 0,
            section: Copy.Pref.customize,
            keywords: ["see-through", "transparent", "glass", "blur", "desktop", "behind", "window"]
        ),
        SettingsSearchEntry(
            id: "appearance.colours",
            title: "Theme colours and gradient",
            subtitle: "Customize theme colours, gradient angle, variants, or halftone cell size.",
            paneIndex: 0,
            section: Copy.Pref.customize,
            keywords: [
                "colours", "colors", "palette", "gradient", "angle", "variant", "shuffle", "halftone", "cell",
            ]
        ),
        SettingsSearchEntry(
            id: "appearance.gridStyle",
            title: Copy.Pref.grid,
            subtitle: "Draw Dots, Lines, or no grid across the canvas.",
            paneIndex: 0,
            section: Copy.Pref.surfaceMotion,
            keywords: ["grid", "dots", "lines", "off", "pattern", "canvas"],
            shortcutKeyID: "grid"
        ),
        SettingsSearchEntry(
            id: "appearance.motion",
            title: Copy.Pref.motion,
            subtitle: Copy.Pref.motionNote,
            paneIndex: 0,
            section: Copy.Pref.surfaceMotion,
            keywords: ["animations", "motion", "reduce motion", "calm", "springs", "fades", "instant", "speed"]
        ),
        SettingsSearchEntry(
            id: "appearance.depth",
            title: Copy.Pref.depth,
            subtitle: Copy.Pref.depthNote,
            paneIndex: 0,
            section: Copy.Pref.surfaceMotion,
            keywords: ["depth", "vignette", "darken", "edges", "zoom"]
        ),
        SettingsSearchEntry(
            id: "appearance.ripple",
            title: Copy.Pref.ripple,
            subtitle: Copy.Pref.rippleNote,
            paneIndex: 0,
            section: Copy.Pref.surfaceMotion,
            keywords: ["ripple", "click", "wave", "grid", "effect"]
        ),

        // Pane 1: Canvas
        SettingsSearchEntry(
            id: "canvas.browsers",
            title: Copy.Pref.browsers,
            subtitle: Copy.Pref.browsersNote,
            paneIndex: 1,
            section: Copy.Pref.browsers,
            keywords: [
                "browsers", "chrome", "safari", "firefox", "brave", "edge", "dia", "engines", "enable", "disable",
            ]
        ),
        SettingsSearchEntry(
            id: "canvas.snapGrid",
            title: Copy.Pref.snap,
            subtitle: "Align windows to the canvas grid on release.",
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["snap", "grid", "align", "magnetic", "placement"],
            shortcutKeyID: "snap"
        ),
        SettingsSearchEntry(
            id: "canvas.guides",
            title: Copy.Pref.guides,
            subtitle: "Show blue alignment lines and equal-gap badges while dragging.",
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["guides", "alignment", "lines", "spacing", "snap", "ruler"],
            shortcutKeyID: "guides"
        ),
        SettingsSearchEntry(
            id: "canvas.clickFocus",
            title: Copy.Pref.clickFocus,
            subtitle: Copy.Pref.clickFocusNote,
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["click", "focus", "zoom", "interact", "page", "title bar", "pinch", "tap"]
        ),
        SettingsSearchEntry(
            id: "canvas.focusBackdrop",
            title: Copy.Pref.focusBackdrop,
            subtitle: Copy.Pref.focusBackdropNote,
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["focus", "backdrop", "blur", "dim", "canvas", "behind", "narrow", "background"]
        ),
        SettingsSearchEntry(
            id: "canvas.toolbarPlace",
            title: Copy.Pref.toolbarPlace,
            subtitle: Copy.Pref.toolbarPlaceNote,
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["toolbar", "position", "top", "center", "bottom", "left", "dock", "vertical tabs", "pill"]
        ),
        SettingsSearchEntry(
            id: "canvas.lastLayout",
            title: Copy.Pref.arrangeStyle,
            subtitle: Copy.Pref.arrangeStyleNote,
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: [
                "autofill", "magic fit", "fill screen", "arrange", "wand", "grid", "layout", "by profile",
                "around this window", "by last use", "organize",
            ],
            shortcutKeyID: "layout.fill"
        ),
        SettingsSearchEntry(
            id: "canvas.showMap",
            title: Copy.Pref.showMap,
            subtitle: "Show a compact canvas overview in the top-right corner.",
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["minimap", "map", "overview", "zoom", "corner", "keep minimap expanded", "mapOpen"]
        ),
        SettingsSearchEntry(
            id: "canvas.clock",
            title: Copy.Pref.clock,
            subtitle: "Show the current time and date on the open canvas.",
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: ["clock", "time", "date", "zoomed out"]
        ),
        SettingsSearchEntry(
            id: "canvas.miniVideo",
            title: Copy.Pref.video,
            subtitle: Copy.Pref.videoNote,
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: [
                "pip", "floating video", "picture in picture", "mini video", "corner", "player", "youtube", "video",
            ],
            shortcutKeyID: "miniVideo"
        ),
        SettingsSearchEntry(
            id: "canvas.autoRescueDRM",
            title: Copy.Pref.autoRescueDRM,
            subtitle: Copy.Pref.autoRescueDRMNote,
            paneIndex: 1,
            section: Copy.Pref.workspaceLayout,
            keywords: [
                "drm", "netflix", "apple tv", "disney", "hulu", "prime", "protected video", "black screen",
                "streaming", "rescue",
            ]
        ),
        SettingsSearchEntry(
            id: "canvas.switcherTabs",
            title: Copy.Pref.switcherTabs,
            subtitle: Copy.Pref.switcherTabsNote,
            paneIndex: 1,
            section: Copy.Pref.newWindows,
            keywords: ["tabs", "switcher", "search tabs", "go to window", "find tab", "all view", "tab drawer"],
            shortcutKeyID: "goto"
        ),
        SettingsSearchEntry(
            id: "canvas.switcherScope",
            title: Copy.Pref.switcherScope,
            subtitle: Copy.Pref.switcherScopeNote,
            paneIndex: 1,
            section: Copy.Pref.newWindows,
            keywords: ["switcher", "scope", "all", "windows", "tabs", "go to window", "filter"],
            shortcutKeyID: "goto"
        ),
        SettingsSearchEntry(
            id: "canvas.newWindowProfile",
            title: Copy.Pref.newWith,
            subtitle: Copy.Pref.newWithNote,
            paneIndex: 1,
            section: Copy.Pref.newWindows,
            keywords: ["profile", "new window", "ask each time", "work", "personal", "account", "chrome"],
            shortcutKeyID: "newWindow"
        ),
        SettingsSearchEntry(
            id: "canvas.confirmCloseMultiTab",
            title: Copy.Pref.confirmCloseMultiTab,
            subtitle: Copy.Pref.confirmCloseMultiTabNote,
            paneIndex: 1,
            section: Copy.Pref.newWindows,
            keywords: ["confirm", "close", "tabs", "warning", "private", "incognito", "accident"],
            shortcutKeyID: "closeWindow"
        ),
        SettingsSearchEntry(
            id: "canvas.extensionBridge",
            title: Copy.Pref.extBridge,
            subtitle: Copy.Pref.extBridgeNote,
            paneIndex: 1,
            section: Copy.Pref.newWindows,
            expandSection: "bridge",
            keywords: [
                "extension", "chrome", "bridge", "native host", "chromium", "url", "tab sleeping", "load unpacked",
                "manifest",
            ]
        ),
        SettingsSearchEntry(
            id: "canvas.smartRules",
            title: Copy.Pref.smartRules,
            subtitle: Copy.Pref.smartRulesNote,
            paneIndex: 1,
            section: Copy.Pref.smartRules,
            expandSection: "smartRules",
            keywords: [
                "smart rules", "auto-stack", "auto-colour", "auto-color", "domain", "media", "profile", "group",
                "rules", "filter lenses",
            ]
        ),
        SettingsSearchEntry(
            id: "canvas.liveWindows",
            title: Copy.Pref.live,
            subtitle: Copy.Pref.liveNote,
            paneIndex: 1,
            section: Copy.Pref.performance,
            expandSection: "performance",
            keywords: ["live windows", "memory", "ram", "cpu", "performance", "240 mb", "budget", "speed", "slots"]
        ),
        SettingsSearchEntry(
            id: "canvas.saverEvery",
            title: Copy.Pref.every,
            subtitle: Copy.Pref.everyNote,
            paneIndex: 1,
            section: Copy.Pref.performance,
            expandSection: "performance",
            keywords: [
                "background", "refresh", "thumbnail", "interval", "paused", "cpu", "memory", "idle", "seconds",
                "minute",
            ]
        ),
        SettingsSearchEntry(
            id: "canvas.batterySaver",
            title: Copy.Pref.saver,
            subtitle: Copy.Pref.saverNote,
            paneIndex: 1,
            section: Copy.Pref.performance,
            expandSection: "performance",
            keywords: [
                "battery", "battery saver", "low power", "20%", "auto", "on battery", "power", "unplugged", "laptop",
                "energy", "cpu",
            ]
        ),

        // Pane 2: Music
        SettingsSearchEntry(
            id: "music.playBar",
            title: Copy.Pref.playBar,
            subtitle: Copy.Pref.playNote,
            paneIndex: 2,
            section: Copy.Pref.music,
            keywords: ["music", "now playing", "bar", "player", "spotify", "apple music", "audio", "song", "playback"]
        ),
        SettingsSearchEntry(
            id: "music.equalizer",
            title: Copy.Pref.equalizer,
            subtitle: Copy.Pref.eqNote,
            paneIndex: 2,
            section: Copy.Pref.music,
            keywords: ["equalizer", "eq", "visualizer", "audio", "bars", "music", "waveform"]
        ),
        SettingsSearchEntry(
            id: "music.eqColours",
            title: "Visualizer colours",
            subtitle: Copy.Pref.eqColoursNote,
            paneIndex: 2,
            section: Copy.Pref.music,
            keywords: ["equalizer", "colours", "colors", "cover", "classic", "aurora", "sunset", "ink", "artwork"]
        ),
        SettingsSearchEntry(
            id: "music.eqSmall",
            title: Copy.Pref.eqSmall,
            subtitle: "Choose Bars, Halo, Tide, or Record for the compact Now Playing bar.",
            paneIndex: 2,
            section: Copy.Pref.eqSmall,
            keywords: ["equalizer", "compact", "small", "bars", "halo", "tide", "record"]
        ),
        SettingsSearchEntry(
            id: "music.eqLook",
            title: Copy.Pref.eqLook,
            subtitle: "Choose the visualizer shown in the expanded Now Playing card.",
            paneIndex: 2,
            section: Copy.Pref.eqLook,
            keywords: [
                "equalizer", "expanded", "visualizer", "lamps", "scope", "mirror", "ribbons", "hills", "ridges",
                "halftone", "beads",
            ]
        ),

        // Pane 3: Shortcuts & key canvas actions
        SettingsSearchEntry(
            id: "shortcuts.hotKeyMods",
            title: Copy.Pref.keysUse,
            subtitle: Copy.Pref.keysUseNote,
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: [
                "shortcuts", "hotkeys", "modifier", "control-option", "command", "voiceover", "accessibility",
                "conflict", "keys",
            ]
        ),
        SettingsSearchEntry(
            id: "shortcuts.list",
            title: "All shortcuts and gestures",
            subtitle: "Full reference for keyboard shortcuts, trackpad pinch, scroll, and four-finger tap.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["shortcuts", "gestures", "keyboard", "pinch", "four-finger tap", "scroll", "pan", "zoom"],
            shortcutKeyID: "shortcuts"
        ),
        SettingsSearchEntry(
            id: "action.fillScreen",
            title: "Fill Screen / Magic Fit",
            subtitle: "Scale and fit all open windows onto the canvas cleanly.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["autofill", "magic fit", "fill screen", "arrange", "wand", "fit all", "layout"],
            shortcutKeyID: "layout.fill",
            anchorID: "shortcuts.list",
            isAction: true
        ),
        SettingsSearchEntry(
            id: "action.goToWindow",
            title: "Go to Window",
            subtitle: "Jump to any open window or browser tab instantly.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["go to window", "switcher", "jump", "find", "search", "tabs", "tab drawer", "cmd k"],
            shortcutKeyID: "goto",
            anchorID: "shortcuts.list",
            isAction: true
        ),
        SettingsSearchEntry(
            id: "action.scenes",
            title: "Scenes",
            subtitle: "Save and restore named canvas layouts and workspaces.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["scenes", "workspaces", "bookmarks", "layouts", "save", "restore"],
            shortcutKeyID: "scenes",
            anchorID: "shortcuts.list",
            isAction: true
        ),
        SettingsSearchEntry(
            id: "action.split",
            title: "Split and Swap Sides",
            subtitle: "View two windows side by side at full size or swap their sides.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["split", "side by side", "swap sides", "dual", "half"],
            shortcutKeyID: "splitFocus",
            anchorID: "shortcuts.list",
            isAction: true
        ),
        SettingsSearchEntry(
            id: "action.focus",
            title: "Focus This Window",
            subtitle: "Zoom the active window to fill the screen.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["focus", "zoom", "fill", "enter", "return", "pinch", "click"],
            shortcutKeyID: "focus",
            anchorID: "shortcuts.list",
            isAction: true
        ),
        SettingsSearchEntry(
            id: "action.workbench",
            title: "Filter Lenses, Page Cutouts, and Tab Drawer",
            subtitle: "Filter windows, float live page cutouts, and browse open tabs on the canvas.",
            paneIndex: 3,
            section: Copy.Pref.shortcuts,
            keywords: ["filter lenses", "lens", "page cutouts", "cutouts", "tab drawer", "tabs", "pin", "clip"],
            anchorID: "shortcuts.list",
            isAction: true
        ),

        // Pane 4: General
        SettingsSearchEntry(
            id: "general.openAtLogin",
            title: Copy.Pref.login,
            subtitle: Copy.Pref.loginNote,
            paneIndex: 4,
            section: Copy.Pref.startup,
            keywords: ["login", "startup", "launch", "boot", "automatically", "sign in"]
        ),
        SettingsSearchEntry(
            id: "general.fullScreen",
            title: Copy.Pref.fullScreen,
            subtitle: Copy.Pref.fullScreenNote,
            paneIndex: 4,
            section: Copy.Pref.startup,
            keywords: ["full screen", "fullscreen", "window", "startup", "launch", "space"],
            shortcutKeyID: "fullScreen"
        ),
        SettingsSearchEntry(
            id: "general.canvasApps",
            title: Copy.Companion.sectionTitle,
            subtitle: Copy.Companion.sectionNote,
            paneIndex: 4,
            section: Copy.Companion.sectionTitle,
            keywords: [
                "companion", "apps", "canvas apps", "claude", "antigravity", "zed", "rex", "cursor",
                "ghostty", "terminal", "iterm", "editor", "ide", "pull", "split", "desktop", "opt-in",
                "linear", "notion", "todoist", "obsidian", "slack", "figma", "vscode",
            ]
        ),
        SettingsSearchEntry(
            id: "general.haptics",
            title: Copy.Pref.haptics,
            subtitle: Copy.Pref.hapticsNote,
            paneIndex: 4,
            section: Copy.Pref.feedback,
            keywords: ["haptics", "trackpad", "tactile", "vibration", "force touch", "snaps", "feedback"]
        ),
        SettingsSearchEntry(
            id: "general.soundFX",
            title: Copy.Pref.soundFX,
            subtitle: Copy.Pref.soundFXNote,
            paneIndex: 4,
            section: Copy.Pref.feedback,
            keywords: ["sound", "sound effects", "audio", "mute", "taps", "glides", "feedback", "snaps"]
        ),
        SettingsSearchEntry(
            id: "general.soundVolume",
            title: Copy.Pref.soundVolume,
            subtitle: "Adjust loudness for Chukki sound effects.",
            paneIndex: 4,
            section: Copy.Pref.feedback,
            keywords: ["volume", "sound", "loudness", "speaker", "audio", "feedback"]
        ),
        SettingsSearchEntry(
            id: "general.captureFolder",
            title: Copy.Capture.saveLocation,
            subtitle: Copy.Capture.saveLocationNote,
            paneIndex: 4,
            section: Copy.Capture.sectionTitle,
            keywords: ["screenshot", "record", "video", "save", "folder", "location", "path", "mp4", "png", "tooltip"]
        ),
        SettingsSearchEntry(
            id: "general.captureCopyClipboard",
            title: Copy.Capture.copyClipboard,
            subtitle: Copy.Capture.copyClipboardNote,
            paneIndex: 4,
            section: Copy.Capture.sectionTitle,
            keywords: ["screenshot", "copy", "clipboard", "paste", "png", "share"]
        ),
        SettingsSearchEntry(
            id: "general.captureVideoFPS",
            title: Copy.Capture.quality,
            subtitle: Copy.Capture.qualityNote,
            paneIndex: 4,
            section: Copy.Capture.sectionTitle,
            keywords: ["record", "video", "fps", "30", "60", "quality", "h264", "mp4", "capture"]
        ),
        SettingsSearchEntry(
            id: "general.captureIncludePointer",
            title: Copy.Capture.includePointer,
            subtitle: Copy.Capture.includePointerNote,
            paneIndex: 4,
            section: Copy.Capture.sectionTitle,
            keywords: ["pointer", "cursor", "mouse", "screenshot", "capture", "record"]
        ),
        SettingsSearchEntry(
            id: "general.updates",
            title: Copy.Update.daily,
            subtitle: Copy.Update.dailyNote,
            paneIndex: 4,
            section: Copy.Pref.about,
            keywords: ["updates", "version", "github", "upgrade", "release", "check for updates"]
        ),
        SettingsSearchEntry(
            id: "general.tour",
            title: Copy.Pref.replayTour,
            subtitle: "Walk through gestures, stacking, music, and canvas worlds.",
            paneIndex: 4,
            section: Copy.Pref.about,
            keywords: ["tour", "interactive tour", "onboarding", "tutorial", "walkthrough", "getting started", "help"]
        ),
        SettingsSearchEntry(
            id: "general.permissions",
            title: Copy.Pref.checkPermissions,
            subtitle: "Verify Screen Recording and Accessibility permissions.",
            paneIndex: 4,
            section: Copy.Pref.about,
            keywords: ["permissions", "screen recording", "accessibility", "privacy", "system settings", "grant"]
        ),
        SettingsSearchEntry(
            id: "general.reportIssue",
            title: Copy.Issue.title,
            subtitle: Copy.Issue.subtitle,
            paneIndex: 4,
            section: Copy.Pref.about,
            keywords: ["report", "issue", "bug", "diagnostics", "zip", "support", "logs"]
        ),
        SettingsSearchEntry(
            id: "general.debugMode",
            title: Copy.Pref.debugMode,
            subtitle: Copy.Pref.debugNote,
            paneIndex: 4,
            section: Copy.Pref.debug,
            keywords: [
                "debug", "logs", "finder", "diagnostics", "frame rate", "fps", "perf", "cpu", "gpu", "memory",
                "stutter",
            ]
        ),
    ]

    static func entry(id: String?) -> SettingsSearchEntry? {
        guard let id else { return nil }
        return entries.first { $0.id == id }
    }

    private static func compact(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
    }

    static func search(_ rawQuery: String) -> [SettingsSearchEntry] {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let compactQ = compact(q)
        let tokens = q.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(entry: SettingsSearchEntry, score: Int, order: Int)] = []
        scored.reserveCapacity(16)

        for (idx, entry) in entries.enumerated() {
            let title = entry.title.lowercased()
            let subtitle = entry.subtitle.lowercased()
            let section = entry.section.lowercased()
            let pane = entry.paneTitle.lowercased()
            let kws = entry.keywords.map { $0.lowercased() }
            let compactTitle = compact(title)
            let compactKws = kws.map(compact)

            var allMatch = true
            var score = 0

            if title == q {
                score += 1000
            } else if title.hasPrefix(q) {
                score += 520
            } else if title.contains(q) {
                score += 320
            } else if !compactQ.isEmpty && compactTitle.contains(compactQ) {
                score += 260
            }

            if kws.contains(q) || (!compactQ.isEmpty && compactKws.contains(compactQ)) {
                score += 280
            } else if kws.contains(where: { $0.hasPrefix(q) }) {
                score += 190
            } else if kws.contains(where: { $0.contains(q) }) {
                score += 130
            } else if subtitle.contains(q) || section.contains(q) || pane.contains(q) {
                score += 70
            }

            for tok in tokens {
                let compactTok = compact(tok)
                var tokScore = 0
                if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "%" })
                    .contains(where: { $0.hasPrefix(tok) })
                {
                    tokScore = max(tokScore, 70)
                } else if title.contains(tok) || (!compactTok.isEmpty && compactTitle.contains(compactTok)) {
                    tokScore = max(tokScore, 45)
                }

                if kws.contains(tok) || (!compactTok.isEmpty && compactKws.contains(compactTok)) {
                    tokScore = max(tokScore, 65)
                } else if kws.contains(where: { $0.hasPrefix(tok) }) {
                    tokScore = max(tokScore, 45)
                } else if kws.contains(where: { $0.contains(tok) })
                    || (!compactTok.isEmpty && compactKws.contains(where: { $0.contains(compactTok) }))
                {
                    tokScore = max(tokScore, 30)
                }

                if section.contains(tok) || pane.contains(tok) {
                    tokScore = max(tokScore, 20)
                } else if subtitle.contains(tok) {
                    tokScore = max(tokScore, 15)
                }

                if tokScore == 0 {
                    allMatch = false
                    break
                }
                score += tokScore
            }

            guard allMatch, score > 0 else { continue }
            if !entry.isAction { score += 12 }
            scored.append((entry, score, idx))
        }

        return
            scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .map(\.entry)
    }
}

/// Shared search state driving the pinned Settings search header, pane jump, auto-expand, and spotlight highlight.
final class SettingsSearchState: ObservableObject {
    static let shared = SettingsSearchState()

    @Published var query: String = "" {
        didSet {
            if query != oldValue {
                selectedIndex = 0
            }
        }
    }
    @Published var selectedIndex: Int = 0
    @Published var highlightedID: String? = nil
    @Published var highlightToken: Int = 0
    @Published var requestedExpandSection: String? = nil
    @Published var focusTrigger: Int = 0
    @Published var isSearchFocused: Bool = false
    @Published var fallbackAnchorOverride: String? = nil
    @Published var fallbackHint: String? = nil

    private var highlightClearWork: DispatchWorkItem?
    private var hintClearWork: DispatchWorkItem?

    var results: [SettingsSearchEntry] {
        SettingsSearchIndex.search(query)
    }

    var highlightedAnchorID: String? {
        if let fallbackAnchorOverride { return fallbackAnchorOverride }
        guard let highlightedID else { return nil }
        return SettingsSearchIndex.entry(id: highlightedID)?.anchorID ?? highlightedID
    }

    /// Returns a fallback anchor and plain-English hint when a theme-gated Appearance setting is not shown for the
    /// active world.
    static func themeGateFallback(for entryID: String, theme: Theme, finish: Finish) -> (anchor: String, hint: String)?
    {
        switch entryID {
        case "appearance.finish":
            guard !theme.supportsFinish else { return nil }
            return ("appearance.theme", "Finish is available for Desktop and custom image worlds. Pick one above.")
        case "appearance.seeThrough":
            if !theme.supportsFinish {
                return (
                    "appearance.theme", "See-through window is available for Desktop with Clear or Frosted finish."
                )
            }
            if finish == .sharp {
                return ("appearance.finish", "Choose Clear or Frosted finish below to enable See-through window.")
            }
            return nil
        case "appearance.colours":
            guard !(theme.isAxial || theme.supportsColourWells || theme.isHalftone || theme.supportsVariants) else {
                return nil
            }
            return ("appearance.theme", "\(theme.displayName) uses a fixed palette. Pick a customizable world above.")
        case "appearance.gridStyle":
            guard !theme.supportsGrid else { return nil }
            return ("appearance.theme", "\(theme.displayName) has no grid. Pick another world above to adjust it.")
        case "appearance.ripple":
            guard !theme.supportsRipple else { return nil }
            return ("appearance.theme", "\(theme.displayName) does not show grid ripples. Pick a gridded world above.")
        default:
            return nil
        }
    }

    func requestFocus() {
        focusTrigger &+= 1
    }

    func clearSearch() {
        query = ""
        selectedIndex = 0
    }

    func clearFallbackHint() {
        hintClearWork?.cancel()
        hintClearWork = nil
        fallbackHint = nil
    }

    func moveSelection(by delta: Int) {
        let items = results
        guard !items.isEmpty else {
            selectedIndex = 0
            return
        }
        let next = (selectedIndex + delta + items.count) % items.count
        selectedIndex = next
        announce("\(items[next].title), \(items[next].paneTitle), \(next + 1) of \(items.count)")
    }

    @discardableResult
    func jumpToSelected() -> Bool {
        let items = results
        guard !items.isEmpty else { return false }
        let idx = min(max(selectedIndex, 0), items.count - 1)
        jump(to: items[idx])
        return true
    }

    func jump(to entry: SettingsSearchEntry) {
        haptic(.change)
        clearSearch()
        requestedExpandSection = entry.expandSection
        highlightToken &+= 1
        let token = highlightToken
        let fallback = Self.themeGateFallback(
            for: entry.id, theme: Settings.shared.theme, finish: Settings.shared.finish)
        fallbackAnchorOverride = fallback?.anchor
        fallbackHint = fallback?.hint
        highlightedID = entry.id

        if let w = SettingsWindow.window, let tabs = w.contentViewController as? Panes,
            tabs.tabViewItems.indices.contains(entry.paneIndex)
        {
            SettingsWindow.materializePane(at: entry.paneIndex, in: tabs)
            if tabs.selectedTabViewItemIndex != entry.paneIndex {
                tabs.selectedTabViewItemIndex = entry.paneIndex
            }
        }

        if let w = SettingsWindow.window, w.firstResponder is NSText {
            w.makeFirstResponder(nil)
        }

        highlightClearWork?.cancel()
        let clear = DispatchWorkItem { [weak self] in
            guard let self, self.highlightToken == token else { return }
            self.highlightedID = nil
            self.fallbackAnchorOverride = nil
        }
        highlightClearWork = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: clear)

        hintClearWork?.cancel()
        if fallback != nil {
            let clearHint = DispatchWorkItem { [weak self] in
                guard let self, self.highlightToken == token else { return }
                self.fallbackHint = nil
            }
            hintClearWork = clearHint
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: clearHint)
        }

        if let fallback {
            announce("Opened \(entry.paneTitle). \(fallback.hint)")
        } else {
            announce("Opened \(entry.title) in \(entry.paneTitle)")
        }
    }

    func reset() {
        highlightClearWork?.cancel()
        highlightClearWork = nil
        hintClearWork?.cancel()
        hintClearWork = nil
        query = ""
        selectedIndex = 0
        highlightedID = nil
        fallbackAnchorOverride = nil
        fallbackHint = nil
        requestedExpandSection = nil
        isSearchFocused = false
    }

    private func announce(_ message: String) {
        guard isVoiceOverEnabledCached(), let target = SettingsWindow.window ?? NSApp else { return }
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

/// Marks a Settings row as a search scroll target and applies a calm-aware ~1.2 s accent spotlight on jump.
struct SettingsSearchAnchorModifier: ViewModifier {
    let anchorID: String
    @ObservedObject private var search = SettingsSearchState.shared

    private var isHighlighted: Bool {
        search.highlightedID == anchorID || search.highlightedAnchorID == anchorID
    }

    func body(content: Content) -> some View {
        content
            .id(anchorID)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? Color.accentColor.opacity(0.11) : Color.clear)
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? Color.accentColor.opacity(0.55) : Color.clear,
                        lineWidth: 1.5
                    )
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            )
            .animation(
                calm ? nil : .easeOut(duration: isHighlighted ? 0.16 : 0.32),
                value: isHighlighted
            )
    }
}

extension View {
    func settingsSearchAnchor(_ id: String) -> some View {
        modifier(SettingsSearchAnchorModifier(anchorID: id))
    }
    @ViewBuilder
    func settingsSearchAnchor(_ id: String, when active: Bool) -> some View {
        if active {
            modifier(SettingsSearchAnchorModifier(anchorID: id))
        } else {
            self
        }
    }
}

/// Native AppKit text field inside the pinned Settings search header for crisp keyboard routing
/// (`⌘F`, `↑`/`↓`, `Return`, and `Esc` clears search before closing Settings).
private struct SettingsSearchTextField: NSViewRepresentable {
    let paneIndex: Int
    @Binding var text: String
    @Binding var isFocused: Bool
    let focusTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5, weight: .regular)
        field.placeholderString = Copy.Pref.searchPlaceholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel(Copy.Pref.searchLabel)
        field.setAccessibilityRole(.textField)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                guard let win = nsView.window else { return }
                if let tabs = win.contentViewController as? Panes,
                    tabs.selectedTabViewItemIndex != paneIndex
                {
                    return
                }
                win.makeFirstResponder(nsView)
                nsView.currentEditor()?.selectedRange = NSRange(location: nsView.stringValue.count, length: 0)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsSearchTextField
        var lastFocusTrigger: Int

        init(parent: SettingsSearchTextField) {
            self.parent = parent
            self.lastFocusTrigger = parent.focusTrigger
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                if !SettingsSearchState.shared.query.isEmpty {
                    SettingsSearchState.shared.moveSelection(by: 1)
                    return true
                }
            } else if commandSelector == #selector(NSResponder.moveUp(_:)) {
                if !SettingsSearchState.shared.query.isEmpty {
                    SettingsSearchState.shared.moveSelection(by: -1)
                    return true
                }
            } else if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if !SettingsSearchState.shared.query.isEmpty {
                    _ = SettingsSearchState.shared.jumpToSelected()
                    return true
                }
            } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if !SettingsSearchState.shared.query.isEmpty {
                    SettingsSearchState.shared.clearSearch()
                    return true
                }
                control.window?.makeFirstResponder(nil)
                control.window?.performClose(nil)
                return true
            }
            return false
        }
    }
}

/// Restrained pinned search header rendered at the top of each Settings pane without changing pane width.
private struct SettingsSearchHeader: View {
    let paneIndex: Int
    @ObservedObject private var search = SettingsSearchState.shared
    @State private var clearHovered = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(
                    search.isSearchFocused ? Color.accentColor.opacity(0.90) : Color.secondary.opacity(0.85)
                )
                .accessibilityHidden(true)

            SettingsSearchTextField(
                paneIndex: paneIndex,
                text: $search.query,
                isFocused: $search.isSearchFocused,
                focusTrigger: search.focusTrigger
            )
            .frame(height: 20)

            if !search.query.isEmpty {
                Button {
                    haptic(.pass)
                    search.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.secondary.opacity(clearHovered ? 0.95 : 0.65))
                        .frame(width: 18, height: 18)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .settingsCapsuleFocusRing()
                .onHover { over in clearHovered = over }
                .help(Copy.Pref.searchClear)
                .accessibilityLabel(Copy.Pref.searchClear)
            } else if !search.isSearchFocused {
                Text(Copy.Pref.searchHint)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture { search.requestFocus() }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(search.isSearchFocused ? 0.065 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    search.isSearchFocused
                        ? Color.accentColor.opacity(0.65)
                        : Color.primary.opacity(highContrast ? 0.45 : 0.11),
                    lineWidth: search.isSearchFocused ? 1.25 : Tokens.hairline
                )
        )
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Instant, keyboard-navigable results list shown inside the Settings scroll body while searching.
private struct SettingsSearchResultsView: View {
    @ObservedObject private var search = SettingsSearchState.shared
    @State private var hoveredID: String? = nil

    var body: some View {
        let items = search.results
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.45))
                Text(Copy.Pref.searchNoMatch(search.query))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(Copy.Pref.searchEmptyHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(Copy.Pref.searchClear) {
                    haptic(.pass)
                    search.clearSearch()
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text(Copy.Pref.searchResultCount(items.count))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Copy.Pref.searchReturnHint)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 6)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, entry in
                                let isSelected = idx == search.selectedIndex
                                let isHovered = hoveredID == entry.id
                                Button {
                                    search.jump(to: entry)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: entry.paneSymbol)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                            .frame(width: 24, height: 24)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(
                                                        isSelected
                                                            ? Color.accentColor.opacity(0.14)
                                                            : Color.primary.opacity(0.06)
                                                    )
                                            )
                                            .accessibilityHidden(true)

                                        VStack(alignment: .leading, spacing: 1.5) {
                                            Text(entry.title)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(entry.subtitle)
                                                .font(.system(size: 11, weight: .regular))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                        if let keyID = entry.shortcutKeyID {
                                            Text(Copy.cap(Copy.key(keyID)))
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .fill(Color.primary.opacity(0.08))
                                                )
                                        }

                                        Text(
                                            entry.section == entry.paneTitle
                                                ? entry.paneTitle
                                                : "\(entry.paneTitle) \u{00B7} \(entry.section)"
                                        )
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? Color.accentColor.opacity(0.13)
                                                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? Color.accentColor.opacity(0.35) : Color.clear,
                                                lineWidth: 1
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .settingsFocusRing(cornerRadius: 8)
                                .id(entry.id)
                                .onHover { over in
                                    hoveredID = over ? entry.id : (hoveredID == entry.id ? nil : hoveredID)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(
                                    "\(entry.title), in \(entry.paneTitle), \(entry.section). \(entry.subtitle)"
                                )
                                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                    }
                    .onChange(of: search.selectedIndex) { _, newIndex in
                        guard items.indices.contains(newIndex) else { return }
                        proxy.scrollTo(items[newIndex].id, anchor: .center)
                    }
                }
            }
        }
    }
}

private struct SettingsScrollWrap<Content: View>: View {
    let paneIndex: Int
    let content: Content
    @ObservedObject private var search = SettingsSearchState.shared
    @State private var measured: CGFloat = 340
    @State private var screenToken = 0
    private let searchHeaderHeight: CGFloat = 43

    var maxPaneHeight: CGFloat {
        _ = screenToken
        let vis =
            (SettingsWindow.window?.screen ?? (NSApp.delegate as? AppDelegate)?.window?.screen ?? NSScreen.screens.first)?
            .visibleFrame.height ?? 820
        return min(660, max(220, vis - 140))
    }

    private func scrollToHighlighted(using proxy: ScrollViewProxy) {
        guard let target = search.highlightedAnchorID,
            let entry = SettingsSearchIndex.entry(id: search.highlightedID),
            entry.paneIndex == paneIndex
        else { return }
        let token = search.highlightToken
        // Allow section expansion or freshly materialized pane layout to settle before scrolling.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard SettingsSearchState.shared.highlightToken == token else { return }
            if calm {
                proxy.scrollTo(target, anchor: .center)
            } else {
                withAnimation(.easeOut(duration: 0.24)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }

    var body: some View {
        let isSearching = !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let naturalTotal = measured + searchHeaderHeight
        let clamped =
            measured > 0
            ? min(max(naturalTotal, isSearching ? 340 : 0), maxPaneHeight)
            : min(500, maxPaneHeight)
        let scrollBudget = max(160, clamped - searchHeaderHeight)
        VStack(spacing: 0) {
            SettingsSearchHeader(paneIndex: paneIndex)
            Rectangle()
                .fill(Color.primary.opacity(highContrast ? 0.28 : 0.08))
                .frame(height: 1)
            ZStack(alignment: .top) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: measured > scrollBudget + 2) {
                        content
                            .fixedSize(horizontal: false, vertical: true)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(key: SettingsHeightKey.self, value: geo.size.height)
                                })
                    }
                    .onAppear { scrollToHighlighted(using: proxy) }
                    .onChange(of: search.highlightToken) { _, _ in
                        scrollToHighlighted(using: proxy)
                    }
                }
                .opacity(isSearching ? 0 : 1)
                .allowsHitTesting(!isSearching)
                .disabled(isSearching)
                .accessibilityHidden(isSearching)

                if isSearching {
                    SettingsSearchResultsView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 684, height: clamped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            screenToken &+= 1
            Panes.refit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
            if (note.object as? NSWindow) === SettingsWindow.window {
                screenToken &+= 1
                Panes.refit()
            }
        }
        .onPreferenceChange(SettingsHeightKey.self) { h in
            if h > 0, abs(h - measured) > 1 {
                measured = h
                Panes.refit()
            }
        }
    }
}

/// Hosts a Settings pane's SwiftUI controller lazily so `NSTabViewItem.viewController` is never replaced after
/// insertion (which triggers AppKit consistency exceptions on unselected tabs).
final class LazyPaneContainer: NSViewController {
    private let paneTitle: String
    private let paneIndex: Int
    private let builder: () -> AnyView
    private(set) var hosting: NSViewController?

    init(title: String, paneIndex: Int = 0, builder: @escaping () -> AnyView) {
        self.paneTitle = title
        self.paneIndex = paneIndex
        self.builder = builder
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 320))
    }

    func ensureLoaded() {
        guard hosting == nil else { return }
        let h = SettingsWindow.makePaneController(title: paneTitle, paneIndex: paneIndex, builder: builder)
        addChild(h)
        h.view.frame = view.bounds
        h.view.autoresizingMask = [.width, .height]
        view.addSubview(h.view)
        hosting = h
    }
}

/// The window is as tall as the pane's controls; its top edge stays put when you switch panes, as in the system's
/// own settings windows.
final class Panes: NSTabViewController {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            SettingsSearchState.shared.requestFocus()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func tabView(_ t: NSTabView, willSelect item: NSTabViewItem?) {
        if let item, let idx = tabViewItems.firstIndex(of: item) {
            SettingsWindow.materializePane(at: idx, in: self)
        }
        super.tabView(t, willSelect: item)
    }
    override func tabView(_ t: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(t, didSelect: item)
        fit(animate: !calm)
    }
    /// Escape clears active Settings search first; closes Settings only when search is already empty and no sheet or
    /// other text field owns focus.
    override func cancelOperation(_ sender: Any?) {
        if !SettingsSearchState.shared.query.isEmpty {
            SettingsSearchState.shared.clearSearch()
            return
        }
        guard let w = view.window, w.attachedSheet == nil, !(w.firstResponder is NSText) else {
            super.cancelOperation(sender)
            return
        }
        w.performClose(sender)
    }
    /// The pane grew or shrank (a row shows for Dusk only, a note for Desktop): the window follows, after
    /// SwiftUI's layout.
    static func refit() {
        DispatchQueue.main.async { (SettingsWindow.window?.contentViewController as? Panes)?.fit(animate: !calm) }
    }
    func fit(animate: Bool) {
        guard let w = view.window, tabViewItems.indices.contains(selectedTabViewItemIndex),
            let vc = tabViewItems[selectedTabViewItemIndex].viewController
        else { return }
        let v = (vc as? LazyPaneContainer)?.hosting?.view ?? vc.view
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
    func on(_ k: SettingKey) -> Binding<Bool> {
        Binding(
            get: { self.bool(k) },
            set: {
                haptic(.change)
                self.set(k, $0)
            })
    }
    func pick(_ k: SettingKey) -> Binding<String> {
        Binding(
            get: { self.string(k) },
            set: {
                haptic(.change)
                self.set(k, $0)
            })
    }
}

struct AppearancePane: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var s = Settings.shared
    @ObservedObject private var search = SettingsSearchState.shared
    /// Drawn 2x swatches kept across pane visits and released on window close or memory pressure.
    static var cache: [String: NSImage] = [:]
    static var lastCacheKey = ""
    private static var nextDrawGen = 0
    private static var drawGenByTheme: [String: Int] = [:]
    private static var inFlightDraws: Set<String> = []
    @State private var pictures: [String: NSImage] = AppearancePane.cache
    @State private var categoryFilter: ThemeCategory? = nil
    @State private var customEntries: [CustomWallEntry] = CustomWallStore.list()
    @State private var isDropTargeted = false
    @State private var isImporting = false
    @State private var customNotice: (text: String, isWarning: Bool)? = nil
    @State private var lastAngleSnap = -1

    private var customThemes: [Theme] {
        customEntries.reversed().map(Theme.customTheme)
    }

    private var visibleThemes: [Theme] {
        guard let cat = categoryFilter else { return Theme.all + customThemes }
        if cat == .custom { return customThemes }
        return Theme.all.filter { $0.category == cat }
    }

    private var dropSpring: Animation? {
        calm ? nil : .spring(response: 0.22, dampingFraction: 0.90)
    }

    private var reflowSpring: Animation? {
        calm ? nil : .spring(response: 0.24, dampingFraction: 0.92)
    }

    private let swatchColumns = Array(
        repeating: GridItem(.flexible(minimum: 96, maximum: 152), spacing: 10),
        count: 4
    )

    var body: some View {
        let th = s.theme
        let g = s.gradient
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let noRipple = calm || s.gridStyle == .off
        let variantIdx = s.bgVariantIndex
        let lightAngleVal = Double(s.bgLightAngle(for: th))
        let shownThemes = visibleThemes
        let customCount = customEntries.count
        let atCustomCap = customCount >= CustomWallStore.maxCount
        let showingCustomTab = categoryFilter == .custom
        let showsUploadAction = showingCustomTab || categoryFilter == nil
        let variantLabel = Copy.Pref.meshVariant

        Form {
            Section {
                HStack(spacing: 6) {
                    categoryPill(title: Copy.Pref.filterAll, target: nil)
                    ForEach(ThemeCategory.allCases, id: \.self) { cat in
                        categoryPill(title: cat.displayName, target: cat)
                    }
                    Spacer(minLength: 6)
                    if showsUploadAction {
                        Button {
                            openImagePicker()
                        } label: {
                            Label(Copy.Pref.uploadImages, systemImage: "plus")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .controlSize(.small)
                        .disabled(isImporting)
                        .help(atCustomCap ? Copy.Pref.customLimitReached : Copy.Pref.addImageLabel)
                        .accessibilityLabel(atCustomCap ? Copy.Pref.addImageFullLabel : Copy.Pref.addImageLabel)
                    }
                }
                .padding(.top, 2)
                .settingsSearchAnchor("appearance.theme")

                if let hint = search.fallbackHint {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            haptic(.pass)
                            search.clearFallbackHint()
                            Panes.refit()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .settingsFocusRing(cornerRadius: 4)
                        .accessibilityLabel(Copy.Toast.dismiss)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                            .fill(Color.accentColor.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: Tokens.hairline)
                    )
                    .transition(calm ? .identity : .opacity)
                }

                galleryContent(
                    shownThemes: shownThemes,
                    activeName: th.name,
                    showingCustomTab: showingCustomTab,
                    customCount: customCount,
                    atCustomCap: atCustomCap
                )
                .padding(.vertical, 4)
                .padding(isDropTargeted ? 4 : 0)
                .background(
                    RoundedRectangle(cornerRadius: Tokens.Radius.swatch + 6, style: .continuous)
                        .fill(Color.accentColor.opacity(isDropTargeted ? 0.06 : 0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.swatch + 6, style: .continuous)
                        .strokeBorder(
                            Color.accentColor.opacity(isDropTargeted ? 0.85 : 0),
                            style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                        )
                )
                .animation(dropSpring, value: isDropTargeted)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDrop(providers: providers)
                }

                if let notice = activeCustomNotice(showingCustomTab: showingCustomTab, atCustomCap: atCustomCap) {
                    let warnColor = SettingsSemanticColor.warning(colorScheme)
                    HStack(spacing: 6) {
                        Image(systemName: notice.isWarning ? "exclamationmark.circle.fill" : "info.circle.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(notice.isWarning ? warnColor : Color.secondary)
                        Text(notice.text)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if customNotice != nil {
                            Button {
                                haptic(.pass)
                                customNotice = nil
                                Panes.refit()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18, height: 18)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .settingsFocusRing(cornerRadius: 4)
                            .accessibilityLabel(Copy.Toast.dismiss)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                            .fill(
                                notice.isWarning
                                    ? warnColor.opacity(0.10) : Color.primary.opacity(0.05)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                            .strokeBorder(
                                notice.isWarning
                                    ? warnColor.opacity(0.28) : Color.primary.opacity(0.10),
                                lineWidth: Tokens.hairline
                            )
                    )
                    .transition(calm ? .identity : .opacity)
                }

                if th.isDesktop, !s.deskNote.isEmpty {
                    Text(s.deskNote).font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                HStack(spacing: 6) {
                    Text(Copy.Pref.theme)
                    SettingsHelpButton(title: Copy.Pref.theme, body: Copy.Pref.worldHelp)
                    Text("\(th.displayName) \u{00B7} \(th.light ? "Light" : "Dark")")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .frame(maxWidth: 260, alignment: .leading)
                    Spacer()
                    headerCounter(
                        showingCustomTab: showingCustomTab,
                        shownCount: shownThemes.count,
                        customCount: customCount,
                        atCustomCap: atCustomCap
                    )
                }
            }

            if th.hasCustomizations {
                Section(th.supportsParallax ? Copy.Pref.worldTuning : Copy.Pref.customize) {
                    if th.supportsFinish {
                        Picker(selection: s.pick(.finish)) {
                            ForEach(Finish.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                        } label: {
                            SettingsRowLabel(
                                title: Copy.Pref.finish,
                                note: th.isDesktop ? Copy.Pref.finishNote : Copy.Pref.finishOwnNote,
                                helpBody: Copy.Pref.finishHelp
                            )
                        }
                        .choices()
                        .settingsSearchAnchor("appearance.finish")
                        if s.finish != .sharp {
                            percent(Copy.Pref.strength, .glassStrength, note: Copy.Pref.strengthNote)
                            percent(Copy.Pref.tint, .glassTint, note: Copy.Pref.tintNote)
                            if th.isDesktop {
                                SettingsToggleRow(
                                    title: Copy.Pref.seeThrough,
                                    note: Copy.Pref.seeThroughNote,
                                    helpBody: Copy.Pref.seeThroughHelp,
                                    isOn: s.on(.seeThrough)
                                )
                                .settingsSearchAnchor("appearance.seeThrough")
                            } else {
                                LabeledContent {
                                    Button(Copy.Pref.useDesktop) {
                                        haptic(.change)
                                        s.set(.theme, "Desktop")
                                    }
                                    .buttonBorderShape(.capsule)
                                } label: {
                                    SettingsRowLabel(
                                        title: Copy.Pref.seeThrough,
                                        note: Copy.Pref.seeThroughOther,
                                        helpBody: Copy.Pref.seeThroughHelp
                                    )
                                }
                                .settingsSearchAnchor("appearance.seeThrough")
                            }
                        }
                    }
                    if th.isAxial {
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
                        .settingsSearchAnchor("appearance.colours")
                    }
                    if th.supportsColourWells {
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
                        .settingsSearchAnchor("appearance.colours")
                    }
                    if th.isHalftone {
                        Picker(selection: s.pick(.halftoneCell)) {
                            ForEach(Settings.looks["halftoneCell"] ?? [], id: \.self) { Text($0).tag($0) }
                        } label: {
                            Text(Copy.Pref.cell).besideChoices()
                        }
                        .choices()
                        .settingsSearchAnchor("appearance.colours", when: !th.isAxial && !th.supportsColourWells)
                    }
                    if th.supportsVariants {
                        LabeledContent(variantLabel) {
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
                                                active ? Color.chukkiOnAccent : Color.primary.opacity(0.82)
                                            )
                                            .frame(width: 22, height: 22)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.07))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .settingsFocusRing(cornerRadius: 6)
                                    .accessibilityLabel("\(variantLabel) \(idx + 1)")
                                    .accessibilityAddTraits(active ? .isSelected : [])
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
                        .settingsSearchAnchor(
                            "appearance.colours", when: !th.isAxial && !th.supportsColourWells && !th.isHalftone)
                    }
                    if th.supportsParallax {
                        let depthOff = !s.bool(.depth)
                        let disabled = calm || depthOff
                        percent(
                            Copy.Pref.parallax, .bgParallax,
                            note: calm
                                ? Copy.Pref.parallaxCalm
                                : depthOff
                                    ? "Turn on Depth vignette below to enable 3D parallax."
                                    : Copy.Pref.parallaxNote,
                            off: disabled)
                    }
                    if th.supportsLightAngle {
                        LabeledContent {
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
                        } label: {
                            SettingsRowLabel(title: Copy.Pref.lightAngle, note: Copy.Pref.lightAngleNote)
                        }
                    }
                }
            }

            Section(th.supportsGrid ? Copy.Pref.surfaceMotion : Copy.Pref.motionSection) {
                if th.supportsGrid {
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
                        SettingsRowLabel(title: Copy.Pref.grid, helpBody: Copy.Pref.gridHelp)
                            .besideChoices()
                    }
                    .choices()
                    .settingsSearchAnchor("appearance.gridStyle")
                }

                SettingsToggleRow(
                    title: Copy.Pref.motion,
                    note: still ? Copy.Pref.motionSystem : Copy.Pref.motionNote,
                    isOn: Binding(get: { !calm }, set: { s.on(.motion).wrappedValue = $0 }),
                    isDisabled: still
                )
                .settingsSearchAnchor("appearance.motion")

                SettingsToggleRow(
                    title: Copy.Pref.depth,
                    note: calm ? Copy.Pref.depthCalm : Copy.Pref.depthNote,
                    helpBody: Copy.Pref.depthHelp,
                    isOn: calm ? .constant(false) : s.on(.depth),
                    isDisabled: calm
                )
                .settingsSearchAnchor("appearance.depth")

                if th.supportsRipple {
                    SettingsToggleRow(
                        title: Copy.Pref.ripple,
                        note: calm
                            ? Copy.Pref.depthCalm
                            : (s.gridStyle == .off ? Copy.Pref.rippleNone : Copy.Pref.rippleNote),
                        helpBody: Copy.Pref.rippleHelp,
                        isOn: noRipple ? .constant(false) : s.on(.ripple),
                        isDisabled: noRipple
                    )
                    .settingsSearchAnchor("appearance.ripple")
                }
            }
        }
        .onAppear {
            syncCustomWalls(animated: false, drawMissing: false)
            render(nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: CustomWallStore.changed)) { _ in
            syncCustomWalls(animated: true, drawMissing: true)
        }
        .onChange(of: isDropTargeted) { old, targeted in
            if !old && targeted { haptic(.pass) }
        }
        .onChange(of: s.string(.gradient)) { _, _ in render("Dusk") }
        .onChange(of: s.string(Settings.tintKey(th))) { _, _ in render(s.theme.name) }
        .onChange(of: s.string(.halftoneCell)) { _, _ in render("Halftone") }
        .onChange(of: s.string(.gridStyle)) { _, _ in render(s.theme.name) }
        .onChange(of: s.string(.bgVariant)) { _, _ in
            let targets = Theme.all.filter(\.supportsVariants)
            if !targets.isEmpty {
                AppearancePane.lastCacheKey = ""
                AppearancePane.draw(targets) { pictures.merge($0) { $1 } }
            }
        }
        .onChange(of: s.string(.bgLightAngle)) { _, _ in render(s.theme.name) }
        .onChange(of: th.name) { old, _ in
            search.clearFallbackHint()
            render(old)
            Panes.refit()
        }
        .onChange(of: s.deskNote) { _, _ in Panes.refit() }
        .onChange(of: s.finish) { _, _ in
            search.clearFallbackHint()
            Panes.refit()
        }
        .onChange(of: search.fallbackHint) { _, _ in Panes.refit() }
    }

    /// A share in steps of 5, with a tap of the trackpad at each quarter.
    private func percent(_ name: String, _ key: SettingKey, note: String? = nil, off: Bool = false) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { off ? 0 : Double(Int(s.string(key)) ?? 0) },
                        set: {
                            let v = Int($0.rounded())
                            guard String(v) != s.string(key) else { return }
                            if v % 25 == 0 { haptic(.snap) }
                            s.set(key, String(v))
                        }), in: 0...100, step: 5
                )
                .frame(width: 170)
                .accessibilityLabel(name)
                Text("\(off ? "0" : s.string(key))%")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
        } label: {
            Text(name)
            if let note { Text(note) }
        }
        .disabled(off)
    }

    @ViewBuilder
    private func galleryContent(
        shownThemes: [Theme],
        activeName: String,
        showingCustomTab: Bool,
        customCount: Int,
        atCustomCap: Bool
    ) -> some View {
        if showingCustomTab && shownThemes.isEmpty {
            HStack(spacing: 16) {
                AddImageSwatch(
                    count: customCount,
                    isDropTargeted: isDropTargeted,
                    isImporting: isImporting
                ) {
                    openImagePicker()
                }
                .frame(width: Swatch.size.width)

                VStack(alignment: .leading, spacing: 5) {
                    Text(Copy.Pref.customEmptyTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(Copy.Pref.customEmptyBody)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
        } else {
            LazyVGrid(columns: swatchColumns, spacing: 12) {
                if showingCustomTab {
                    AddImageSwatch(
                        count: customCount,
                        isDropTargeted: isDropTargeted,
                        isImporting: isImporting
                    ) {
                        openImagePicker()
                    }
                }
                ForEach(shownThemes, id: \.name) { t in
                    Swatch(
                        theme: t,
                        picture: pictures[t.name],
                        selected: t.name == activeName,
                        onRemove: t.customID.map { id in { removeCustomImage(id: id) } }
                    ) {
                        haptic(.change)
                        s.set(.theme, t.name)
                    }
                    .transition(
                        calm
                            ? .identity
                            : .asymmetric(
                                insertion: .scale(scale: 0.94).combined(with: .opacity),
                                removal: .scale(scale: 0.94).combined(with: .opacity)
                            )
                    )
                }
                if categoryFilter == nil {
                    AddImageSwatch(
                        count: customCount,
                        isDropTargeted: isDropTargeted,
                        isImporting: isImporting
                    ) {
                        openImagePicker()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .animation(reflowSpring, value: customEntries.map(\.id))
        }
    }

    @ViewBuilder
    private func headerCounter(
        showingCustomTab: Bool,
        shownCount: Int,
        customCount: Int,
        atCustomCap: Bool
    ) -> some View {
        if showingCustomTab {
            Text(Copy.Pref.customCount(customCount))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(atCustomCap ? Color.primary : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(
                    Capsule().fill(
                        atCustomCap
                            ? SettingsSemanticColor.warning(colorScheme).opacity(0.18) : Color.primary.opacity(0.08))
                )
                .accessibilityLabel("\(customCount) of \(CustomWallStore.maxCount) custom images")
        } else {
            let total = Theme.all.count + customCount
            Text(categoryFilter == nil ? "\(total)" : "\(shownCount) of \(Theme.all.count)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func activeCustomNotice(showingCustomTab: Bool, atCustomCap: Bool) -> (text: String, isWarning: Bool)? {
        if let customNotice, showingCustomTab || categoryFilter == nil { return customNotice }
        if isImporting { return (Copy.Pref.customImporting, false) }
        if showingCustomTab && atCustomCap { return (Copy.Pref.customLimitReached, false) }
        return nil
    }

    private func openImagePicker() {
        guard !isImporting else { return }
        if !CustomWallStore.canAddMore() {
            haptic(.limit)
            customNotice = (Copy.Pref.customLimitReached, true)
            Panes.refit()
            return
        }
        haptic(.press)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.message = Copy.Pref.customPanelMessage
        panel.prompt = Copy.Pref.customPanelPrompt
        SettingsWindow.presentOpenPanel(panel) { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            importImages(from: panel.urls)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !isImporting else { return false }
        let fileType = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(fileType) }
        guard !matching.isEmpty else { return false }
        isImporting = true
        customNotice = nil
        let group = DispatchGroup()
        let urlLock = NSLock()
        var indexed: [URL?] = Array(repeating: nil, count: matching.count)
        for (idx, provider) in matching.enumerated() {
            group.enter()
            provider.loadItem(forTypeIdentifier: fileType, options: nil) { item, _ in
                defer { group.leave() }
                let resolved: URL?
                if let url = item as? URL {
                    resolved = url
                } else if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let str = item as? String {
                    resolved = URL(string: str)
                } else {
                    resolved = nil
                }
                if let resolved, resolved.isFileURL {
                    urlLock.withLock { indexed[idx] = resolved }
                }
            }
        }
        group.notify(queue: .main) {
            isImporting = false
            let urls = indexed.compactMap { $0 }
            if urls.isEmpty {
                haptic(.limit)
                customNotice = ("No supported image files found in the drop.", true)
                Panes.refit()
            } else {
                importImages(from: urls)
            }
        }
        return true
    }

    private func importImages(from urls: [URL]) {
        guard !isImporting, !urls.isEmpty else { return }
        if !CustomWallStore.canAddMore() {
            haptic(.limit)
            customNotice = (Copy.Pref.customLimitReached, true)
            Panes.refit()
            return
        }
        isImporting = true
        customNotice = nil
        CustomWallStore.add(urls: urls) { added, skippedLimit, failed in
            isImporting = false
            let latest = CustomWallStore.list()
            if customEntries != latest {
                withAnimation(reflowSpring) {
                    customEntries = latest
                }
            }
            if let first = added.first {
                haptic(skippedLimit > 0 || failed > 0 ? .limit : .land)
                let missing = added.map(Theme.customTheme).filter {
                    AppearancePane.cache[$0.name] == nil && !AppearancePane.isDrawing($0.name)
                }
                if !missing.isEmpty {
                    AppearancePane.draw(missing) { made in pictures.merge(made) { $1 } }
                }
                if categoryFilter != nil && categoryFilter != .custom {
                    categoryFilter = .custom
                }
                s.set(.theme, "custom:\(first.id)")
            } else {
                haptic(.limit)
            }
            if let msg = Copy.Pref.customImportNotice(added: added.count, skipped: skippedLimit, failed: failed) {
                customNotice = (msg, true)
            } else if latest.count >= CustomWallStore.maxCount {
                customNotice = (Copy.Pref.customLimitReached, false)
            }
            Panes.refit()
        }
    }

    private func removeCustomImage(id: String) {
        haptic(.change)
        let key = "custom:\(id)"
        AppearancePane.cancelDraw(for: key)
        AppearancePane.cache.removeValue(forKey: key)
        pictures.removeValue(forKey: key)
        _ = s.removeCustomTheme(id: id)
        let latest = CustomWallStore.list()
        withAnimation(reflowSpring) {
            customEntries = latest
        }
        if latest.count < CustomWallStore.maxCount, customNotice?.text == Copy.Pref.customLimitReached {
            customNotice = nil
        }
        Panes.refit()
    }

    private func syncCustomWalls(animated: Bool, drawMissing: Bool = true) {
        let latest = CustomWallStore.list()
        let liveKeys = Set(latest.map { "custom:\($0.id)" })
        for k in AppearancePane.cache.keys where k.hasPrefix("custom:") && !liveKeys.contains(k) {
            AppearancePane.cancelDraw(for: k)
            AppearancePane.cache.removeValue(forKey: k)
        }
        for k in pictures.keys where k.hasPrefix("custom:") && !liveKeys.contains(k) {
            AppearancePane.cancelDraw(for: k)
            pictures.removeValue(forKey: k)
        }
        AppearancePane.cancelStaleCustomDraws(keeping: liveKeys)
        if customEntries != latest {
            withAnimation(animated ? reflowSpring : nil) {
                customEntries = latest
            }
        }
        s.reconcileDeletedCustomTheme()
        if drawMissing {
            let missing = latest.map(Theme.customTheme).filter {
                AppearancePane.cache[$0.name] == nil && !AppearancePane.isDrawing($0.name)
            }
            if !missing.isEmpty {
                AppearancePane.draw(missing) { made in pictures.merge(made) { $1 } }
            }
        }
        if animated { Panes.refit() }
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
                .foregroundStyle(active ? Color.chukkiOnAccent : Color.primary.opacity(0.82))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    Capsule().fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
        .settingsCapsuleFocusRing()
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
        inFlightDraws.removeAll()
    }
    static func cancelDraw(for key: String) {
        drawGenByTheme.removeValue(forKey: key)
        inFlightDraws.remove(key)
    }
    static func cancelStaleCustomDraws(keeping liveKeys: Set<String>) {
        for key in drawGenByTheme.keys where key.hasPrefix("custom:") && !liveKeys.contains(key) {
            drawGenByTheme.removeValue(forKey: key)
            inFlightDraws.remove(key)
        }
    }
    static func isDrawing(_ key: String) -> Bool {
        inFlightDraws.contains(key)
    }
    /// Each theme's real background in small, drawn off the main thread (Desktop reads its kept copy; custom
    /// images decode their pre-baked 304x202 thumbnails without ever loading 4K plates on Settings open).
    func render(_ only: String?) {
        let allThemes = Theme.all + customEntries.map(Theme.customTheme)
        let customSig = customEntries.map(\.id).joined(separator: ",")
        let key =
            "\(s.string(.gradient))|\(s.string(.halftoneCell))|\(s.string(.gridStyle))|\(s.theme.name)|\(s.string(.bgVariant))|\(s.string(.bgLightAngle))|\(s.string(Settings.tintKey(s.theme)))|\(customSig)"
        if only == nil, AppearancePane.lastCacheKey == key,
            allThemes.allSatisfy({ AppearancePane.cache[$0.name] != nil })
        {
            pictures = AppearancePane.cache
            return
        }
        if only == nil {
            AppearancePane.lastCacheKey = key
        } else {
            AppearancePane.lastCacheKey = ""
        }
        AppearancePane.draw(allThemes.filter { only == nil || $0.name == only }) { pictures.merge($0) { $1 } }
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
            nextDrawGen &+= 1
            let next = nextDrawGen
            drawGenByTheme[t.name] = next
            inFlightDraws.insert(t.name)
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
                for (name, gen) in expected where drawGenByTheme[name] == gen {
                    inFlightDraws.remove(name)
                }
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

/// Immediate pointer-down tactile press scale for 152x101 swatch cards; instant under Reduce Motion.
private struct SwatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !calm ? 0.97 : 1.0)
            .animation(calm ? nil : .easeOut(duration: Tokens.press), value: configuration.isPressed)
    }
}

/// Attaches the VoiceOver "Remove Image" custom action exclusively to user-imported custom swatches.
private struct OptionalRemoveAction: ViewModifier {
    let action: (() -> Void)?
    @ViewBuilder
    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(named: Copy.Pref.removeImage, action)
        } else {
            content
        }
    }
}

/// Refined dashed-hairline 152x101 card matching `Swatch` geometry for uploading or dropping custom wallpapers.
private struct AddImageSwatch: View {
    let count: Int
    let isDropTargeted: Bool
    let isImporting: Bool
    let action: () -> Void
    @FocusState private var focused: Bool
    @State private var over = false

    private var atLimit: Bool { count >= CustomWallStore.maxCount }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.swatch, style: .continuous)
        let outer = RoundedRectangle(cornerRadius: Tokens.Radius.swatch + 3, style: .continuous)
        let ringColor: Color =
            focused && NSApp.isFullKeyboardAccessEnabled
            ? Color.primary.opacity(0.75)
            : isDropTargeted ? Color.accentColor : Color.primary.opacity(over && !atLimit ? 0.25 : 0)
        let strokeColor: Color =
            isDropTargeted
            ? Color.accentColor.opacity(0.95)
            : atLimit
                ? Color.primary.opacity(0.14)
                : Color.primary.opacity(over ? 0.36 : (highContrast ? 0.45 : 0.22))

        Button(action: {
            focused = true
            action()
        }) {
            VStack(spacing: 5) {
                ZStack {
                    shape
                        .fill(
                            isDropTargeted
                                ? Color.accentColor.opacity(0.14)
                                : Color.primary.opacity(atLimit ? 0.025 : (over ? 0.065 : 0.035))
                        )
                    shape
                        .strokeBorder(
                            strokeColor,
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1.0, dash: [5, 4])
                        )
                    if isImporting {
                        VStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text(Copy.Pref.customImporting)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    } else if isDropTargeted {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                            Text(Copy.Pref.dropImagesHint)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    } else if atLimit {
                        VStack(spacing: 4) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(Copy.Pref.customCount(count))
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Circle()
                            .fill(Color.primary.opacity(over ? 0.11 : 0.07))
                            .frame(width: 28, height: 28)
                            .overlay(
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.primary.opacity(over ? 0.90 : 0.72))
                            )
                    }
                }
                .aspectRatio(1.5, contentMode: .fit)
                .frame(maxWidth: Swatch.size.width)
                .clipShape(shape)
                .padding(3)
                .overlay(outer.strokeBorder(ringColor, lineWidth: 2))
                .scaleEffect(isDropTargeted && !calm ? 1.02 : 1.0)
                .animation(calm ? nil : .spring(response: 0.22, dampingFraction: 0.90), value: isDropTargeted)

                Text(atLimit ? Copy.Pref.customCount(count) : Copy.Pref.addImage)
                    .font(.system(size: Tokens.caption.size, weight: .medium).monospacedDigit())
                    .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SwatchButtonStyle())
        .disabled(isImporting)
        .focusEffectDisabled()
        .onHover { o in
            withAnimation(calm ? nil : .easeOut(duration: o ? Tokens.hoverIn : Tokens.hoverOut)) { over = o }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in over = false }
        .focused($focused)
        .help(atLimit ? Copy.Pref.customLimitReached : Copy.Pref.dropImagesHint)
        .accessibilityLabel(atLimit ? Copy.Pref.addImageFullLabel : Copy.Pref.addImageLabel)
        .accessibilityHint(atLimit ? Copy.Pref.customLimitReached : Copy.Pref.dropImagesHint)
    }
}

/// One theme: its picture (Backgrounds.swatch), its name. Selected: a 2 point accent ring 3 points out. Focused by
/// the keyboard: the same ring in the text's colour, in place of the system's square focus ring, so there is one
/// shape for "this one". Custom swatches add a hover- and focus-revealed translucent remove button plus context menu
/// and VoiceOver remove action.
struct Swatch: View {
    static let size = CGSize(width: 152, height: 101)
    let theme: Theme
    let picture: NSImage?
    let selected: Bool
    var onRemove: (() -> Void)? = nil
    let pick: () -> Void
    @FocusState private var focused: Bool
    @FocusState private var removeFocused: Bool
    @State private var over = false
    @State private var removeOver = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.swatch, style: .continuous)
        let showRemove = onRemove != nil && (over || removeOver || removeFocused)

        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Button(action: {
                    focused = true
                    pick()
                }) {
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
                            lineWidth: 2)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(SwatchButtonStyle())
                .focusEffectDisabled()
                .focused($focused)
                .accessibilityLabel(
                    theme.isCustom
                        ? Copy.Pref.customThemeLabel(theme.displayName) : Copy.Pref.themeLabel(theme.displayName)
                )
                .accessibilityAddTraits(selected ? .isSelected : [])
                .modifier(OptionalRemoveAction(action: onRemove))

                if let onRemove {
                    Button(action: onRemove) {
                        ZStack {
                            Circle()
                                .fill(
                                    solidMaterials || highContrast
                                        ? Color.black.opacity(0.88)
                                        : Color.black.opacity(removeOver ? 0.78 : 0.64)
                                )
                                .overlay(
                                    Circle().strokeBorder(
                                        Color.white.opacity(
                                            removeFocused && NSApp.isFullKeyboardAccessEnabled
                                                ? 0.95 : (highContrast ? 0.65 : 0.28)),
                                        lineWidth: removeFocused && NSApp.isFullKeyboardAccessEnabled ? 1.5 : 0.75
                                    )
                                )
                                .frame(width: 20, height: 20)
                                .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .focused($removeFocused)
                    .opacity(showRemove ? 1 : 0)
                    .allowsHitTesting(showRemove)
                    .scaleEffect(showRemove || calm ? 1.0 : 0.92)
                    .animation(calm ? nil : .easeOut(duration: showRemove ? 0.14 : 0.10), value: showRemove)
                    .padding(.top, 6)
                    .padding(.trailing, 6)
                    .onHover { o in removeOver = o }
                    .help(Copy.Pref.removeImage)
                    .accessibilityLabel(Copy.Pref.customRemoveLabel(theme.displayName))
                }
            }

            Text(theme.displayName)
                .font(.system(size: Tokens.caption.size, weight: .medium))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .onHover { o in
            withAnimation(calm ? nil : .easeOut(duration: o ? Tokens.hoverIn : Tokens.hoverOut)) { over = o }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            over = false
            removeOver = false
        }
        .contextMenu {
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Label(Copy.Pref.removeImage, systemImage: "trash")
                }
            }
        }
    }
}

/// Canvas: installed browsers, workspace snapping and chrome placement, Switcher and new-window defaults, Smart Rules,
/// and live Performance & Memory Budget.
struct CanvasPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var s = Settings.shared
    @ObservedObject var bridge = ExtensionBridge.shared
    @ObservedObject var rules = SmartRulesStore.shared
    @ObservedObject private var search = SettingsSearchState.shared
    @State private var profiles: [String] = []
    @State private var bridgeNote = ""
    @State private var bridgeNoteIsError = false
    @State private var bridgeExtID = ""
    @State private var copiedChromeURL = false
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
                    .settingsSearchAnchor("canvas.browsers")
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
                SettingsToggleRow(
                    title: Copy.Pref.snap,
                    helpBody: Copy.Pref.snapHelp,
                    isOn: s.on(.snapGrid)
                )
                .settingsSearchAnchor("canvas.snapGrid")
                SettingsToggleRow(
                    title: Copy.Pref.guides,
                    helpBody: Copy.Pref.guidesHelp,
                    isOn: s.on(.guides)
                )
                .settingsSearchAnchor("canvas.guides")
                SettingsToggleRow(
                    title: Copy.Pref.clickFocus,
                    note: Copy.Pref.clickFocusNote,
                    helpBody: Copy.Pref.clickFocusHelp,
                    isOn: s.on(.clickFocus)
                )
                .settingsSearchAnchor("canvas.clickFocus")
                Picker(selection: s.pick(.focusBackdrop)) {
                    ForEach(Settings.focusBackdrops.indices, id: \.self) {
                        Text(Copy.Pref.focusBackdrops[$0]).tag(Settings.focusBackdrops[$0])
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.focusBackdrop,
                        note: Copy.Pref.focusBackdropNote,
                        helpBody: Copy.Pref.focusBackdropHelp
                    )
                }
                .choices()
                .settingsSearchAnchor("canvas.focusBackdrop")

                Picker(selection: s.pick(.toolbarPlace)) {
                    ForEach(Settings.toolbarPlaces.indices, id: \.self) {
                        Text(Copy.Pref.toolbarPlaces[$0]).tag(Settings.toolbarPlaces[$0])
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.toolbarPlace,
                        note: Copy.Pref.toolbarPlaceNote,
                        helpBody: Copy.Pref.toolbarPlaceHelp
                    )
                }
                .choices()
                .settingsSearchAnchor("canvas.toolbarPlace")

                Picker(selection: s.pick(.lastLayout)) {
                    ForEach([Layout.fill, .grid, .profile, .around, .recent], id: \.rawValue) { layout in
                        Text(layout.title).tag(layout.rawValue)
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.arrangeStyle,
                        note: Copy.Pref.arrangeStyleNote,
                        helpBody: Copy.Pref.arrangeStyleHelp
                    )
                }
                .settingsSearchAnchor("canvas.lastLayout")

                SettingsToggleRow(
                    title: Copy.Pref.showMap,
                    helpBody: Copy.Pref.showMapHelp,
                    isOn: s.on(.showMap)
                )
                .settingsSearchAnchor("canvas.showMap")
                if s.bool(.showMap) {
                    SettingsToggleRow(
                        title: Copy.Pref.mapOpen,
                        note: Copy.Pref.mapNote,
                        isOn: s.on(.mapOpen)
                    )
                }
                SettingsToggleRow(
                    title: Copy.Pref.clock,
                    helpBody: Copy.Pref.clockHelp,
                    isOn: s.on(.clock)
                )
                .settingsSearchAnchor("canvas.clock")
                SettingsToggleRow(
                    title: Copy.Pref.video,
                    note: Copy.Pref.videoNote,
                    helpBody: Copy.Pref.videoHelp,
                    isOn: s.on(.miniVideo)
                )
                .settingsSearchAnchor("canvas.miniVideo")
                SettingsToggleRow(
                    title: Copy.Pref.autoRescueDRM,
                    note: Copy.Pref.autoRescueDRMNote,
                    helpBody: Copy.Pref.autoRescueDRMHelp,
                    isOn: s.on(.autoRescueDRM)
                )
                .settingsSearchAnchor("canvas.autoRescueDRM")
            }

            Section(Copy.Pref.newWindows) {
                SettingsToggleRow(
                    title: Copy.Pref.switcherTabs,
                    note: Copy.Pref.switcherTabsNote,
                    helpBody: Copy.Pref.switcherTabsHelp,
                    isOn: s.on(.switcherTabs)
                )
                .settingsSearchAnchor("canvas.switcherTabs")

                Picker(selection: s.pick(.switcherScope)) {
                    ForEach(Settings.switcherScopes.indices, id: \.self) {
                        Text(Copy.Pref.switcherScopes[$0]).tag(Settings.switcherScopes[$0])
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.switcherScope,
                        note: Copy.Pref.switcherScopeNote,
                        helpBody: Copy.Pref.switcherScopeHelp
                    )
                }
                .choices()
                .settingsSearchAnchor("canvas.switcherScope")

                Picker(selection: s.pick(.newWindowProfile)) {
                    Text(Copy.Pref.askEachTime).tag("")
                    ForEach(profiles + (chosen.isEmpty || profiles.contains(chosen) ? [] : [chosen]), id: \.self) {
                        Text($0).tag($0)
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.newWith,
                        note: profiles.isEmpty
                            ? "Google Chrome only. Open Chrome to pick a default profile, or ask each time."
                            : Copy.Pref.newWithNote
                    )
                }
                .settingsSearchAnchor("canvas.newWindowProfile")

                SettingsToggleRow(
                    title: Copy.Pref.confirmCloseMultiTab,
                    note: Copy.Pref.confirmCloseMultiTabNote,
                    helpBody: Copy.Pref.confirmCloseMultiTabHelp,
                    isOn: s.on(.confirmCloseMultiTab)
                )
                .settingsSearchAnchor("canvas.confirmCloseMultiTab")

                SettingsExpandRow(
                    title: Copy.Pref.extBridge,
                    isExpanded: $showBridge
                ) {
                    HStack(spacing: 5) {
                        if bridge.isConnected {
                            Circle().fill(Color.green.opacity(0.85)).frame(width: 6, height: 6)
                        }
                        Text(
                            bridge.isConnected
                                ? "Connected" : (s.bool(.extensionBridge) ? "Waiting" : "Off")
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }
                if showBridge {
                    let statusText =
                        (!bridge.lastStatus.isEmpty && bridge.lastStatus != "Off") ? bridge.lastStatus : ""
                    SettingsToggleRow(
                        title: Copy.Pref.extBridgeToggle,
                        note: statusText.isEmpty
                            ? Copy.Pref.extBridgeNote
                            : "\(statusText) \u{00B7} \(Copy.Pref.extBridgeNote)",
                        helpBody: Copy.Pref.extBridgeHelp,
                        isOn: s.on(.extensionBridge)
                    )
                    .settingsSearchAnchor("canvas.extensionBridge")
                    if s.bool(.extensionBridge) {
                        extensionBridgeSteps()
                            .transition(calm ? .identity : .opacity)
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
                .settingsSearchAnchor("canvas.smartRules")
                if showSmartRules {
                    HStack(alignment: .center, spacing: 6) {
                        Text(Copy.Pref.smartRulesNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        SettingsHelpButton(title: Copy.Pref.smartRules, body: Copy.Pref.smartRulesHelp)
                    }
                    SettingsToggleRow(title: Copy.Pref.autoStackMedia, isOn: s.on(.autoStackMedia))
                    SettingsToggleRow(title: Copy.Pref.autoStackDomain, isOn: s.on(.autoStackDomain))
                    SettingsToggleRow(title: Copy.Pref.autoColorProfile, isOn: s.on(.autoColorProfile))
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
                            .settingsFocusRing(cornerRadius: 4)
                            .accessibilityLabel("Delete rule \(rule.pattern)")
                        }
                    }
                    HStack(spacing: 8) {
                        Picker("", selection: $newRuleKind) {
                            ForEach(RuleMatchKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().frame(width: 96)
                        TextField("", text: $newRulePattern, prompt: Text(rulePrompt(for: newRuleKind)))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Smart rule pattern for \(newRuleKind.rawValue)")
                            .onSubmit { addSmartRule() }
                        Button("Add") { addSmartRule() }
                            .disabled(newRulePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                            .fill(
                                memoryMB < 185
                                    ? SettingsSemanticColor.success(colorScheme)
                                    : SettingsSemanticColor.warning(colorScheme)
                            )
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
                    let liveCount = Int(s.string(.liveWindows)) ?? 2
                    Picker(selection: s.pick(.liveWindows)) {
                        ForEach(Settings.lives, id: \.self) { Text($0).tag($0) }
                    } label: {
                        SettingsRowLabel(
                            title: Copy.Pref.live,
                            note: "\(Copy.Pref.liveNote) Current: ~\(liveCount * 240) MB.",
                            helpBody: Copy.Pref.liveHelp
                        )
                    }
                    .choices()
                    .settingsSearchAnchor("canvas.liveWindows")

                    Picker(selection: s.pick(.saverEvery)) {
                        ForEach(Settings.everies.indices, id: \.self) {
                            Text(Copy.Pref.everies[$0]).tag(Settings.everies[$0])
                        }
                    } label: {
                        SettingsRowLabel(
                            title: Copy.Pref.every,
                            note: Copy.Pref.everyNote,
                            helpBody: Copy.Pref.everyHelp
                        )
                    }
                    .settingsSearchAnchor("canvas.saverEvery")

                    Picker(selection: s.pick(.batterySaver)) {
                        ForEach(Settings.batterySaverModes.indices, id: \.self) {
                            Text(Copy.Pref.saverModes[$0]).tag(Settings.batterySaverModes[$0])
                        }
                    } label: {
                        SettingsRowLabel(
                            title: Copy.Pref.saver,
                            note: Copy.Pref.saverNote,
                            helpBody: Copy.Pref.saverHelp
                        )
                    }
                    .choices()
                    .settingsSearchAnchor("canvas.batterySaver")
                }
            }
        }
        .onAppear {
            applyRequestedExpand()
            refreshStats()
        }
        .onChange(of: search.highlightToken) { _, _ in applyRequestedExpand() }
        .onChange(of: s.bool(.extensionBridge)) { _, _ in Panes.refit() }
        .onChange(of: s.bool(.showMap)) { _, _ in Panes.refit() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            guard let w = n.object as? NSWindow, w === SettingsWindow.window else { return }
            refreshStats()
        }
    }

    private func applyRequestedExpand() {
        guard let section = search.requestedExpandSection else { return }
        switch section {
        case "bridge":
            if !showBridge { showBridge = true }
        case "smartRules":
            if !showSmartRules { showSmartRules = true }
        case "performance":
            if !showPerformance {
                showPerformance = true
                memoryMB = footprintMB()
            }
        default:
            break
        }
        let token = search.highlightToken
        DispatchQueue.main.async {
            if self.search.highlightToken == token {
                self.search.requestedExpandSection = nil
            }
        }
        Panes.refit()
    }

    private func addSmartRule() {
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

    private func rulePrompt(for kind: RuleMatchKind) -> String {
        switch kind {
        case .domain: return "github.com or figma.com"
        case .app: return "Google Chrome or Safari"
        case .profile: return "Work or Personal"
        case .titleContains: return "Pull Request or Docs"
        }
    }

    @ViewBuilder
    private func extensionBridgeSteps() -> some View {
        let validation = ExtensionIDValidation.check(bridgeExtID)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                stepBadge(1)
                Text(Copy.Pref.extBridgeStep1)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Button(Copy.Pref.extReveal) {
                    haptic(.press)
                    let url = ExtensionBridge.prepareExtensionFolder()
                    ExtensionBridge.revealInFinder(url, select: true)
                }
                .controlSize(.small)
            }

            HStack(alignment: .top, spacing: 8) {
                stepBadge(2)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(Copy.Pref.extBridgeStep2Pre)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                        Button {
                            haptic(.pass)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("chrome://extensions", forType: .string)
                            copiedChromeURL = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedChromeURL = false }
                        } label: {
                            HStack(spacing: 3) {
                                Text("chrome://extensions")
                                    .font(.system(size: 11, design: .monospaced))
                                Image(systemName: copiedChromeURL ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                        }
                        .buttonStyle(.plain)
                        .settingsFocusRing(cornerRadius: 4)
                        .help("Copy chrome://extensions")
                        .accessibilityLabel("Copy chrome://extensions")
                        Text(Copy.Pref.extBridgeStep2Post)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary)
                    }
                    Text(Copy.Pref.extBridgeStep2Sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    stepBadge(3)
                    Text(Copy.Pref.extBridgeStep3)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    TextField("", text: $bridgeExtID, prompt: Text("32-character Extension ID (a to p)"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(maxWidth: 300)
                        .accessibilityLabel("Chrome extension ID")
                        .onSubmit {
                            installBridgeManifest(for: ExtensionIDValidation.check(bridgeExtID))
                        }
                        .onChange(of: bridgeExtID) { _, _ in
                            if !bridgeNote.isEmpty {
                                bridgeNote = ""
                                bridgeNoteIsError = false
                            }
                        }
                    Button(Copy.Pref.extInstall) {
                        installBridgeManifest(for: validation)
                    }
                    .controlSize(.small)
                }
                .padding(.leading, 26)

                if !bridgeNote.isEmpty {
                    bridgeFeedbackLine(
                        text: bridgeNote,
                        symbol: bridgeNoteIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        isError: bridgeNoteIsError
                    )
                    .padding(.leading, 26)
                } else {
                    switch validation {
                    case .empty:
                        EmptyView()
                    case .valid:
                        bridgeFeedbackLine(
                            text: "Valid 32-character ID format. Ready to install.",
                            symbol: "checkmark.circle",
                            isError: false
                        )
                        .padding(.leading, 26)
                    case .invalid(let reason):
                        bridgeFeedbackLine(
                            text: reason,
                            symbol: "exclamationmark.circle",
                            isError: true
                        )
                        .padding(.leading, 26)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: Tokens.hairline)
        )
    }

    private func stepBadge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.primary.opacity(0.09)))
            .accessibilityHidden(true)
    }

    private func bridgeFeedbackLine(text: String, symbol: String, isError: Bool) -> some View {
        let tint = isError ? SettingsSemanticColor.warning(colorScheme) : SettingsSemanticColor.success(colorScheme)
        return HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(isError ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func installBridgeManifest(for validation: ExtensionIDValidation.Status) {
        haptic(.press)
        switch validation {
        case .empty:
            bridgeNote = "Paste your 32-character Extension ID from chrome://extensions first."
            bridgeNoteIsError = true
            haptic(.limit)
        case .invalid(let reason):
            bridgeNote = reason
            bridgeNoteIsError = true
            haptic(.limit)
        case .valid(let id):
            let origin = "chrome-extension://\(id)/"
            switch ExtensionBridge.installNativeHostManifest(allowedOrigins: [origin]) {
            case .success:
                bridgeNote = Copy.Pref.extInstalled
                bridgeNoteIsError = false
                haptic(.land)
            case .failure(let err):
                bridgeNote = err.localizedDescription
                bridgeNoteIsError = true
                haptic(.limit)
            }
        }
        Panes.refit()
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
        .settingsFocusRing(cornerRadius: 6)
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
    }
}

/// Tactile 2-column installed-browser selector with live app icons, running badges, and mini switches.
private struct BrowserSelectorSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var s: Settings
    @Binding var limitNote: Bool
    // filled by onAppear: an initial value here is worked out at each redraw
    @State private var installed: [BrowserDescriptor] = []

    var body: some View {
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
                .foregroundStyle(
                    limitNote ? AnyShapeStyle(SettingsSemanticColor.warning(colorScheme)) : AnyShapeStyle(.secondary))
        }
        .padding(.vertical, 2)
        .onAppear {
            installed = BrowserRegistry.shared.allInstalledBrowsers()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) {
            _ in
            installed = BrowserRegistry.shared.allInstalledBrowsers()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
        ) { _ in
            installed = BrowserRegistry.shared.allInstalledBrowsers()
        }
    }
}

private var browserIconCache: [String: NSImage] = [:]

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

    private func cachedIcon() -> NSImage {
        if let hit = browserIconCache[browser.bundleID] { return hit }
        let img = NSWorkspace.shared.icon(forFile: browser.url.path)
        browserIconCache[browser.bundleID] = img
        return img
    }

    var body: some View {
        let icon = cachedIcon()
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
            withAnimation(calm ? nil : .easeOut(duration: over ? Tokens.hoverIn : Tokens.hoverOut)) { hovering = over }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow) === SettingsWindow.window { hovering = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hovering = false
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(browser.fullName), \(isOn ? "enabled" : "disabled")")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

struct ShortcutsPane: View {
    @ObservedObject var s = Settings.shared
    var body: some View {
        let voOn = isVoiceOverEnabledCached()
        Form {
            Section {
                LabeledContent {
                    Picker(
                        "",
                        selection: Binding(
                            get: { s.effectiveWithCommand ? Settings.mods[1] : s.string(.hotKeyMods) },
                            set: {
                                guard !voOn else { return }
                                haptic(.change)
                                s.set(.hotKeyMods, $0)
                            }
                        )
                    ) {
                        ForEach(Settings.mods.indices, id: \.self) {
                            Text(Copy.Pref.mods[$0]).tag(Settings.mods[$0])
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.radioGroup)
                    .disabled(voOn)
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.keysUse,
                        note: voOn
                            ? "VoiceOver is on and reserves Control-Option. Chukki uses Control-Option-Command automatically."
                            : Copy.Pref.keysUseNote,
                        helpBody: Copy.Pref.keysUseHelp
                    )
                }
                .settingsSearchAnchor("shortcuts.hotKeyMods")
            }
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    ShortcutList(columns: 2, columnSpacing: 22, compact: true)
                    Divider().opacity(0.6)
                    QuickShortcutList(columns: 2, compact: true)
                }
                .padding(.vertical, 6)
                .settingsSearchAnchor("shortcuts.list")
            } header: {
                HStack(spacing: 8) {
                    Text("All shortcuts and gestures")
                    Spacer()
                    Text("Press \(Copy.cap(Copy.key("shortcuts"))) anytime")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct GeneralPane: View {
    @Environment(\.colorScheme) private var colorScheme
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
            Section(Copy.Pref.startup) {
                SettingsToggleRow(
                    title: Copy.Pref.login,
                    note: Copy.Pref.loginNote,
                    helpBody: Copy.Pref.loginHelp,
                    isOn: s.on(.openAtLogin)
                )
                .settingsSearchAnchor("general.openAtLogin")
                if !s.loginError.isEmpty {
                    Text(s.loginError).font(.callout).foregroundStyle(SettingsSemanticColor.danger(colorScheme))
                }
                SettingsToggleRow(
                    title: Copy.Pref.fullScreen,
                    note: Copy.Pref.fullScreenNote,
                    helpBody: Copy.Pref.fullScreenHelp,
                    isOn: s.on(.fullScreen)
                )
                .settingsSearchAnchor("general.fullScreen")
            }

            CanvasAppsSection()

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
                    SettingsRowLabel(
                        title: Copy.Pref.haptics,
                        note: Copy.Pref.hapticsNote,
                        helpBody: Copy.Pref.hapticsHelp
                    )
                }
                .choices()
                .settingsSearchAnchor("general.haptics")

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
                    SettingsRowLabel(
                        title: Copy.Pref.soundFX,
                        note: Copy.Pref.soundFXNote,
                        helpBody: Copy.Pref.soundFXHelp
                    )
                }
                .choices()
                .settingsSearchAnchor("general.soundFX")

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
                .settingsSearchAnchor("general.soundVolume")

                LabeledContent {
                    HStack(spacing: 6) {
                        FeelTestButton(label: "Tap", symbol: "hand.tap", feel: .press)
                        FeelTestButton(label: "Snap", symbol: "scope", feel: .snap)
                        FeelTestButton(label: "Glide", symbol: "wind", feel: .change)
                        FeelTestButton(
                            label: "Limit", symbol: "arrow.left.and.line.vertical.and.arrow.right", feel: .limit)
                        FeelTestButton(label: "Dock", symbol: "square.stack.3d.down.right", feel: .land)
                    }
                    .disabled(allFeedbackOff)
                    .opacity(allFeedbackOff ? 0.45 : 1)
                } label: {
                    SettingsRowLabel(
                        title: Copy.Pref.testFeedback,
                        note: allFeedbackOff ? "Turn on trackpad haptics or sound effects above to preview." : nil
                    )
                }
            }

            Section(Copy.Capture.sectionTitle) {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(CaptureStorage.displayName(for: s.string(.captureFolder)))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 180, alignment: .trailing)
                        Button(Copy.Capture.choose) {
                            haptic(.press)
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.prompt = Copy.Capture.choosePrompt
                            panel.title = Copy.Capture.choosePanelTitle
                            SettingsWindow.presentOpenPanel(panel) { response in
                                guard response == .OK, let url = panel.url else { return }
                                s.set(.captureFolder, url.path)
                            }
                        }
                        .controlSize(.small)
                        if !s.string(.captureFolder).isEmpty {
                            Button(Copy.Capture.resetFolder) {
                                haptic(.pass)
                                s.set(.captureFolder, "")
                            }
                            .controlSize(.small)
                        }
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Capture.saveLocation,
                        note: Copy.Capture.saveLocationNote,
                        helpBody: Copy.Capture.saveLocationHelp
                    )
                }
                .settingsSearchAnchor("general.captureFolder")

                SettingsToggleRow(
                    title: Copy.Capture.copyClipboard,
                    note: Copy.Capture.copyClipboardNote,
                    helpBody: Copy.Capture.copyClipboardHelp,
                    isOn: s.on(.captureCopyClipboard)
                )
                .settingsSearchAnchor("general.captureCopyClipboard")

                Picker(selection: s.pick(.captureVideoFPS)) {
                    ForEach(Settings.captureFPSOptions.indices, id: \.self) {
                        Text(Copy.Capture.fpsOptions[$0]).tag(Settings.captureFPSOptions[$0])
                    }
                } label: {
                    SettingsRowLabel(
                        title: Copy.Capture.quality,
                        note: Copy.Capture.qualityNote,
                        helpBody: Copy.Capture.qualityHelp
                    )
                }
                .choices()
                .settingsSearchAnchor("general.captureVideoFPS")

                SettingsToggleRow(
                    title: Copy.Capture.includePointer,
                    note: Copy.Capture.includePointerNote,
                    helpBody: Copy.Capture.includePointerHelp,
                    isOn: s.on(.captureIncludePointer)
                )
                .settingsSearchAnchor("general.captureIncludePointer")
            }

            Section(Copy.Pref.about) {
                UpdateRow()
                SettingsToggleRow(
                    title: Copy.Update.daily,
                    note: Copy.Update.dailyNote,
                    isOn: s.on(.updates)
                )
                .settingsSearchAnchor("general.updates")
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Button {
                            haptic(.change)
                            SettingsWindow.window?.close()
                            let del = NSApp.delegate as? AppDelegate
                            del?.back()
                            del?.canvas?.openOnboarding()
                        } label: {
                            Label(Copy.Pref.replayTour, systemImage: "sparkles.rectangle.stack")
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .settingsSearchAnchor("general.tour")
                        Button(Copy.Pref.checkPermissions) {
                            haptic(.press)
                            (NSApp.delegate as? AppDelegate)?.checkPermissions()
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .settingsSearchAnchor("general.permissions")
                    }
                    GridRow {
                        Button {
                            haptic(.press)
                            SettingsWindow.window?.close()
                            (NSApp.delegate as? AppDelegate)?.canvas?.openBrowserPicker()
                        } label: {
                            Label(Copy.BrowserPicker.title, systemImage: "globe")
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        Button {
                            haptic(.press)
                            SettingsWindow.window?.close()
                            (NSApp.delegate as? AppDelegate)?.reportIssue()
                        } label: {
                            Label(Copy.Issue.buttonTitle, systemImage: "ladybug")
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .settingsSearchAnchor("general.reportIssue")
                    }
                }
            }

            Section(Copy.Pref.debug) {  // Perf.swift
                SettingsToggleRow(
                    title: Copy.Pref.debugMode,
                    note: Copy.Pref.debugNote,
                    helpBody: Copy.Pref.debugHelp,
                    isOn: s.on(.debugMode)
                )
                .settingsSearchAnchor("general.debugMode")
                if s.bool(.debugMode) {
                    Button(Copy.Pref.debugShow) {
                        haptic(.press)
                        ExtensionBridge.revealInFinder(Perf.shared.dir, select: false)
                    }
                }
            }
        }
        .onChange(of: s.bool(.debugMode)) { _, _ in Panes.refit() }
        .onAppear { s.readLogin() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            s.readLogin()
        }
    }
}

struct CanvasAppsSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var s = Settings.shared
    @State private var items: [CompanionAppItem] = []
    @State private var hoveredID: String?
    @State private var addError: String = ""

    private var hasOptedIn: Bool {
        !CompanionAppStore.shared.optedInList.isEmpty
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 6) {
                    Text(Copy.Companion.sectionNote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    SettingsHelpButton(title: Copy.Companion.sectionTitle, body: Copy.Companion.sectionHelp)
                }

                if !hasOptedIn {
                    Text(items.isEmpty ? Copy.Companion.emptyStateNoCatalog : Copy.Companion.emptyState)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                                .strokeBorder(
                                    highContrast ? Color.primary.opacity(0.45) : Color.clear, lineWidth: 1)
                        )
                }

                if !items.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(items) { item in
                            CanvasAppRow(
                                item: item,
                                isHovered: hoveredID == item.id,
                                onToggle: { enabled in
                                    haptic(.change)
                                    CompanionAppStore.shared.setOptedIn(item.bundleID, enabled: enabled)
                                    addError = ""
                                    reload()
                                }
                            )
                            .onHover { over in
                                withAnimation(calm ? nil : .easeOut(duration: over ? Tokens.hoverIn : Tokens.hoverOut))
                                {
                                    hoveredID = over ? item.id : (hoveredID == item.id ? nil : hoveredID)
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        haptic(.press)
                        pickApp()
                    } label: {
                        Label(Copy.Companion.addApp, systemImage: "plus")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .controlSize(.small)

                    if !addError.isEmpty {
                        Text(addError)
                            .font(.system(size: 11))
                            .foregroundStyle(SettingsSemanticColor.danger(colorScheme))
                            .lineLimit(2)
                            .accessibilityLabel(addError)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
            .padding(.vertical, 2)
            .settingsSearchAnchor("general.canvasApps")
        } header: {
            Text(Copy.Companion.sectionTitle)
        }
        .onAppear { reload() }
        .onChange(of: s.string(.canvasApps)) { _, _ in reload() }
    }

    private func reload() {
        items = CompanionAppStore.shared.discoverableApps()
        Panes.refit()
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.title = Copy.Companion.addPanelTitle
        panel.prompt = Copy.Companion.addPanelPrompt
        SettingsWindow.presentOpenPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            let res = CompanionAppStore.shared.addApp(url: url)
            if res.added {
                addError = ""
                reload()
            } else {
                let msg = res.error ?? Copy.Companion.refusedSystem
                addError = msg
                NSAccessibility.post(
                    element: NSApp as Any, notification: .announcementRequested,
                    userInfo: [
                        .announcement: msg,
                        .priority: NSAccessibilityPriorityLevel.high.rawValue,
                    ])
            }
        }
    }
}

private struct CanvasAppRow: View {
    let item: CompanionAppItem
    let isHovered: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: item.icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
                .opacity(item.isInstalled ? 1.0 : 0.6)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !item.isInstalled {
                        Text(Copy.Companion.notInstalled)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                    }
                }
                if item.isOptedIn || item.isRunning {
                    Text(item.isOptedIn ? Copy.Companion.onCanvas : Copy.Companion.running)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Toggle(
                "",
                isOn: Binding(
                    get: { item.isOptedIn },
                    set: { onToggle($0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.05) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous))
        .onTapGesture {
            onToggle(!item.isOptedIn)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), \(item.isOptedIn ? "enabled" : "disabled")")
        .accessibilityValue(item.isOptedIn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onToggle(!item.isOptedIn) }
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
        .settingsFocusRing(cornerRadius: 7)
        .onHover { over in
            withAnimation(calm ? nil : .easeOut(duration: over ? Tokens.hoverIn : Tokens.hoverOut)) { hovering = over }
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
            case .found: Text((u.currentBundleSigned ?? false) ? Copy.Update.note : Copy.Update.ownBuild)
            case .updating: Text(Copy.Update.note)
            case .failed: Text(Copy.Update.failed)
            default: EmptyView()
            }
        }
        .onAppear { u.warmSignatureCheck() }
        .onChange(of: u.state) { _, _ in Panes.refit() }
    }
}
