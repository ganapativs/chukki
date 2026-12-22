// Story-driven interactive onboarding and help tour: 5 live-physics chapters with zero text walls and zero user text
// input. Triggered automatically once permissions are granted when !introSeen (outside test hooks), offered from the
// empty-canvas card, and replayable anytime from Settings > General.
import AppKit
import Carbon.HIToolbox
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

final class OnboardingModel: ObservableObject {
    @Published var chapter: OnboardingChapter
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

    override func keyDown(with e: NSEvent) {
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

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            Settings.shared.set(.introSeen, true)
        }
    }
}

extension CanvasView {
    /// Opens the 5-chapter interactive story tour over the modal backdrop.
    func openOnboarding(chapter: OnboardingChapter = .fourDots) {
        SoundFX.warm()
        if AppearancePane.cache.isEmpty {
            AppearancePane.draw(Array(Theme.all.filter { $0.name != "Glass" }.prefix(8)))
        }
        let size = NSSize(width: 740, height: 520)
        let model = OnboardingModel(initial: chapter)
        model.onDismiss = { [weak self] in
            self?.closeModal()
        }
        let (panel, content) = glass(size, radius: Tokens.Radius.tour)
        let host = OnboardingHostView(frame: content.bounds, model: model)
        host.autoresizingMask = [.width, .height]
        let swiftUIView = NSHostingView(rootView: OnboardingTourView(model: model))
        swiftUIView.frame = host.bounds
        swiftUIView.autoresizingMask = [.width, .height]
        host.addSubview(swiftUIView)
        content.addSubview(host)

        openModal(.sheet, panel)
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
        let root = OnboardingTourView(model: model)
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
                        .accessibilityLabel("Chapter \(ch.rawValue + 1): \(ch.title)")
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
                    .fill(Color.primary.opacity(settings.theme.light ? 0.045 : 0.07))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)

