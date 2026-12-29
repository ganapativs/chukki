// Story-driven interactive onboarding and help tour: 5 live-physics chapters with zero text walls and zero user text
// input. Triggered automatically once permissions are granted when !introSeen (outside test hooks), offered from the
// empty-canvas card, and replayable anytime from Settings > General.
import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

extension Color {
    /// Matches `Tokens.accentFill` / `Tokens.onAccent` so text on the accent fill stays readable across themes.
    static var chukkiAccentFill: Color { Color(nsColor: .selectedContentBackgroundColor) }
    static var chukkiOnAccent: Color { Color(nsColor: .alternateSelectedControlTextColor) }
}

enum OnboardingChapter: Int, CaseIterable, Identifiable {
    case fourDots = 0
    case fly = 1
    case stackSplit = 2
    case tabsMusic = 3
    case tuned = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .fourDots: Copy.Tour.ch1Title
        case .fly: Copy.Tour.ch2Title
        case .stackSplit: Copy.Tour.ch3Title
        case .tabsMusic: Copy.Tour.ch4Title
        case .tuned: Copy.Tour.ch5Title
        }
    }

    var subtitle: String {
        switch self {
        case .fourDots: Copy.Tour.ch1Body
        case .fly: Copy.Tour.ch2Body
        case .stackSplit: Copy.Tour.ch3Body
        case .tabsMusic: Copy.Tour.ch4Body
        case .tuned: Copy.Tour.ch5Body
        }
    }
}

/// What your hands really did while the tour is open: the chapter on show acts on it as the canvas would.
enum TourInput {
    case tap4  // four fingers, or a two-finger double tap (smart zoom)
    case key(Int)  // a hot key's id (CanvasView.hotKey)
    case scroll(CGSize)
    case row(Int)  // up and down in the search list
    case confirmRow  // Return while filtering in chapter 4
}

extension TourInput {
    /// What the shortcut does, for the last chapter's key tester. nil: no shortcut.
    var name: String? {
        switch self {
        case .tap4: "Four-finger tap: all windows"
        case .key(1): "All windows"
        case .key(let i) where (11...19).contains(i): "Window \(i - 10)"
        case .key(let i) where (21...24).contains(i): "Next window over"
        case .key(let i) where (30..<30 + Layout.allCases.count).contains(i): Layout.allCases[i - 30].title
        case .key(let i) where i >= 60 && i - 60 < AppDelegate.menuKeys.count:
            Copy.key(AppDelegate.menuKeys[i - 60].id).title
        case .key(let i):
            [
                40: "Fan out a stack", 41: "Split", 42: "Swap the split", 43: "Scenes",
                44: "Filter lenses", 45: "Linked scroll", 46: "Reload both windows",
                39: "Split with last window",
                47: "Screenshot window", 48: "Record window video", 49: "Copy text from window",
                50: "Back", 51: "Forward",
                52: "Search", 53: "All shortcuts", 54: "Last window", 56: "The playing video", 57: "Focus",
                58: "Lock the view", 59: "Zen mode",
            ][i]
        case .scroll, .row, .confirmRow: nil
        }
    }
}

final class OnboardingModel: ObservableObject {
    @Published var chapter: OnboardingChapter { didSet { query = "" } }
    @Published var query = ""  // what you type in the search of chapter 4
    let input = PassthroughSubject<TourInput, Never>()
    var onDismiss: (() -> Void)?

    init(initial: OnboardingChapter = .fourDots) {
        self.chapter = initial
    }

    func select(_ target: OnboardingChapter) {
        guard target != chapter else { return }
        haptic(.change)
        tourAnimate { chapter = target }
    }

    func next() {
        let all = OnboardingChapter.allCases
        guard let idx = all.firstIndex(of: chapter) else { return }
        if idx + 1 < all.count {
            haptic(.change)
            tourAnimate { chapter = all[idx + 1] }
        } else {
            complete()
        }
    }

    func back() {
        let all = OnboardingChapter.allCases
        guard let idx = all.firstIndex(of: chapter), idx > 0 else { return }
        haptic(.change)
        tourAnimate { chapter = all[idx - 1] }
    }

    func skip() {
        Settings.shared.set(.introSeen, true)
        haptic(.change)
        onDismiss?()
    }

    func complete() {
        Settings.shared.set(.introSeen, true)
        haptic(.land)
        onDismiss?()
    }
}

/// Executes `body` inside a responsive spring when motion is enabled, or immediately under Reduce Motion (`calm`).
@discardableResult
private func tourAnimate<T>(
    response: Double = Tokens.tourStep.response,
    damping: Double = Tokens.tourStep.damping,
    _ body: () -> T
) -> T {
    if calm {
        var tx = Transaction()
        tx.disablesAnimations = true
        return withTransaction(tx, body)
    }
    return withAnimation(.spring(response: response, dampingFraction: damping), body)
}

/// Responder host inside Chukki's modal glass so Esc, Return, Space, Arrows, and 1-5 keys drive the tour cleanly
/// with zero text fields, and any external dismissal (backdrop click or hot key) marks `introSeen = true`.
final class OnboardingHostView: NSView {
    let model: OnboardingModel

    init(frame: NSRect, model: OnboardingModel) {
        self.model = model
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func scrollWheel(with e: NSEvent) {
        model.input.send(.scroll(CGSize(width: e.scrollingDeltaX, height: e.scrollingDeltaY)))
    }
    override func smartMagnify(with e: NSEvent) { model.input.send(.tap4) }
    /// Chapter 4 searches as you type: letters, Delete, Space in a word, Return to activate a filtered row, and
    /// the arrows for the row.
    private func searchKey(_ e: NSEvent) -> Bool {
        guard model.chapter == .tabsMusic, e.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        switch Int(e.keyCode) {
        case kVK_UpArrow: model.input.send(.row(-1))
        case kVK_DownArrow: model.input.send(.row(1))
        case kVK_Return where !model.query.isEmpty,
            kVK_ANSI_KeypadEnter where !model.query.isEmpty:
            model.input.send(.confirmRow)
        case kVK_Delete where !model.query.isEmpty: model.query.removeLast()
        case kVK_Escape where !model.query.isEmpty: model.query = ""
        case kVK_Space where !model.query.isEmpty: model.query += " "
        default:
            guard let c = e.characters, !c.isEmpty,
                c.allSatisfy({ $0.isLetter || $0.isNumber }), model.query.count < 24
            else {
                return false
            }
            model.query += c
        }
        return true
    }

    override func keyDown(with e: NSEvent) {
        if searchKey(e) { return }
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: e)
            return
        }
        switch Int(e.keyCode) {
        case kVK_Escape:
            model.skip()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.next()
        case kVK_RightArrow, kVK_Space:
            if model.chapter != .tuned { model.next() } else if Int(e.keyCode) == kVK_Space { model.complete() }
        case kVK_LeftArrow:
            model.back()
        case kVK_ANSI_1: model.select(.fourDots)
        case kVK_ANSI_2: model.select(.fly)
        case kVK_ANSI_3: model.select(.stackSplit)
        case kVK_ANSI_4: model.select(.tabsMusic)
        case kVK_ANSI_5: model.select(.tuned)
        default:
            super.keyDown(with: e)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            Settings.shared.set(.introSeen, true)
        }
    }
}

