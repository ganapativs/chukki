// Settings, Music: what plays and how its sound looks. Every look is drawn by the bar's own code (Equalizer.swift)
// in the colours you picked; it stands, and plays while you point at it.
import SwiftUI

struct MusicPane: View {
    @ObservedObject var s = Settings.shared
    var body: some View {
        let on = s.bool(.playBar) && s.bool(.equalizer)
        let inks = s.string(.eqColours)
        let theme = s.theme.name
        Form {
            Section {
                SettingsToggleRow(
                    title: Copy.Pref.playBar,
                    note: Copy.Pref.playNote,
                    helpBody: Copy.Pref.playHelp,
                    isOn: s.on(.playBar)
                )
                .settingsSearchAnchor("music.playBar")
                SettingsToggleRow(
                    title: Copy.Pref.equalizer,
                    note: Copy.Pref.eqNote,
                    helpBody: Copy.Pref.eqHelp,
                    isOn: s.on(.equalizer),
                    isDisabled: !s.bool(.playBar)
                )
                .settingsSearchAnchor("music.equalizer")
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRowLabel(
                        title: Copy.Pref.eqColours,
                        note: Copy.Pref.eqColoursNote,
                        helpBody: Copy.Pref.eqColoursHelp
                    )
                    Picker("", selection: s.pick(.eqColours)) {
                        ForEach(Inks.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.regular)
                    .disabled(!on)
                    .opacity(on ? 1 : 0.45)
                }
                .settingsSearchAnchor("music.eqColours")
            }
            Section {
                HStack(spacing: 10) {
                    ForEach(SmallLook.allCases, id: \.rawValue) { l in
                        LookCard(
                            name: l.rawValue, picked: s.string(.eqSmall) == l.rawValue, height: 50, look: nil,
                            small: l, key: inks + theme
                        ) {
                            haptic(.change)
                            s.set(.eqSmall, l.rawValue)
                        }
                    }
                }
                .padding(.vertical, 2)
                .disabled(!on)
                .opacity(on ? 1 : 0.4)
                .settingsSearchAnchor("music.eqSmall")
            } header: {
                HStack(spacing: 5) {
                    Text(Copy.Pref.eqSmall)
                    SettingsHelpButton(title: Copy.Pref.eqSmall, body: Copy.Pref.eqSmallHelp)
                }
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(Look.allCases, id: \.rawValue) { l in
                        LookCard(
                            name: l.rawValue, picked: s.string(.eqLook) == l.rawValue, height: 48, look: l, small: nil,
                            key: inks + theme
                        ) {
                            haptic(.change)
                            s.set(.eqLook, l.rawValue)
                        }
                    }
                }
                .padding(.vertical, 2)
                .disabled(!on)
                .opacity(on ? 1 : 0.4)
                .settingsSearchAnchor("music.eqLook")
            } header: {
                HStack(spacing: 5) {
                    Text(Copy.Pref.eqLook)
                    SettingsHelpButton(title: Copy.Pref.eqLook, body: Copy.Pref.eqLookHelp)
                }
            }
        }
    }
}