                Group {
                    switch model.chapter {
                    case .fourDots:
                        FourDotsStageView(settings: settings)
                    case .fly:
                        FourFingersFlyStageView(settings: settings)
                    case .stackSplit:
                        StackSplitSnapStageView(settings: settings)
                    case .tabsMusic:
                        TabsAndMusicStageView(settings: settings)
                    case .tuned:
                        TunedForMacStageView(settings: settings)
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
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Text("\(model.chapter.rawValue + 1) of \(OnboardingChapter.allCases.count)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)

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
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.chukkiAccentFill)
                    )
                }
                .buttonStyle(.plain)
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
    @ObservedObject var settings: Settings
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
                        CGPoint(x: -206, y: -44), CGPoint(x: -26, y: -14),
                        "Design System", "Chrome", .blue
                    ),
                    (
                        CGPoint(x: 206, y: -44), CGPoint(x: 22, y: -6),
                        "API Reference", "Safari", .cyan
                    ),
                    (
                        CGPoint(x: -206, y: 44), CGPoint(x: -14, y: 16),
                        "Pull Request #42", "Firefox", .orange
                    ),
                    (
                        CGPoint(x: 206, y: 44), CGPoint(x: 28, y: 12),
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
                            .scaleEffect(pulse ? 1.25 : 0.8)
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
                .overlay(alignment: .bottom) {
                    Text(organized ? "Click to scatter & pull back" : "Click to gather onto desk")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .offset(y: 34)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                haptic(organized ? .press : .land)
                tourAnimate(response: 0.34, damping: 0.84) {
                    organized.toggle()
                    pulse = organized
                }
            }

            // Live interactive Installed Browser Selector pills
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Active browsers on your desk")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(limitWarning ? Copy.Pref.browsersKeepOne : "Smart default: all installed browsers ready")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(limitWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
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
                                    .padding(.horizontal, 8)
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
                                .accessibilityLabel("\(b.fullName), \(isOn ? "enabled" : "disabled")")
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Chapter 2: "Four fingers to fly."

private struct FourFingersFlyStageView: View {
    @ObservedObject var settings: Settings

    private enum CameraMode: Equatable {
        case overview
        case nearFull(Int)
        case edgeFocus(Int)
    }

    @State private var mode: CameraMode = .overview
    @State private var hoveredIndex: Int? = 0
    @State private var pinchZoomed = false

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

    var body: some View {
        let modPrefix = settings.withCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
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
                            .fill(Color(nsColor: Tokens.placeholder(light: settings.theme.light)))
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
                            : inNear ? 0.72 : (pinchZoomed ? 1.12 : 0.94)
                        let offset: CGPoint =
                            isTarget
                            ? .zero
                            : inNear
                                ? CGPoint(x: c.pos.x * 1.45, y: c.pos.y * 1.45)
                                : CGPoint(
                                    x: c.pos.x * (pinchZoomed ? 1.12 : 1.0),
                                    y: c.pos.y * (pinchZoomed ? 1.12 : 1.0))

                        MiniStageWindow(
                            title: c.title,
                            badge: "\(modPrefix)\(c.cap)",
                            accent: c.accent,
                            focused: isTarget || (mode == .overview && hoveredIndex == i)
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
                        .onTapGesture {
                            if isTarget {
                                haptic(.change)
                                tourAnimate(response: 0.22, damping: 0.95) { mode = .overview }
                            } else {
                                haptic(.change)
                                tourAnimate(response: 0.22, damping: 0.95) { mode = .nearFull(i) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .gesture(
                MagnificationGesture()
                    .onEnded { val in
                        haptic(.snap)
                        tourAnimate(response: 0.22, damping: 0.92) {
                            if val > 1.15 {
                                mode = .nearFull(activeIdx)
                            } else if val < 0.88 {
                                mode = .overview
                                pinchZoomed = false
                            }
                        }
                    }
            )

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
                    haptic(.change)
                    tourAnimate(response: 0.22, damping: 0.95) {
                        if case .overview = mode {
                            mode = .nearFull(activeIdx)
                        } else {
                            mode = .overview
                        }
                    }
                }

                TourActionPill(
                    title: "Pinch Zoom",
                    symbol: "hand.pinch",
                    active: pinchZoomed && mode == .overview
                ) {
                    haptic(.snap)
                    tourAnimate(response: 0.22, damping: 0.90) {
                        mode = .overview
                        pinchZoomed.toggle()
                    }
                }

                TourActionPill(
                    title: "Edge-to-Edge Focus \u{00B7} \(modPrefix)\u{21A9}",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    active: {
                        if case .edgeFocus = mode { return true }
                        return false
                    }()
                ) {
                    let idx = activeIdx
                    if case .edgeFocus = mode {
                        haptic(.change)
                        tourAnimate(response: 0.24, damping: 0.94) { mode = .nearFull(idx) }
                    } else {
                        haptic(.land)
                        tourAnimate(response: 0.24, damping: 0.94) { mode = .edgeFocus(idx) }
                    }
                }
            }
        }
    }
}

// MARK: - Chapter 3: "Stack, split, and snap."

private struct StackSplitSnapStageView: View {
    @ObservedObject var settings: Settings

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
        let modPrefix = settings.withCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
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
                        .frame(width: formation == .fanned ? 186 : 196, height: 112)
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
                        .onTapGesture {
                            if formation == .stacked {
                                haptic(.change)
                                tourAnimate(response: 0.26, damping: 0.88) { formation = .fanned }
                            } else if formation == .fanned {
                                haptic(.land)
                                tourAnimate(response: 0.24, damping: 0.84) { formation = .stacked }
                            } else {
                                haptic(.land)
                                tourAnimate(response: 0.26, damping: 0.80) { formation = .stacked }
                            }
                        }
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
                    title: "50/50 Split \u{00B7} \(modPrefix)D",
                    symbol: "rectangle.split.2x1",
                    active: {
                        if case .split = formation { return true }
                        return false
                    }()
                ) {
                    haptic(.snap)
                    tourAnimate(response: 0.26, damping: 0.90) {
                        if case .split(let wide) = formation {
                            formation = .split(wideLeft: !wide)
                        } else {
                            formation = .split(wideLeft: false)
                        }
                    }
                }
                TourActionPill(
                    title: "Arrange \u{00B7} \(modPrefix)G",
                    symbol: "wand.and.rays",
                    active: formation == .arranged
                ) {
                    haptic(.change)
                    tourAnimate(response: 0.28, damping: 0.90) { formation = .arranged }
                }
            }
        }
    }

    private func cardPosition(index: Int) -> CGPoint {
        switch formation {
        case .arranged:
            return [CGPoint(x: -185, y: -6), CGPoint(x: 0, y: 8), CGPoint(x: 185, y: -6)][index]
        case .stacked:
            return CGPoint(x: CGFloat(index) * 14, y: CGFloat(index) * 10)
        case .fanned:
            return [CGPoint(x: -202, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 202, y: 0)][index]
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

private struct TabsAndMusicStageView: View {
    @ObservedObject var settings: Settings
    @State private var scope: SwitcherScope = .all
    @State private var pickedRow = 0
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
        switch scope {
        case .all: allRows
        case .windows: allRows.filter { !$0.isTab }
        case .tabs: allRows.filter(\.isTab)
        }
    }

    var body: some View {
        let modPrefix = settings.withCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
        let eqLook = settings.string(.eqLook)

        HStack(spacing: 12) {
            // Left: Interactive miniature Ctrl+Opt+K Tab-Scoped Spotlight
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Search windows or tabs")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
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
                    }
                }

                VStack(spacing: 4) {
                    ForEach(Array(visibleRows.enumerated()), id: \.element.id) { idx, row in
                        let selected = idx == min(pickedRow, max(visibleRows.count - 1, 0))
                        Button {
                            haptic(.pass)
                            tourAnimate(response: 0.18, damping: 0.95) { pickedRow = idx }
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
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.chukkiAccentFill : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: Tokens.placeholder(light: settings.theme.light)).opacity(0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)
            )

            // Right: Floating PiP corner flick stage + Live Animated Equalizer PlayBar
            VStack(spacing: 10) {
                // Mini corner-flick PiP stage
                ZStack(alignment: pipAlignment) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: Tokens.placeholder(light: settings.theme.light)).opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: Tokens.hairline)
                        )
                    Text("Click PiP to snap corners")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Button {
                        haptic(.snap)
                        tourAnimate(response: Tokens.miniThrow.response, damping: Tokens.miniThrow.damping) {
                            pipCorner = (pipCorner + 1) % 4
                        }
                    } label: {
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
                        .frame(width: 126)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(.regularMaterial)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .accessibilityLabel("Snap floating video to next corner")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Live Equalizer PlayBar card
                VStack(spacing: 8) {
                    TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: calm || !isPlaying)) { ctx in
                        let t = calm || !isPlaying ? 0.0 : ctx.date.timeIntervalSinceReferenceDate
                        HStack(alignment: .center, spacing: 3) {
                            ForEach(0..<22, id: \.self) { bar in
                                let wave =
                                    isPlaying && !calm
                                    ? 0.28 + 0.72
                                        * abs(sin(t * 4.2 + Double(bar) * 0.48) * cos(t * 2.3 - Double(bar) * 0.21))
                                    : 0.16
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [.pink, .orange, .cyan],
                                            startPoint: .bottom,
                                            endPoint: .top)
                                    )
                                    .frame(width: 5, height: max(4, CGFloat(wave) * 32))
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
                            Text("Live Equalizer \u{00B7} \(eqLook)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            let choices = ["Mirror", "Lamps", "Ribbons"]
                            let next = choices[((choices.firstIndex(of: eqLook) ?? -1) + 1) % choices.count]
                            haptic(.change)
                            settings.set(.eqLook, next)
                        } label: {
                            Text(eqLook)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.primary.opacity(0.09)))
                        }
                        .buttonStyle(.plain)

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
                        .accessibilityLabel(isPlaying ? "Pause sample equalizer" : "Play sample equalizer")
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: Tokens.placeholder(light: settings.theme.light)).opacity(0.88))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline)
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @State private var swatches: [String: NSImage] = AppearancePane.cache

    private var samplerThemes: [Theme] {
        let preferred = ["Graphite", "Blueprint", "Dusk", "Ember", "Topo", "Paper"]
        var picked = preferred.compactMap { name in Theme.all.first { $0.name == name } }
        for t in Theme.all where picked.count < 6 && !picked.contains(where: { $0.name == t.name }) {
            picked.append(t)
        }
        return Array(picked.prefix(6))
    }

    var body: some View {
        let currentTheme = settings.theme.name
        let feelMode = settings.string(.soundFX)
        let modPrefix = settings.withCommand ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"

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
                                .frame(height: 52)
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
                    }
                }
            }

            Divider().opacity(0.5)

            // 2. Haptics & Foley Feel Pad + 3. Shortcut Modifier Badge side by side
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Haptics and sound")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 3) {
                            ForEach(Settings.feels, id: \.self) { mode in
                                let active = feelMode == mode
                                Button {
                                    settings.set(.haptics, mode)
                                    settings.set(.soundFX, mode)
                                    if mode != "Off" {
                                        previewFeedback(mode == "All" ? .land : .snap)
                                    }
                                } label: {
                                    Text(mode)
                                        .font(.system(size: 10, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Color.chukkiOnAccent : Color.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            Capsule().fill(
                                                active ? Color.chukkiAccentFill : Color.primary.opacity(0.07))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("Global shortcut keys")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Button {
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
                                Text(settings.withCommand ? "VoiceOver safe" : "Control-Option")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("Click to switch modifier")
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

                    HStack(spacing: 10) {
                        Text("\(modPrefix)K Search")
                        Text("\(modPrefix)/ Shortcuts")
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(width: 224, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
        }
        .onAppear {
            AppearancePane.draw(samplerThemes) { made in
                swatches.merge(made) { $1 }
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
    let title: String
    let badge: String
    let accent: Color
    let focused: Bool

    var body: some View {
        let light = Settings.shared.theme.light
        VStack(alignment: .leading, spacing: 0) {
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

            MiniWindowBody(accent: accent, lines: 3)
                .padding(8)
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
            !st.bool(.introSeen) && st.string(.soundFX) == "Snaps" && st.string(.soundVolume) == "70"
                && st.string(.bgParallax) == "60" && st.string(.bgVariant) == "0"
                && st.string(.bgLightAngle).isEmpty && !st.bool(.autoRescueDRM)
                && st.bgLightAngle(for: Theme.named("Monolith")) == Theme.named("Monolith").lightAngle,
            "new settings carry their smart defaults")
        assert(
            st.set(.soundFX, "all") && st.string(.soundFX) == "All" && !st.set(.soundFX, "loud")
                && st.set(.soundVolume, "0") && st.soundVolumeLevel == 0
                && st.set(.soundVolume, 85) && st.string(.soundVolume) == "85"
                && !st.set(.soundVolume, "101") && !st.set(.soundVolume, "-5")
                && st.set(.bgParallax, "100") && st.bgParallaxLevel == 1.0 && !st.set(.bgParallax, "120")
                && st.set(.bgVariant, "7") && st.bgVariantIndex == 7 && !st.set(.bgVariant, "8")
                && st.set(.bgLightAngle, "305") && st.bgLightAngle(for: Theme.named("Thar")) == 305
                && st.set(.bgLightAngle, 45) && st.string(.bgLightAngle) == "45"
                && !st.set(.bgLightAngle, "361") && !st.set(.bgLightAngle, "-1")
                && st.set(.bgLightAngle, "") && st.string(.bgLightAngle).isEmpty
                && st.bgLightAngle(for: Theme.named("Thar")) == Theme.named("Thar").lightAngle
                && st.set(.introSeen, true) && st.bool(.introSeen)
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