extension CanvasView {
    /// Opens the 5-chapter interactive story tour over the modal backdrop.
    func openOnboarding(chapter: OnboardingChapter = .fourDots) {
        SoundFX.warm()
        if AppearancePane.cache.isEmpty {
            let warm = ["Chukki", "Graphite", "Blueprint", "Dusk", "Ember", "Tide", "Dawn"].compactMap {
                Theme.find($0)
            }
            AppearancePane.draw(
                warm.isEmpty ? Array(Theme.all.filter { !$0.isDesktop }.prefix(6)) : warm)
        }
        let size = NSSize(width: 740, height: 520)
        let model = OnboardingModel(initial: chapter)
        model.onDismiss = { [weak self] in
            self?.closeModal()
        }
        let (panel, content) = glass(size, radius: Tokens.Radius.tour)
        let host = OnboardingHostView(frame: content.bounds, model: model)
        host.autoresizingMask = [.width, .height]
        let swiftUIView = NSHostingView(
            rootView: OnboardingTourView(model: model).onGlass())
        swiftUIView.frame = host.bounds
        swiftUIView.autoresizingMask = [.width, .height]
        host.addSubview(swiftUIView)
        content.addSubview(host)

        openModal(.tour, panel)
        tour = model
        modal?.backdrop.onClick = { [weak self] in
            Settings.shared.set(.introSeen, true)
            self?.closeModal()
            log("tour: closed by a click outside")
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(host)
        log("tour: open at chapter \(chapter.rawValue + 1)")
    }
}

enum OnboardingTour {
    /// Renders any onboarding chapter off-screen into an `NSImage` for visual and automated checks.
    static func renderOnboardingPreview(
        chapter: Int,
        size: CGSize = CGSize(width: 740, height: 520),
        dark: Bool = true
    ) -> NSImage? {
        let ch = OnboardingChapter(rawValue: min(max(chapter, 0), OnboardingChapter.allCases.count - 1)) ?? .fourDots
        let model = OnboardingModel(initial: ch)
        let root = OnboardingTourView(model: model).onGlass()
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: Tokens.solid(light: !dark)))
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.appearance = host.appearance
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        win.contentView = nil
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return img
    }
}

struct OnboardingTourView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: OnboardingModel
    @ObservedObject var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top bar: Chukki 4-dot emblem + interactive chapter progress pills + Skip button
            HStack(spacing: 12) {
                FourDotsMark(size: 18)
                HStack(spacing: 6) {
                    ForEach(OnboardingChapter.allCases) { ch in
                        let active = ch == model.chapter
                        Button {
                            model.select(ch)
                        } label: {
                            Capsule()
                                .fill(active ? Color.accentColor : Color.primary.opacity(0.18))
                                .frame(width: active ? 26 : 8, height: 7)
                        }
                        .buttonStyle(.plain)
                        .settingsCapsuleFocusRing()
                        .accessibilityLabel("Chapter \(ch.rawValue + 1): \(ch.title)")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                Spacer()
                Button {
                    model.skip()
                } label: {
                    HStack(spacing: 5) {
                        Text(Copy.Tour.skip)
                            .font(.system(size: 12, weight: .medium))
                        Text("Esc")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: Tokens.hairline))
                }
                .buttonStyle(.plain)
                .settingsCapsuleFocusRing()
                .accessibilityLabel(Copy.Tour.skip)
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 14)

            // Headline and single clear explanation line (zero text walls)
            VStack(alignment: .leading, spacing: 6) {
                Text(model.chapter.title)
                    .font(.system(size: 23, weight: .semibold))
                    .tracking(-0.45)
                    .foregroundStyle(.primary)
                Text(model.chapter.subtitle)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 16)

            // Interactive live-physics stage
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .light ? 0.045 : 0.07))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)

                Group {
                    switch model.chapter {
                    case .fourDots:
                        FourDotsStageView(settings: settings, input: model.input)
                    case .fly:
                        FourFingersFlyStageView(settings: settings, input: model.input)
                    case .stackSplit:
                        StackSplitSnapStageView(settings: settings, input: model.input)
                    case .tabsMusic:
                        TabsAndMusicStageView(settings: settings, model: model)
                    case .tuned:
                        TunedForMacStageView(settings: settings, input: model.input)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)

            // Navigation footer
            HStack(spacing: 12) {
                if model.chapter != .fourDots {
                    Button {
                        model.back()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text(Copy.Tour.back)
                                .font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .settingsCapsuleFocusRing()
                }

                Spacer()

                Button {
                    model.next()
                } label: {
                    HStack(spacing: 6) {
                        Text(model.chapter == .tuned ? Copy.Tour.finish : Copy.Tour.next)
                            .font(.system(size: 13, weight: .semibold))
                        Text("\u{21A9}")
                            .font(.system(size: 11, weight: .bold))
                            .opacity(0.85)
                    }
                    .foregroundStyle(Color.chukkiOnAccent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.chukkiAccentFill))
                }
                .buttonStyle(.plain)
                .settingsCapsuleFocusRing()
                .accessibilityLabel(model.chapter == .tuned ? Copy.Tour.finish : Copy.Tour.next)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
    }
}