/// One look on the glass's own colour, its name under it; the ring of the theme's swatches.
struct LookCard: View {
    let name: String, picked: Bool, height: CGFloat, look: Look?, small: SmallLook?, key: String, pick: () -> Void
    @State private var over = false
    @FocusState private var focused: Bool
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.swatch, style: .continuous)
        Button(action: {
            focused = true
            pick()
        }) {
            VStack(spacing: 4) {
                LookPicture(
                    look: look, small: small, key: key,
                    plays: over && !calm && !ProcessInfo.processInfo.isLowPowerModeEnabled
                )
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(Color(nsColor: Tokens.solid(light: Settings.shared.theme.light)))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: Tokens.hairline))
                .padding(3)
                .overlay(
                    RoundedRectangle(cornerRadius: Tokens.Radius.swatch + 3, style: .continuous).strokeBorder(
                        focused && NSApp.isFullKeyboardAccessEnabled
                            ? Color.primary.opacity(0.75)
                            : picked ? Color.accentColor : Color.primary.opacity(over ? 0.25 : 0),
                        lineWidth: 2))
                Text(name)
                    .font(.system(size: Tokens.caption.size, weight: .medium))
                    .foregroundStyle(picked ? .primary : .secondary)
                    .lineLimit(1)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focused)
        .onHover { o in
            withAnimation(calm ? nil : .easeOut(duration: o ? Tokens.hoverIn : Tokens.hoverOut)) { over = o }
        }
        // the window is kept, and no exit comes on close, resign-key, or app switch
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow) === SettingsWindow.window { over = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow) === SettingsWindow.window { over = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            if let win = note.object as? NSWindow, win === SettingsWindow.window,
                !win.occlusionState.contains(.visible)
            {
                over = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            over = false
        }
        .accessibilityLabel("\(name), \(small == nil ? Copy.Pref.eqLook : Copy.Pref.eqSmall)")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

struct LookPicture: NSViewRepresentable {
    let look: Look?, small: SmallLook?, key: String, plays: Bool
    func makeNSView(context: Context) -> LookView { LookView(look, small) }
    func updateNSView(_ v: LookView, context: Context) {
        if v.key != key {
            v.key = key
            v.dress()
        }
        v.plays = plays
    }
}

/// A look without a sound: the card's graph, or a small bar with a cover and its key.
final class LookView: NSView {
    private let look: Look?, small: SmallLook?, stage = CALayer(), disc = CAGradientLayer()
    private var eq: Equalizer?, link: CADisplayLink?, last = 0.0
    var key = ""
    var plays = false {
        didSet {
            guard plays != oldValue else { return }
            eq?.play(plays)
            link?.invalidate()
            link = nil
            last = 0
            if plays {
                link = displayLink(target: self, selector: #selector(tick(_:)))
                link?.preferredFrameRateRange = Equalizer.pace(1)
                link?.add(to: .main, forMode: .common)
            }
        }
    }
    init(_ l: Look?, _ s: SmallLook?) {
        look = l
        small = s
        super.init(frame: .zero)
        wantsLayer = true
        layer!.addSublayer(stage)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    deinit {
        link?.invalidate()
        eq?.end()
    }
    @objc private func tick(_ l: CADisplayLink) {
        guard window?.occlusionState.contains(.visible) == true, !NSApp.isHidden else {
            plays = false
            return
        }
        eq?.move(Float(last == 0 ? 1.0 / 120 : min(l.timestamp - last, 0.1)), new: false)
        last = l.timestamp
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { plays = false }
    }  // the clock holds this view
    override func hitTest(_ p: NSPoint) -> NSView? { nil }  // the card's button takes the press
    func dress() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stage.sublayers?.forEach { $0.removeFromSuperlayer() }
        let light = Settings.shared.theme.light
        let ink = NSColor(white: light ? 0 : 1, alpha: 1)
        eq?.end()
        let e = Equalizer(nil, disc, ink: ink)
        eq = e
        let cover = [5, 7, 1].compactMap { Tokens.tileColours[$0].color }
        e.sample(look ?? .mirror, small ?? .bars, cover)
        if small == nil {
            e.card.frame = CGRect(x: 0, y: 0, width: Equalizer.width, height: Equalizer.height)
            stage.bounds.size = e.card.frame.size
            e.lay(1, .zero, .zero)
            stage.addSublayer(e.card)
        } else {
            let p = PlayBar.parts(0, 0, bars: small == .bars ? 1 : 0)
            stage.bounds.size = p.glass
            stage.cornerRadius = Tokens.Radius.toolbar
            stage.cornerCurve = .continuous
            stage.masksToBounds = true
            stage.backgroundColor = ink.withAlphaComponent(0.08).cgColor
            disc.colors = cover.map(\.cgColor)
            disc.startPoint = .zero
            disc.endPoint = CGPoint(x: 1, y: 1)
            disc.actions = Chrome.still("transform")
            disc.masksToBounds = true
            disc.bounds.size = p.art.size
            disc.position = CGPoint(x: p.art.midX, y: p.art.midY)
            disc.cornerRadius = small == .record ? 12 : 6
            e.mini.frame = stage.bounds
            e.lay(0, p.glass, p.mini)
            let k = Chrome.mark(
                ink.withAlphaComponent(Tokens.inkPrimary), "pause.fill", "", size: 13, weight: .semibold)
            let mark = CALayer()
            mark.contents = k
            mark.contentsGravity = .center
            mark.contentsScale = 2
            mark.frame = p.keys[1]
            [e.mini, disc, e.hole, mark].forEach(stage.addSublayer)
        }
        e.pose()
        if plays { e.play(true) }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let k = small == nil ? min((bounds.width - 16) / Equalizer.width, 1) : 1
        stage.transform = CATransform3DMakeScale(k, k, 1)
    }
}