/// Chukki's 4-dot signature mark.
private struct FourDotsMark: View {
    let size: CGFloat
    var body: some View {
        let dot = size * 0.34
        let gap = size * 0.16
        VStack(spacing: gap) {
            HStack(spacing: gap) {
                Circle().fill(Color.accentColor).frame(width: dot, height: dot)
                Circle().fill(Color.primary.opacity(0.82)).frame(width: dot, height: dot)
            }
            HStack(spacing: gap) {
                Circle().fill(Color.primary.opacity(0.82)).frame(width: dot, height: dot)
                Circle().fill(Color.accentColor.opacity(0.85)).frame(width: dot, height: dot)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Chapter 1: "Four dots. One infinite desk."

private struct FourDotsStageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var settings: Settings
    let input: PassthroughSubject<TourInput, Never>
    @State private var organized = true
    @State private var pulse = false
    @State private var limitWarning = false

    private struct FallbackBrowser: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let tint: Color
    }

    private let fallbackBrowsers: [FallbackBrowser] = [
        FallbackBrowser(id: "com.google.Chrome", name: "Chrome", symbol: "globe", tint: .blue),
        FallbackBrowser(id: "com.apple.Safari", name: "Safari", symbol: "safari", tint: .cyan),
        FallbackBrowser(id: "org.mozilla.firefox", name: "Firefox", symbol: "flame.fill", tint: .orange),
    ]

    var body: some View {
        let installed = BrowserRegistry.shared.allInstalledBrowsers()
        let enabled = BrowserRegistry.shared.enabledBundleIDs

        VStack(spacing: 12) {
            // Interactive spatial desk stage: click to toggle scattered pile vs 4-dot infinite desk
            ZStack {
                StageDotGrid()

                // 4 miniature browser windows converging into spatial order around the 4-dot touch mark
                let spots: [(CGPoint, CGPoint, String, String, Color)] = [
                    (
                        CGPoint(x: -206, y: -48), CGPoint(x: -26, y: -12),
                        "Design System", "Chrome", .blue
                    ),
                    (
                        CGPoint(x: 206, y: -48), CGPoint(x: 22, y: -8),
                        "API Reference", "Safari", .cyan
                    ),
                    (
                        CGPoint(x: -206, y: 48), CGPoint(x: -14, y: 10),
                        "Pull Request #42", "Firefox", .orange
                    ),
                    (
                        CGPoint(x: 206, y: 48), CGPoint(x: 28, y: 8),
                        "Release Notes", "Chrome", .mint
                    ),
                ]

                ForEach(0..<spots.count, id: \.self) { i in
                    let item = spots[i]
                    let target = organized ? item.0 : item.1
                    let angle = organized ? 0.0 : Double((i % 2 == 0 ? -1 : 1) * (i + 2) * 2)
                    MiniStageWindow(title: item.2, badge: item.3, accent: item.4, focused: organized && i == 0)
                        .frame(width: 184, height: 76)
                        .rotationEffect(.degrees(angle))
                        .offset(x: target.x, y: target.y)
                }

                // Center 4-fingertip -> 4-dot touch medallion
                ZStack {
                    if pulse && !calm {
                        Circle()
                            .stroke(Color.accentColor.opacity(0.38), lineWidth: 1.5)
                            .frame(width: 84, height: 84)
                            .scaleEffect(1.25)
                    }
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 60, height: 60)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                    VStack(spacing: 7) {
                        HStack(spacing: 7) {
                            Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                            Circle().fill(Color.primary.opacity(0.85)).frame(width: 10, height: 10)
                        }
                        HStack(spacing: 7) {
                            Circle().fill(Color.primary.opacity(0.85)).frame(width: 10, height: 10)
                            Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                        }
                    }
                    .scaleEffect(organized ? 1.0 : 1.24)
                }
            }
            .overlay(alignment: .bottom) {
                Text(organized ? "Four-finger tap or click to scatter" : "Now tap again to gather")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: Tokens.hairline))
                    .padding(.bottom, 8)
                    .zIndex(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { toggle() }
            .settingsFocusRing(cornerRadius: 12)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(organized ? "Scatter preview windows" : "Gather preview windows onto canvas")
            .accessibilityAction { toggle() }
            .onReceive(input) { i in
                switch i {
                case .tap4, .key(1): toggle()
                case .key: haptic(.limit)
                default: break
                }
            }

            // Live interactive Installed Browser Selector pills
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Active browsers on your desk")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(limitWarning ? Copy.Pref.browsersKeepOne : "All installed browsers are ready")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(
                            limitWarning
                                ? AnyShapeStyle(SettingsSemanticColor.warning(colorScheme)) : AnyShapeStyle(.secondary)
                        )
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if installed.isEmpty {
                            ForEach(fallbackBrowsers) { fb in
                                HStack(spacing: 5) {
                                    Image(systemName: fb.symbol)
                                        .foregroundStyle(fb.tint)
                                    Text(fb.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color.accentColor)
                                }
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(Color.accentColor.opacity(0.12))
                                )
                            }
                        } else {
                            ForEach(installed, id: \.bundleID) { b in
                                let isOn = enabled.contains(b.bundleID)
                                Button {
                                    if BrowserRegistry.shared.setBrowserEnabled(b.bundleID, enabled: !isOn) {
                                        limitWarning = false
                                        haptic(.change)
                                    } else {
                                        limitWarning = true
                                        haptic(.limit)
                                    }
                                } label: {
                                    HStack(spacing: 4.5) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: b.url.path))
                                            .resizable()
                                            .interpolation(.high)
                                            .frame(width: 15, height: 15)
                                            .saturation(isOn ? 1 : 0.2)
                                        Text(b.shortName)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .lineLimit(1)
                                            .foregroundStyle(isOn ? .primary : .secondary)
                                        if b.isRunning {
                                            Circle()
                                                .fill(Color.green.opacity(isOn ? 0.9 : 0.4))
                                                .frame(width: 4.5, height: 4.5)
                                        }
                                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(isOn ? Color.accentColor : Color.secondary.opacity(0.5))
                                    }
                                    .fixedSize()
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(
                                                isOn
                                                    ? Color.accentColor.opacity(0.14)
                                                    : Color.primary.opacity(0.05))
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isOn
                                                    ? Color.accentColor.opacity(0.35)
                                                    : Color.primary.opacity(0.10),
                                                lineWidth: Tokens.hairline)
                                    )
                                }
                                .buttonStyle(.plain)
                                .settingsCapsuleFocusRing()
                                .accessibilityLabel("\(b.fullName), \(isOn ? "enabled" : "disabled")")
                            }
                        }
                    }
                }
            }
        }
    }
}

extension FourDotsStageView {
    fileprivate func toggle() {
        haptic(organized ? .press : .land)
        tourAnimate(response: 0.34, damping: 0.84) {
            organized.toggle()
            pulse = organized
        }
    }
}

// MARK: - Chapter 2: "Four fingers to fly."

private struct FourFingersFlyStageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var settings: Settings
    let input: PassthroughSubject<TourInput, Never>

    private enum CameraMode: Equatable {
        case overview
        case nearFull(Int)
        case edgeFocus(Int)
    }

    @State private var mode: CameraMode = .overview
    @State private var hoveredIndex: Int? = 0
    // the small desk's camera: zoom follows your fingers, zoomFrom is where the pinch began
    @State private var zoom: CGFloat = 1
    @State private var zoomFrom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var bodyHint: String?
    @State private var bodyHintToken = 0

    private let cards: [(title: String, cap: String, accent: Color, pos: CGPoint)] = [
        ("Architecture Spec", "1", .blue, CGPoint(x: -145, y: -46)),
        ("Pull Request #108", "2", .green, CGPoint(x: 145, y: -46)),
        ("Metrics Dashboard", "3", .purple, CGPoint(x: -145, y: 48)),
        ("API Playground", "4", .orange, CGPoint(x: 145, y: 48)),
    ]

    private var activeIdx: Int {
        switch mode {
        case .overview: hoveredIndex ?? 0
        case .nearFull(let i), .edgeFocus(let i): i
        }
    }
    private func fly(_ to: CameraMode) {
        haptic(.change)
        tourAnimate(response: 0.22, damping: 0.95) {
            mode = to
            zoom = 1
            pan = .zero
        }
        zoomFrom = 1
        if case .nearFull(let i) = to { hoveredIndex = i }
    }
    private func toggleOverview() { fly(mode == .overview ? .nearFull(activeIdx) : .overview) }
    private func toggleEdge() {
        let i = activeIdx
        if case .edgeFocus = mode { fly(.nearFull(i)) } else { fly(.edgeFocus(i)) }
    }
    private func take(_ i: TourInput) {
        switch i {
        case .tap4, .key(1): toggleOverview()
        case .key(57): toggleEdge()
        case .key(let id) where (11...14).contains(id): fly(.nearFull(id - 11))
        // left, right, up, down in the two by two
        case .key(let id) where (21...24).contains(id):
            let c = activeIdx
            fly(.nearFull([c & ~1, c | 1, c & ~2, c | 2][id - 21]))
        case .key: haptic(.limit)
        case .scroll(let d):
            guard mode == .overview else { return }
            pan.width = min(max(pan.width + d.width, -160), 160)
            pan.height = min(max(pan.height + d.height, -80), 80)
        case .row, .confirmRow: break
        }
    }

    var body: some View {
        let modPrefix = settings.effectiveWithCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
        VStack(spacing: 10) {
            ZStack {
                StageDotGrid()

                if case .edgeFocus(let idx) = mode {
                    let card = cards[idx]
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Button {
                                haptic(.change)
                                tourAnimate(response: 0.24, damping: 0.94) { mode = .nearFull(idx) }
                            } label: {
                                Label("Exit Focus", systemImage: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.primary.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                            .settingsCapsuleFocusRing()
                            Text(card.title)
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            Text("\(modPrefix)\u{21A9}")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.08))

                        MiniWindowBody(accent: card.accent, lines: 5)
                            .padding(14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: Tokens.placeholder(light: colorScheme == .light)))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(card.accent.opacity(0.55), lineWidth: 1.5)
                    )
                } else {
                    ForEach(0..<cards.count, id: \.self) { i in
                        let c = cards[i]
                        let isTarget: Bool = {
                            if case .nearFull(let sel) = mode { return sel == i }
                            return false
                        }()
                        let inNear: Bool = {
                            if case .nearFull = mode { return true }
                            return false
                        }()
                        let scale: CGFloat =
                            isTarget
                            ? 1.52
                            : inNear ? 0.72 : 0.94 * zoom
                        let offset: CGPoint =
                            isTarget
                            ? .zero
                            : inNear
                                ? CGPoint(x: c.pos.x * 1.45, y: c.pos.y * 1.45)
                                : CGPoint(x: c.pos.x * zoom + pan.width, y: c.pos.y * zoom + pan.height)

                        MiniStageWindow(
                            title: c.title,
                            badge: "\(modPrefix)\(c.cap)",
                            accent: c.accent,
                            focused: isTarget || (mode == .overview && hoveredIndex == i),
                            onTitleTap: { fly(isTarget ? .overview : .nearFull(i)) },
                            onBodyTap: {
                                if isTarget || settings.bool(.clickFocus) {
                                    fly(isTarget ? .overview : .nearFull(i))
                                } else {
                                    haptic(.pass)
                                    bodyHintToken += 1
                                    let tok = bodyHintToken
                                    tourAnimate(response: 0.18, damping: 0.94) {
                                        bodyHint = "Clicks inside work directly · click a title bar to zoom"
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                                        guard bodyHintToken == tok else { return }
                                        tourAnimate(response: 0.2, damping: 0.95) { bodyHint = nil }
                                    }
                                }
                            }
                        )
                        .frame(width: 200, height: 84)
                        .scaleEffect(scale)
                        .opacity(inNear && !isTarget ? 0.32 : 1.0)
                        .offset(x: offset.x, y: offset.y)
                        .zIndex(isTarget ? 10 : 1)
                        .onHover { over in
                            if over, hoveredIndex != i {
                                hoveredIndex = i
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let bodyHint {
                    Text(bodyHint)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: Tokens.hairline))
                        .padding(.bottom, 6)
                        .allowsHitTesting(false)
                        .zIndex(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                MagnificationGesture()
                    .onChanged { val in
                        if mode == .overview { zoom = min(max(zoomFrom * val, 0.6), 1.9) }
                    }
                    .onEnded { val in
                        if mode == .overview, zoom > 1.35 {
                            fly(.nearFull(activeIdx))
                        } else if mode == .overview ? zoom < 0.9 : val < 0.88 {
                            fly(.overview)
                        } else {
                            zoomFrom = zoom
                        }
                    }
            )
            .onReceive(input) { take($0) }

            // Interactive gesture trigger pills
            HStack(spacing: 8) {
                TourActionPill(
                    title: "Four-Finger Tap \u{00B7} \u{2325}Tab",
                    symbol: "hand.tap",
                    active: {
                        if case .nearFull = mode { return true }
                        return false
                    }()
                ) {
                    toggleOverview()
                }

                TourActionPill(
                    title: "Pinch to Fill",
                    symbol: "hand.pinch",
                    active: zoom > 1.05 && mode == .overview
                ) {
                    if mode == .overview && zoom > 1.05 {
                        fly(.nearFull(activeIdx))
                    } else if mode != .overview {
                        fly(.overview)
                    } else {
                        haptic(.snap)
                        tourAnimate(response: 0.22, damping: 0.90) {
                            mode = .overview
                            zoom = 1.3
                            pan = .zero
                        }
                        zoomFrom = 1.3
                    }
                }
                .help("Pinch in over a window to snap into it.")

                TourActionPill(
                    title: "Edge-to-Edge Focus \u{00B7} \(modPrefix)\u{21A9}",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    active: {
                        if case .edgeFocus = mode { return true }
                        return false
                    }()
                ) {
                    toggleEdge()
                }
            }
        }
    }
}

// MARK: - Chapter 3: "Stack, split, and snap."

private struct StackSplitSnapStageView: View {
    @ObservedObject var settings: Settings
    let input: PassthroughSubject<TourInput, Never>

    private enum StageFormation: Equatable {
        case arranged
        case stacked
        case fanned
        case split(wideLeft: Bool)
    }

    @State private var formation: StageFormation = .arranged
    @State private var dragOffset: CGSize = .zero
    @State private var snappedGuide = false

    var body: some View {
        let modPrefix = settings.effectiveWithCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
        VStack(spacing: 10) {
            ZStack {
                StageDotGrid()

                if snappedGuide {
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.85))
                        .frame(width: 1.5, height: 170)
                        .offset(x: 0)
                }

                switch formation {
                case .split(let wideLeft):
                    HStack(spacing: 6) {
                        MiniStageWindow(
                            title: "Code Review", badge: "Chrome", accent: .blue, focused: true
                        )
                        .frame(maxWidth: wideLeft ? 390 : 295, maxHeight: .infinity)

                        // Interactive split seam pill
                        Button {
                            haptic(.snap)
                            tourAnimate(response: 0.24, damping: 0.90) {
                                formation = .split(wideLeft: !wideLeft)
                            }
                        } label: {
                            VStack(spacing: 4) {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(width: 4, height: 34)
                                Text(wideLeft ? "65/35" : "50/50")
                                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.plain)
                        .settingsFocusRing(cornerRadius: 6)
                        .accessibilityLabel("Cycle split ratio")

                        MiniStageWindow(
                            title: "Live Preview", badge: "Safari", accent: .mint, focused: true
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(8)

                default:
                    let specs: [(String, String, Color)] = [
                        ("Code Review", "Chrome", .blue),
                        ("Design Spec", "Safari", .purple),
                        ("Live Preview", "Firefox", .mint),
                    ]
                    ForEach((0..<specs.count).reversed(), id: \.self) { i in
                        let sp = specs[i]
                        let pos = cardPosition(index: i)
                        let rot = cardRotation(index: i)
                        MiniStageWindow(
                            title: sp.0,
                            badge: formation == .stacked && i == 0 ? "Stack \u{00B7} 3" : sp.1,
                            accent: sp.2,
                            focused: i == 0
                        )
                        .frame(width: 184, height: 112)
                        .rotationEffect(.degrees(rot))
                        .offset(
                            x: pos.x + (i == 0 ? dragOffset.width : 0),
                            y: pos.y + (i == 0 ? dragOffset.height : 0)
                        )
                        .gesture(
                            i == 0
                                ? DragGesture()
                                    .onChanged { val in
                                        dragOffset = val.translation
                                        let nearCenter = abs(pos.x + val.translation.width) < 36
                                        if nearCenter != snappedGuide {
                                            snappedGuide = nearCenter
                                            if nearCenter { haptic(.snap) }
                                        }
                                    }
                                    .onEnded { val in
                                        snappedGuide = false
                                        let movedEnough = hypot(val.translation.width, val.translation.height) > 42
                                        tourAnimate(response: 0.26, damping: 0.82) {
                                            dragOffset = .zero
                                            if movedEnough {
                                                formation = (formation == .stacked) ? .fanned : .stacked
                                            }
                                        }
                                        if movedEnough {
                                            haptic(formation == .stacked ? .land : .change)
                                        }
                                    }
                                : nil
                        )
                        .onChange(of: formation) { _, _ in
                            dragOffset = .zero
                            snappedGuide = false
                        }
                        .onDisappear {
                            dragOffset = .zero
                            snappedGuide = false
                        }
                        .onTapGesture { toggleCardFormation() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("\(sp.0), \(formation == .stacked ? "fan out stack" : "stack windows")")
                        .accessibilityAction { toggleCardFormation() }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            HStack(spacing: 8) {
                TourActionPill(title: "Stack", symbol: "square.stack.fill", active: formation == .stacked) {
                    haptic(.land)
                    tourAnimate(response: 0.25, damping: 0.80) { formation = .stacked }
                }
                TourActionPill(
                    title: "Fan Out \u{00B7} \(modPrefix)S",
                    symbol: "rectangle.on.rectangle.angled",
                    active: formation == .fanned
                ) {
                    haptic(.change)
                    tourAnimate(response: 0.26, damping: 0.88) { formation = .fanned }
                }
                TourActionPill(
                    title: "Split \u{00B7} \(modPrefix)D",
                    symbol: "rectangle.split.2x1",
                    active: {
                        if case .split = formation { return true }
                        return false
                    }()
                ) {
                    split()
                }
                TourActionPill(
                    title: "Arrange \u{00B7} \(modPrefix)G",
                    symbol: "square.grid.2x2",
                    active: formation == .arranged
                ) {
                    form(.arranged)
                }
            }
        }
        .onReceive(input) { i in
            switch i {
            case .key(40): form(formation == .fanned ? .stacked : .fanned)
            case .key(41): split()
            case .tap4, .key(1), .key(30...34): form(.arranged)
            case .key: haptic(.limit)
            default: break
            }
        }
    }
    private func toggleCardFormation() {
        if formation == .stacked {
            haptic(.change)
            tourAnimate(response: 0.26, damping: 0.88) { formation = .fanned }
        } else {
            haptic(.land)
            tourAnimate(response: 0.24, damping: 0.84) { formation = .stacked }
        }
    }
    private func form(_ to: StageFormation) {
        haptic(to == .stacked ? .land : .change)
        tourAnimate(response: 0.26, damping: 0.88) { formation = to }
    }
    private func split() {
        haptic(.snap)
        tourAnimate(response: 0.26, damping: 0.90) {
            if case .split = formation {
                formation = .arranged
            } else {
                formation = .split(wideLeft: false)
            }
        }
    }

    private func cardPosition(index: Int) -> CGPoint {
        switch formation {
        case .arranged:
            return [CGPoint(x: -204, y: -6), CGPoint(x: 0, y: 8), CGPoint(x: 204, y: -6)][index]
        case .stacked:
            return CGPoint(x: CGFloat(index) * 14, y: CGFloat(index) * 10)
        case .fanned:
            return [CGPoint(x: -204, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 204, y: 0)][index]
        case .split:
            return .zero
        }
    }

    private func cardRotation(index: Int) -> Double {
        guard formation == .stacked else { return 0 }
        return [0.0, -2.4, 1.8][index]
    }
}

// MARK: - Chapter 4: "Every tab and song in reach."

/// Clamps the mini Floating PiP drag translation inside the rounded onboarding stage with subtle asymptotic
/// rubber-band resistance near the edges so the card can never leave the box.
func clampedTourPipDrag(
    _ raw: CGSize, corner: Int, stageSize: CGSize,
    cardSize: CGSize = CGSize(width: 126, height: 68),
    inset: CGFloat = 8, maxOvershoot: CGFloat = 5
) -> CGSize {
    let travelX = max(0, stageSize.width - cardSize.width - inset * 2)
    let travelY = max(0, stageSize.height - cardSize.height - inset * 2)
    let isRight = corner == 0 || corner == 1
    let isTop = corner == 0 || corner == 3
    let minX = isRight ? -travelX : 0
    let maxX = isRight ? 0 : travelX
    let minY = isTop ? 0 : -travelY
    let maxY = isTop ? travelY : 0

    func clampWithBand(_ value: CGFloat, lo: CGFloat, hi: CGFloat) -> CGFloat {
        if value < lo {
            let over = lo - value
            return lo - (over * maxOvershoot) / (over + 28)
        }
        if value > hi {
            let over = value - hi
            return hi + (over * maxOvershoot) / (over + 28)
        }
        return value
    }
    return CGSize(
        width: clampWithBand(raw.width, lo: minX, hi: maxX),
        height: clampWithBand(raw.height, lo: minY, hi: maxY))
}

private struct TabsAndMusicStageView: View {
    private static let pipCardSize = CGSize(width: 126, height: 68)
    private static let pipInset: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var settings: Settings
    @ObservedObject var model: OnboardingModel
    @State private var searching = false
    @State private var pipDrag: CGSize = .zero
    @State private var scope: SwitcherScope = .all
    @State private var pickedRow = 0
    @State private var activatedTitle: String? = nil
    @State private var previewEqLook: String = "Mirror"
    @State private var isPlaying = true
    @State private var pipCorner = 0

    private struct SampleRow: Identifiable {
        let id: Int
        let title: String
        let detail: String
        let isTab: Bool
        let audible: Bool
        let accent: Color
    }

    private let allRows: [SampleRow] = [
        SampleRow(
            id: 0, title: "Swift Concurrency Guide", detail: "Tab \u{00B7} developer.apple.com", isTab: true,
            audible: false, accent: .blue),
        SampleRow(
            id: 1, title: "Pull Request #42", detail: "Tab \u{00B7} github.com", isTab: true, audible: false,
            accent: .green),
        SampleRow(
            id: 2, title: "Late Night Focus", detail: "Tab \u{00B7} Playing audio", isTab: true, audible: true,
            accent: .pink),
        SampleRow(
            id: 3, title: "Workspace Roadmap", detail: "Window \u{00B7} Safari", isTab: false, audible: false,
            accent: .cyan),
    ]

    private var visibleRows: [SampleRow] {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        return allRows.filter {
            (scope == .all || $0.isTab == (scope == .tabs))
                && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q))
        }
    }
    private func snapPip(right: Bool, top: Bool) {
        haptic(.snap)
        tourAnimate(response: Tokens.miniThrow.response, damping: Tokens.miniThrow.damping) {
            pipCorner = top ? (right ? 0 : 3) : (right ? 1 : 2)
            pipDrag = .zero
        }
    }

    var body: some View {
        let modPrefix = settings.effectiveWithCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"

        HStack(spacing: 12) {
            // Left: Interactive miniature Ctrl+Opt+K Tab-Scoped Spotlight
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    let live = searching || !model.query.isEmpty
                    Text(
                        model.query.isEmpty
                            ? (live ? "Type to search" : "Type to filter windows and tabs") : model.query
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.query.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    if live { Capsule().fill(Color.accentColor).frame(width: 1.5, height: 13) }
                    Spacer()
                    Text("\(modPrefix)K")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.10))
                        )
                }

                // Scope pills
                HStack(spacing: 4) {
                    ForEach(SwitcherScope.allCases, id: \.rawValue) { sc in
                        let active = sc == scope
                        Button {
                            haptic(.change)
                            tourAnimate(response: 0.2, damping: 0.92) {
                                scope = sc
                                pickedRow = 0
                                activatedTitle = nil
                            }
                        } label: {
                            Text(sc.rawValue)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.chukkiOnAccent : Color.primary.opacity(0.75))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule().fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(.plain)
                        .settingsCapsuleFocusRing()
                    }
                }

                if visibleRows.isEmpty {
                    Text(Copy.Switcher.noMatch(model.query))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                VStack(spacing: 4) {
                    ForEach(Array(visibleRows.enumerated()), id: \.element.id) { idx, row in
                        let selected = idx == min(pickedRow, max(visibleRows.count - 1, 0))
                        Button {
                            haptic(.pass)
                            tourAnimate(response: 0.18, damping: 0.95) {
                                pickedRow = idx
                                activatedTitle = row.title
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(
                                    systemName: row.audible
                                        ? "speaker.wave.2.fill" : (row.isTab ? "globe" : "macwindow")
                                )
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(selected ? Color.chukkiOnAccent : row.accent)
                                .frame(width: 18)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(selected ? Color.chukkiOnAccent : Color.primary)
                                        .lineLimit(1)
                                    Text(row.detail)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(
                                            selected ? Color.chukkiOnAccent.opacity(0.85) : Color.secondary
                                        )
                                        .lineLimit(1)
                                }
                                Spacer()
                                if activatedTitle == row.title {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(selected ? Color.chukkiOnAccent : Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.chukkiAccentFill : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .settingsFocusRing(cornerRadius: 7)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: Tokens.placeholder(light: colorScheme == .light)).opacity(0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)
            )

            // Right: Floating PiP corner flick stage + Live Animated Equalizer PlayBar
            VStack(spacing: 10) {
                // Mini corner-flick PiP stage
                GeometryReader { geo in
                    ZStack(alignment: pipAlignment) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: Tokens.placeholder(light: colorScheme == .light)).opacity(0.75))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: Tokens.hairline)
                            )
                        Text("Drag or click it to snap corners")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)

                        Group {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Circle().fill(Color.green).frame(width: 5, height: 5)
                                    Text("Floating PiP")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Spacer()
                                    Image(systemName: "pip")
                                        .font(.system(size: 9.5))
                                }
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [.indigo.opacity(0.75), .cyan.opacity(0.65)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing)
                                    )
                                    .frame(height: 36)
                            }
                            .padding(7)
                            .frame(width: Self.pipCardSize.width, height: Self.pipCardSize.height)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(.regularMaterial)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                            )
                        }
                        .padding(Self.pipInset)
                        .offset(pipDrag)
                        .gesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("pipStage"))
                                .onChanged { val in
                                    pipDrag = clampedTourPipDrag(
                                        val.translation, corner: pipCorner, stageSize: geo.size,
                                        cardSize: Self.pipCardSize, inset: Self.pipInset)
                                }
                                .onEnded { d in  // it flies on with your hand, as the real one
                                    let to = d.predictedEndTranslation
                                    snapPip(
                                        right: abs(to.width) > 50 ? to.width > 0 : pipCorner < 2,
                                        top: abs(to.height) > 30 ? to.height < 0 : pipCorner == 0 || pipCorner == 3)
                                }
                        )
                        .onDisappear { pipDrag = .zero }
                        .onTapGesture { nextCorner() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { nextCorner() }
                        .accessibilityLabel("Snap floating video to next corner")
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .coordinateSpace(name: "pipStage")
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .zIndex(1)

                // Live Equalizer PlayBar card (preview stays local and never mutates real Settings)
                VStack(spacing: 8) {
                    TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: calm || !isPlaying)) { ctx in
                        let t = calm || !isPlaying ? 0.0 : ctx.date.timeIntervalSinceReferenceDate
                        HStack(alignment: previewEqLook == "Ribbons" ? .bottom : .center, spacing: 3) {
                            ForEach(0..<22, id: \.self) { bar in
                                let wave =
                                    isPlaying && !calm
                                    ? 0.28 + 0.72
                                        * abs(sin(t * 4.2 + Double(bar) * 0.48) * cos(t * 2.3 - Double(bar) * 0.21))
                                    : 0.16
                                let colors: [Color] =
                                    previewEqLook == "Lamps"
                                    ? [.orange, .yellow, .mint]
                                    : previewEqLook == "Ribbons"
                                        ? [.indigo, .purple, .cyan]
                                        : [.pink, .orange, .cyan]
                                if previewEqLook == "Lamps" {
                                    let lit = max(1, Int((wave * 5).rounded()))
                                    VStack(spacing: 2) {
                                        ForEach((0..<5).reversed(), id: \.self) { seg in
                                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                                .fill(
                                                    seg < lit
                                                        ? colors[min(seg / 2, colors.count - 1)]
                                                        : Color.primary.opacity(0.08)
                                                )
                                                .frame(width: 5, height: 4.5)
                                        }
                                    }
                                } else {
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: colors,
                                                startPoint: .bottom,
                                                endPoint: .top)
                                        )
                                        .frame(
                                            width: previewEqLook == "Ribbons" ? 4 : 5,
                                            height: max(4, CGFloat(wave) * 32))
                                }
                            }
                        }
                        .frame(height: 34)
                    }

                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                            .frame(width: 26, height: 26)
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            Text("Midnight Synthesis")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                            Text("Live Equalizer \u{00B7} \(previewEqLook)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            let choices = ["Mirror", "Lamps", "Ribbons"]
                            let next = choices[((choices.firstIndex(of: previewEqLook) ?? -1) + 1) % choices.count]
                            haptic(.change)
                            previewEqLook = next
                        } label: {
                            Text(previewEqLook)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.primary.opacity(0.09)))
                        }
                        .buttonStyle(.plain)
                        .settingsCapsuleFocusRing()
                        .accessibilityLabel("Preview equalizer style, \(previewEqLook)")

                        Button {
                            haptic(.press)
                            isPlaying.toggle()
                        } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.chukkiAccentFill))
                                .foregroundStyle(Color.chukkiOnAccent)
                        }
                        .buttonStyle(.plain)
                        .settingsCapsuleFocusRing()
                        .accessibilityLabel(isPlaying ? "Pause sample equalizer" : "Play sample equalizer")
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: Tokens.placeholder(light: colorScheme == .light)).opacity(0.88))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onReceive(model.input) { take($0) }
        .onChange(of: model.query) { _, _ in pickedRow = 0 }
    }

    private func nextCorner() {
        let c = (pipCorner + 1) % 4
        snapPip(right: c < 2, top: c == 0 || c == 3)
    }
    private func take(_ i: TourInput) {
        switch i {
        case .key(52):
            haptic(.press)
            searching.toggle()
            model.query = ""
        case .row(let d):
            let to = min(max(pickedRow + d, 0), max(visibleRows.count - 1, 0))
            haptic(to == pickedRow ? .limit : .pass)
            tourAnimate(response: 0.18, damping: 0.95) { pickedRow = to }
        case .confirmRow:
            let rows = visibleRows
            guard !rows.isEmpty else {
                haptic(.limit)
                return
            }
            let idx = min(max(pickedRow, 0), rows.count - 1)
            haptic(.land)
            tourAnimate(response: 0.18, damping: 0.95) {
                activatedTitle = rows[idx].title
            }
        case .key(56): nextCorner()  // the playing video
        case .key: haptic(.limit)
        default: break
        }
    }

    private var pipAlignment: Alignment {
        switch pipCorner % 4 {
        case 0: .topTrailing
        case 1: .bottomTrailing
        case 2: .bottomLeading
        default: .topLeading
        }
    }
}

// MARK: - Chapter 5: "Tuned for your Mac."

private struct TunedForMacStageView: View {
    @ObservedObject var settings: Settings
    let input: PassthroughSubject<TourInput, Never>
    @State private var tried: String?  // the shortcut you just pressed
    @State private var swatches: [String: NSImage] = AppearancePane.cache

    private var samplerThemes: [Theme] {
        let preferred = ["Chukki", "Graphite", "Blueprint", "Dusk", "Ember", "Dawn"]
        var picked = preferred.compactMap { name in Theme.all.first { $0.name == name } }
        for t in Theme.all where picked.count < 6 && !picked.contains(where: { $0.name == t.name }) {
            picked.append(t)
        }
        return Array(picked.prefix(6))
    }

    var body: some View {
        let currentTheme = settings.theme.name
        let hapticMode = settings.string(.haptics)
        let soundMode = settings.string(.soundFX)
        let voOn = isVoiceOverEnabledCached()
        let effectiveCmd = settings.effectiveWithCommand
        let modPrefix = effectiveCmd ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"

        VStack(alignment: .leading, spacing: 14) {
            // 1. Live World Sampler
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Pick your world")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Theme.all.count) worlds in Settings")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    ForEach(samplerThemes, id: \.name) { t in
                        let selected = t.name == currentTheme
                        Button {
                            haptic(.change)
                            settings.set(.theme, t.name)
                        } label: {
                            VStack(spacing: 4) {
                                Group {
                                    if let img = swatches[t.name] {
                                        Image(nsImage: img).resizable()
                                    } else {
                                        Color(nsColor: t.base)
                                    }
                                }
                                .aspectRatio(1.5, contentMode: .fill)
                                .frame(height: 58)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            selected ? Color.accentColor : Color.primary.opacity(0.14),
                                            lineWidth: selected ? 2 : Tokens.hairline)
                                )
                                Text(t.name)
                                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .settingsFocusRing(cornerRadius: 8)
                    }
                }
            }

            Divider().opacity(0.5)

            // 2. Haptics & Foley Feel Pad + 3. Shortcut Modifier Badge side by side
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 7) {
                    feelPickerRow(title: "Haptics", current: hapticMode) { mode in
                        settings.set(.haptics, mode)
                        if mode != "Off" {
                            previewFeedback(mode == "All" ? .land : .snap)
                        }
                    }
                    feelPickerRow(title: "Sound", current: soundMode) { mode in
                        settings.set(.soundFX, mode)
                        if mode != "Off" {
                            SoundFX.preview(mode == "All" ? .land : .snap)
                        }
                    }

                    HStack(spacing: 6) {
                        TourFoleyPad(title: "Tap", symbol: "hand.tap", feel: .press)
                        TourFoleyPad(title: "Snap", symbol: "scope", feel: .snap)
                        TourFoleyPad(title: "Glide", symbol: "wind", feel: .change)
                        TourFoleyPad(title: "Dock", symbol: "square.stack.3d.down.right", feel: .land)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("Global shortcut keys")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Button {
                        guard !voOn else { return }
                        let next = settings.withCommand ? Settings.mods[0] : Settings.mods[1]
                        haptic(.change)
                        settings.set(.hotKeyMods, next)
                    } label: {
                        HStack(spacing: 8) {
                            Text(modPrefix)
                                .font(.system(size: 13, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.18))
                                )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(effectiveCmd ? "VoiceOver safe" : "Control-Option")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text(voOn ? "VoiceOver reserves Control-Option" : "Click to switch modifier")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                    .settingsFocusRing(cornerRadius: 9)
                    .disabled(voOn)

                    Group {
                        if let tried {
                            Label(tried, systemImage: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        } else {
                            Text("Try one: \(modPrefix)K, \(modPrefix)G or \u{2325}Tab").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                }
                .padding(10)
                .frame(width: 224, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
            .fixedSize(horizontal: false, vertical: true)  // two boxes, one height
        }
        .onReceive(input) { i in
            guard let name = i.name else { return }
            haptic(.land)
            tourAnimate(response: 0.2, damping: 0.92) { tried = name }
        }
        .onAppear {
            let missing = samplerThemes.filter { swatches[$0.name] == nil }
            guard !missing.isEmpty else { return }
            AppearancePane.draw(missing) { made in
                swatches.merge(made) { $1 }
            }
        }
    }

    private func feelPickerRow(title: String, current: String, onPick: @escaping (String) -> Void) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 3) {
                ForEach(Settings.feels, id: \.self) { mode in
                    let active = current == mode
                    Button {
                        onPick(mode)
                    } label: {
                        Text(mode)
                            .font(.system(size: 10, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.chukkiOnAccent : Color.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.07))
                            )
                    }
                    .buttonStyle(.plain)
                    .settingsCapsuleFocusRing()
                    .accessibilityLabel("\(title): \(mode)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: - Shared Stage Primitives

private struct StageDotGrid: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 22
            let dotColor = Color.primary.opacity(0.11)
            var y: CGFloat = 12
            while y < size.height {
                var x: CGFloat = 14
                while x < size.width {
                    let rect = CGRect(x: x - 1, y: y - 1, width: 2, height: 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(dotColor))
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}

private struct MiniStageWindow: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let badge: String
    let accent: Color
    let focused: Bool
    var onTitleTap: (() -> Void)?
    var onBodyTap: (() -> Void)?

    var body: some View {
        let light = colorScheme == .light
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let onTitleTap {
                    Button(action: onTitleTap) {
                        titleBarContent
                    }
                    .buttonStyle(.plain)
                    .settingsFocusRing(cornerRadius: 6)
                    .accessibilityLabel("Zoom \(title)")
                } else {
                    titleBarContent
                }
            }

            MiniWindowBody(accent: accent, lines: 3)
                .padding(8)
                .contentShape(Rectangle())
                .modifier(OptionalTapGesture(action: onBodyTap))
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: Tokens.placeholder(light: light)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    focused ? accent.opacity(0.85) : Color.primary.opacity(0.16),
                    lineWidth: focused ? 1.5 : Tokens.hairline)
        )
        .shadow(color: .black.opacity(light ? 0.12 : 0.34), radius: 8, x: 0, y: 4)
    }

    private var titleBarContent: some View {
        HStack(spacing: 5) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(badge)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.09))
                )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.05))
        .contentShape(Rectangle())
    }
}

/// Only installs `.onTapGesture` when a handler is provided so nested tour cards pass taps through to their parent.
private struct OptionalTapGesture: ViewModifier {
    let action: (() -> Void)?
    func body(content: Content) -> some View {
        if let action {
            content.onTapGesture(perform: action)
        } else {
            content
        }
    }
}

private struct MiniWindowBody: View {
    let accent: Color
    let lines: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(accent.opacity(0.24))
                .frame(height: 16)
            ForEach(0..<lines, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color.primary.opacity(idx == 0 ? 0.18 : 0.10))
                    .frame(maxWidth: idx == lines - 1 ? 90 : .infinity)
                    .frame(height: 5)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct TourActionPill: View {
    let title: String
    let symbol: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color.chukkiOnAccent : Color.primary.opacity(0.85))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(active ? Color.chukkiAccentFill : Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        active ? Color.chukkiAccentFill : Color.primary.opacity(0.12),
                        lineWidth: Tokens.hairline)
            )
        }
        .buttonStyle(.plain)
        .settingsCapsuleFocusRing()
    }
}

private struct TourFoleyPad: View {
    let title: String
    let symbol: String
    let feel: Feel
    @State private var active = false

    var body: some View {
        Button {
            previewFeedback(feel)
            if !calm {
                withAnimation(.easeOut(duration: 0.08)) { active = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.85)) { active = false }
                }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(height: 16)  // each symbol has its own height
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(active ? 0.16 : 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)
            )
            .scaleEffect(active && !calm ? 0.94 : 1.0)
        }
        .buttonStyle(.plain)
        .settingsFocusRing(cornerRadius: 8)
        .accessibilityLabel("Preview \(title) sound and haptic")
    }
}

#if HOOKS
    /// Self-check invariants for smart defaults, procedural SoundFX, 45 ms haptic cadence gate, 5-chapter onboarding,
    /// and /unslop prose cleanliness.
    func uxSoundSelfCheck() {
        assert(
            Settings.defaults["browserEngines"] as? String == "All",
            "smart default enables all supported browser engines out of the box")
        let suite = "chukki.selfcheck.uxsound"
        UserDefaults().removePersistentDomain(forName: suite)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let st = Settings(UserDefaults(suiteName: suite)!)
        assert(
            !st.bool(.introSeen) && !st.bool(.firstRunHintSeen) && st.string(.soundFX) == "Off"
                && st.string(.soundVolume) == "70" && st.string(.bgParallax) == "60" && st.string(.bgVariant) == "0"
                && st.string(.bgLightAngle).isEmpty && !st.bool(.autoRescueDRM)
                && st.bgLightAngle(for: Theme.named("Graphite")) == Theme.named("Graphite").lightAngle,
            "new settings carry their smart defaults")
        assert(
            st.set(.soundFX, "all") && st.string(.soundFX) == "All" && !st.set(.soundFX, "loud")
                && st.set(.soundVolume, "0") && st.soundVolumeLevel == 0
                && st.set(.soundVolume, 85) && st.string(.soundVolume) == "85"
                && !st.set(.soundVolume, "101") && !st.set(.soundVolume, "-5")
                && st.set(.bgParallax, "100") && st.bgParallaxLevel == 1.0 && !st.set(.bgParallax, "120")
                && st.set(.bgVariant, "7") && st.bgVariantIndex == 7 && !st.set(.bgVariant, "8")
                && st.set(.bgLightAngle, "") && st.string(.bgLightAngle).isEmpty
                && st.set(.introSeen, true) && st.bool(.introSeen)
                && st.set(.firstRunHintSeen, true) && st.bool(.firstRunHintSeen)
                && st.set(.autoRescueDRM, true) && st.bool(.autoRescueDRM),
            "new typed SettingKeys validate ranges and reject out-of-range inputs")

        // SoundFX procedural buffers: 12...85 ms, finite, de-clicked endpoints, non-clipping peak.
        for feel in [Feel.pass, .press, .snap, .change, .limit, .land] {
            let ms = SoundFX.durationMs(feel)
            assert((12.0...85.0).contains(ms), "SoundFX \(feel) duration \(ms) ms must stay within 12...85 ms")
            let pcm = SoundFX.synthesize(feel, sampleRate: 48_000)
            assert(!pcm.isEmpty && pcm.allSatisfy(\.isFinite), "SoundFX \(feel) samples must be finite")
            let peak = pcm.map { abs($0) }.max() ?? 0
            assert(peak > 0.02 && peak <= 0.56, "SoundFX \(feel) peak \(peak) must be audible and non-clipping")
            assert(pcm.first == 0 && pcm.last == 0, "SoundFX \(feel) endpoints must be zeroed against clicks")
        }

        // Haptic 45 ms cadence gate.
        assert(
            shouldEmitFeedback(now: 10.0, lastAt: -1.0)
                && !shouldEmitFeedback(now: 10.020, lastAt: 10.0)
                && !shouldEmitFeedback(now: 10.044, lastAt: 10.0)
                && shouldEmitFeedback(now: 10.046, lastAt: 10.0),
            "haptic feedback enforces 45 ms minimum cadence gate")

        // Onboarding 5-chapter state machine and persistence.
        assert(OnboardingChapter.allCases.count == 5, "tour has 5 interactive chapters")
        let tourStrings =
            OnboardingChapter.allCases.flatMap { [$0.title, $0.subtitle] } + [
                Copy.Strip.pinTip, Copy.Update.dailyNote, Copy.Pref.soundFXNote, Copy.Pref.hapticsNote,
            ]
        assert(
            tourStrings.allSatisfy { !$0.contains("\u{2014}") },
            "audited tour and settings copy contains zero em dashes")

        if let dir = ProcessInfo.processInfo.environment["TOUR_SHOTS"] {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            AppearancePane.draw(Theme.all)
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            for ch in OnboardingChapter.allCases {
                if let img = OnboardingTour.renderOnboardingPreview(chapter: ch.rawValue, dark: true),
                    let tiff = img.tiffRepresentation,
                    let rep = NSBitmapImageRep(data: tiff),
                    let png = rep.representation(using: .png, properties: [:])
                {
                    try? png.write(to: URL(fileURLWithPath: "\(dir)/tour-ch\(ch.rawValue + 1).png"))
                }
            }
            let panes: [(String, AnyView)] = [
                ("appearance", AnyView(AppearancePane())),
                ("canvas", AnyView(CanvasPane())),
                ("music", AnyView(MusicPane())),
                ("shortcuts", AnyView(ShortcutsPane())),
                ("general", AnyView(GeneralPane())),
            ]
            for (name, pane) in panes {
                let host = NSHostingView(
                    rootView: pane.formStyle(.grouped).scrollDisabled(true).frame(width: 684)
                        .fixedSize(horizontal: false, vertical: true))
                host.appearance = NSAppearance(named: .darkAqua)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                win.isReleasedWhenClosed = false
                win.contentView = host
                win.appearance = host.appearance
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds),
                    case _ = host.cacheDisplay(in: host.bounds, to: rep),
                    let png = rep.representation(using: .png, properties: [:])
                {
                    try? png.write(to: URL(fileURLWithPath: "\(dir)/settings-660-\(name).png"))
                }
                win.contentView = nil
            }
        }
    }
#endif
