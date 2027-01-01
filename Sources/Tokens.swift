// Tokens: the colour, type, spacing, radius and motion values of DESIGN.md section 1, as plain constants. Change a
// value here, not at the place that uses it.
import AppKit

/// a laid over b at strength t, in sRGB (NSColor.blended mixes in a calibrated space: 10% off on dark teal,
/// measured by the contrast check).
func mix(_ a: NSColor, over b: NSColor, _ t: CGFloat) -> NSColor {
    let x = a.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    let y = b.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    return NSColor(
        srgbRed: x.redComponent * t + y.redComponent * (1 - t),
        green: x.greenComponent * t + y.greenComponent * (1 - t), blue: x.blueComponent * t + y.blueComponent * (1 - t),
        alpha: 1)
}
func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255,
        alpha: a)
}

// The three accessibility settings of System Settings > Accessibility > Display. Read when a theme is applied and
// at their change notification, never per frame.
var highContrast: Bool { SystemPrefsCache.increaseContrast }
var solidMaterials: Bool { SystemPrefsCache.reduceTransparency }
// Reduce motion, and this app's own switch for it, is `calm` (Geometry.swift).

enum Tokens {
    // Colour. Ink is the theme's (Theme.ink) at these strengths. A light theme needs more ink for the same
    // contrast; Increase Contrast lifts tertiary to secondary. Every strength is 4.5:1 or better on every
    // theme's lightest surface: selfCheck computes it (inkContrastCheck), so a later change cannot break it.
    static let inkPrimary: CGFloat = 0.92
    static func inks(light: Bool) -> (secondary: CGFloat, tertiary: CGFloat) {
        light ? (0.72, highContrast ? 0.72 : 0.66) : (0.62, highContrast ? 0.62 : 0.58)
    }
    static var inkSecondary: CGFloat { inks(light: Settings.shared.theme.light).secondary }
    static var inkTertiary: CGFloat { inks(light: Settings.shared.theme.light).tertiary }
    /// The strength of text that stands on the canvas itself. On glass it is the strongest: the picture is only as dark
    /// as that needs (Backgrounds.glass).
    static func onCanvas(_ a: CGFloat) -> CGFloat { Settings.shared.finish == .sharp ? a : inkPrimary }
    /// The least tint of a see-through window, whose names can lie over a white page; they have a soft shade too (halo).
    static let glassTint: CGFloat = 0.35
    static var keyCapFill: CGFloat { highContrast ? 0.22 : 0.10 }  // of the ink
    static let scrim = NSColor(white: 0, alpha: 0.35)
    /// A window that has no picture yet (placeholder, state card ghost, a tile before its first picture), and
    /// the text on it: dark on the dark themes, light on Paper.
    static func placeholder(light: Bool) -> NSColor { light ? hex(0xE4E3DF) : hex(0x1A1A1D) }
    static func placeholderInk(light: Bool) -> NSColor { NSColor(white: light ? 0 : 1, alpha: 0.62) }
    /// underEdge: the 1 pt edge of a card under a stack's top, of the ink. mapColour: a coloured window's block
    /// on the map. shade: the theme's base colour over the blurred windows behind an open stack (selfCheck:
    /// text on it is 4.5:1 over any page). monogram: the fill of a profile's letter circle (strip, switcher),
    /// of the ink. stateIcon: the symbol in a state card's ghost window, of the placeholder ink. well: the
    /// square under a first-run row's symbol. previewEdge: the switcher's preview.
    static let underEdge: CGFloat = 0.22, mapColour: CGFloat = 0.85, shade: CGFloat = 0.80, monogram: CGFloat = 0.14,
        stateIcon: CGFloat = 0.58, well: CGFloat = 0.08, previewEdge: CGFloat = 0.12
    /// The new-window placeholder's skeleton (Loader.swift), of white (Paper: black): title band, its 3 dots,
    /// toolbar band, address field, progress track, the accent sweep on the track, the letter circle in the
    /// middle. sweepPeriod: one pass of the sweep, in seconds.
    enum Skeleton {
        static let band: CGFloat = 0.04, dots: CGFloat = 0.14, bar: CGFloat = 0.025, field: CGFloat = 0.06,
            track: CGFloat = 0.04, sweep: CGFloat = 0.9, mark: CGFloat = 0.10, sweepPeriod = 1.2
    }
    /// Over the modal blur: black 0.30 (Paper 0.10), so the panel reads as the one thing in focus.
    static func veil(light: Bool) -> NSColor { NSColor(white: 0, alpha: light ? 0.10 : 0.30) }
    /// Pre-live launch ("waking") veil over a static launch placeholder before its live stream lands.
    static func wakingVeil(light: Bool) -> CGFloat {
        light ? 0.16 : 0.30
    }
    /// The light on the bottom edge of a window that is not live yet (Loader.swift, wakeLine): screen points, and the
    /// white of the track it runs on.
    enum WakeLine { static let height: CGFloat = 4, track: CGFloat = 0.22 }
    static var accent: NSColor { .controlAccentColor }  // rings, lines and marks: no text sits on it
    /// The fill under text that must read on the accent (the key cap of the tile with the keyboard, the
    /// switcher's pick, the guides' gap label). White on controlAccentColor is 4.0:1 on blue and 1.5:1 on
    /// yellow; the system's selected-content colour is made for white text. Resolved for the view's appearance.
    static func accentFill(_ v: NSView) -> CGColor {
        var c = NSColor.selectedContentBackgroundColor.cgColor
        v.effectiveAppearance.performAsCurrentDrawingAppearance { c = NSColor.selectedContentBackgroundColor.cgColor }
        return c
    }
    static func onAccent(_ v: NSView) -> CGColor {
        var c = NSColor.white.cgColor
        v.effectiveAppearance.performAsCurrentDrawingAppearance {
            c = NSColor.alternateSelectedControlTextColor.cgColor
        }
        return c
    }
    /// Destructive icon/pill ink (>= 4.5:1 even over composited danger pill + context card on dark and light glass)
    /// and destructive button fill paired with pure white text (5.1:1 dark / 5.6:1 light).
    static func danger(light: Bool) -> NSColor { light ? hex(0xA61C1C) : hex(0xFF7870) }
    static func dangerFill(light: Bool) -> NSColor { light ? hex(0xC62828) : hex(0xCE302A) }
    /// A window's colours: the names in the menu and in UserDefaults, and one set for the dark themes, one for
    /// Paper. Every colour is 3:1 or better on its canvas, and text on it 4.5:1 (selfCheck).
    static var tileColours: [(name: String, color: NSColor?)] {
        Settings.shared.theme.light ? paperColours : darkColours
    }
    static func tileColour(named name: String) -> NSColor? {
        tileColours.first { $0.name == name }?.color
    }
    /// WCAG AA (>= 4.5:1) semantic text ink for tinted pills/badges on Graphite and Paper glass.
    static func semanticText(named name: String, light: Bool) -> NSColor {
        if light {
            switch name {
            case "Orange": return hex(0x7D3A00)
            case "Green": return hex(0x075C2E)
            case "Blue": return hex(0x05547A)
            default: return paperColours.first { $0.name == name }?.color ?? accent
            }
        }
        return darkColours.first { $0.name == name }?.color ?? accent
    }
    /// Floating HUD surface fill (Split seam pills, Wipe Compare pills, Quick Peek strip, Cutout bar, Watch badge).
    static func hudFill(light: Bool, alphaLight: CGFloat = 0.94, alphaDark: CGFloat = 0.92) -> NSColor {
        solidMaterials ? solid(light: light) : (light ? hex(0xFAFAF8, alphaLight) : hex(0x1C1C1F, alphaDark))
    }
    static let darkColours = palette([0xF65A5C, 0xFA9A1E, 0xF7E05A, 0x2CC76F, 0x7DF0E0, 0x7FB5FF, 0xBC69F2, 0xFF8CC8]),
        paperColours = palette([0xC01A3A, 0xB85A08, 0x9A8600, 0x12934F, 0x0B7068, 0x0A86B8, 0x6A2BC4, 0xDE3F95])
    private static func palette(_ c: [UInt32]) -> [(name: String, color: NSColor?)] {
        zip(["Red", "Orange", "Yellow", "Green", "Mint", "Blue", "Purple", "Pink"], c).map { ($0, hex($1)) } + [
            ("None", nil)
        ]
    }
    /// A coloured window, in screen points: its edge, and its ring while it has the keyboard. capTint: the
    /// colour's part in the key cap of one without it.
    static let colourEdge: CGFloat = 2, colourRing: CGFloat = 3, capTint: CGFloat = 0.24
    /// Reduce Transparency: the glass of the toolbar and the map becomes this solid colour.
    static func solid(light: Bool) -> NSColor { light ? hex(0xECECEA) : hex(0x1C1C1F) }
    static var focusRing: CGFloat { highContrast ? 2.5 : 1.5 }

    // Type: system font, tabular numbers. (size, weight, tracking)
    typealias Face = (size: CGFloat, weight: NSFont.Weight, tracking: CGFloat)
    static let switcherField: Face = (20, .regular, -0.3), emptyTitle: Face = (22, .semibold, -0.4),
        body: Face = (13, .regular, 0), pill: Face = (13, .medium, 0), sheetTitle: Face = (17, .semibold, -0.2),
        sheetHead: Face = (11, .semibold, 0.3), songTitle: Face = (15, .semibold, 0),
        nameStrip: Face = (12, .medium, 0), keyCap: Face = (11, .semibold, 0), caption: Face = (11, .regular, 0),
        badge: Face = (10, .semibold, 0),
        monoLetter: Face = (10, .semibold, 0), loaderMonogram: Face = (24, .semibold, 0)
    static func font(_ f: Face) -> NSFont { .monospacedDigitSystemFont(ofSize: f.size, weight: f.weight) }

    // Spacing and radii (continuous corners), in points.
    enum Radius {
        static let keyCap: CGFloat = 5, button: CGFloat = 8, tile: CGFloat = 10, switcher: CGFloat = 16,
            sheet: CGFloat = 20, map: CGFloat = 20, toolbar: CGFloat = 18, swatch: CGFloat = 10, mapBlock: CGFloat = 2,
            tour: CGFloat = 22
    }
    /// fillGap: between the windows of Fill Screen, and what a stack leaves free beside it. fanGap, fanAir:
    /// between the cards of an open stack, and round them, where a click closes it. shadeBlur: in screen
    /// points. pileSnug: how much of its spread a stack gets in Fill Screen.
    static let fillGap: CGFloat = 24, fanGap: CGFloat = 32, fanAir: CGFloat = 56, shadeBlur: CGFloat = 14,
        pileSnug: CGFloat = 0.6
    static let hairline: CGFloat = 0.5  // glass edges, tile edges in Settings swatches

    // Motion. A spring is (response in s, damping); Core Animation's bounce is 1 - damping.
    typealias Spring = (response: Double, damping: Double)
    // A click or a key has no momentum to carry, so fan and gather barely overshoot. The 0.72 bounce is kept
    // for a drop after a drag (pileStack) and for the cards' turn as they are dealt (pileTurn). A hover
    // (pilePeek) and the badge (badgePop) have no momentum either: 0.9 and 0.8.
    static let tileAppear: Spring = (0.18, 0.92), pileFan: Spring = (0.18, 0.94), pileGather: Spring = (0.16, 0.92),
        pileStack: Spring = (0.26, 0.72), pileTurn: Spring = (0.26, 0.78),
        snapRelease: Spring = (0.13, 0.95), pilePeek: Spring = (0.16, 0.95), arrange: Spring = (0.20, 0.94),
        panelOpen: Spring = (0.15, 1.0), pressBack: Spring = (0.12, 1.0), badgePop: Spring = (0.2, 0.8),
        miniMove: Spring = (0.26, 1.0), miniThrow: Spring = (0.32, 0.8),
        tourStep: Spring = (0.28, 0.92), tourCard: Spring = (0.32, 0.86)
    /// Minimum gap between emitted haptic/foley events so rapid drags or scrubs never buzz-spam the trackpad.
    static let hapticCadence = 0.045
    /// The display link ticks on, with no work, this long after the view comes to rest. Paused at once, the
    /// ProMotion screen fell to 48 Hz and the next move got one frame of 21 ms about 100 ms in: 1 zoom in 4. In
    /// a bare test app, a layer moved in 450 ms bursts 1.5 s apart: 6 of 40 bursts late with the link paused
    /// between, 1 of 40 with it running. Zoom outs: 9 of 29 late with the link paused before, 2 of 30 with it
    /// held.
    static let linkHold = 4.5
    /// The canvas left the screen: its streams slow down and the lids come on after this long.
    static let awayWait = 1.5
    /// A window with a new size or place stays uncovered on the hidden display this long: Chrome paints it.
    static let paintWait = 3.0
    // blocks: a window comes in and goes as square blocks in a diagonal wave (Loader.swift, blocks). In: 0.18 s
    // sweep + 0.12 s per block. Out: 0.12 + 0.08. A block is blockSize screen points at any zoom, a tile has at
    // most blockMost blocks; more than blockRuns reveals at once, or a tile off the screen, fade in (calmFade).
    static let blockIn = (sweep: 0.18, cell: 0.12), blockOut = (sweep: 0.12, cell: 0.08), blockSize: CGFloat = 28,
        blockMost: CGFloat = 900, blockRuns = 2
    /// A length of motion. With motion off (calm) it is 1 ms, gone by the next frame: 0 would be Core
    /// Animation's own 0.25 s.
    static func time(_ s: Double) -> Double { calm ? 0.001 : s }
    static var tileAppearFade: Double { time(0.08) }
    static var hoverIn: Double { time(0.001) }
    static var hoverReveal: Double { time(0.065) }
    static var hoverOut: Double { time(0.10) }
    static var tileClose: Double { time(0.12) }
    static var focusRingFade: Double { time(0.001) }
    static var ringEase: Double { time(0.075) }
    static let uiEaseOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    static var panelClose: Double { time(0.09) }
    static var barOut: Double { time(0.10) }
    static var barIn: Double { time(0.13) }
    static var backdropIn: Double { time(0.09) }
    static var backdropOut: Double { time(0.08) }
    static var press: Double { time(0.035) }
    static var guideIn: Double { time(0.001) }
    static var guideOut: Double { time(0.09) }
    static var themeChange: Double { time(0.18) }
    static var calmFade: Double { time(0.12) }  // the short fade: a tile off the screen, the clock's follow
    static var launchReveal: Double { time(0.16) }  // unified Frame-0 workspace restore fade-in
    static var wakeFade: Double { time(0.14) }  // the light on a waking window goes
    static var wakeLift: Double { time(0.32) }  // and its dim lifts: the lights come on
    // The launch pill (LaunchPill.swift): the ring's step, the tick in it, and how long it stays then
    static var pillStep: Double { time(0.3) }
    static var pillTick: Double { time(0.2) }
    static let pillStay = 0.9
    // Hide Contents (Conceal.swift): out over the window, and back to the point you pressed
    static var frostIn: Double { time(0.4) }
    static var frostOut: Double { time(0.32) }
    /// Quick to leave, long to settle, as a sheet of the system: a page's film and the frost, which cross a window. On
    /// easeOut the frost was over it in 80 ms and nobody saw it come.
    static let settle = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
    static var unveil: Double { time(0.18) }
    static var stripHide: Double { time(0.05) }
    static var lift: Double { time(0.06) }  // a tile in the hand, the tile it will stack on
    static var stripChange: Double { time(0.10) }  // a new name or colour on the strip
    static var fanDimIn: Double { time(0.14) }  // the windows outside an open stack
    static var fanDimOut: Double { time(0.2) }
    // the pour does not run with motion off; peekWait: the stack peek, a wait and no motion
    static let pour = 0.36, peekWait = 0.25
    /// The ripple of a click on the empty canvas (DESIGN.md 12, item 7): the mesh within `radius` points cut
    /// into `rings` rings of 15 points. Each goes out up to `push` points, but no more than `stretch` of its
    /// own radius, and back in `ring` seconds, `gap` seconds after the ring inside it (0.6 s in all). 5 points
    /// of push were too weak to see. lightSpread: the new light's circle from the click over the old picture.
    enum Ripple {
        static let rings = 12, ring = 0.42, gap = 0.016, radius: CGFloat = 180, push: CGFloat = 10,
            stretch: CGFloat = 0.1
    }
    static let lightSpread = 0.45
    /// The spread's curve: a soft start (slope 0.8), so the circle grows from the click and does not pop open;
    /// then it settles.
    static let lightCurve = CAMediaTimingFunction(controlPoints: 0.25, 0.2, 0.1, 1)
    /// Stagger: this far apart, but a whole wave never takes more than staggerSpan (30 tiles at 8 ms would be
    /// 232 ms). delay(i, n) = i * min(step, span / n).
    static let staggerFan = 0.01, staggerGather = 0.01, staggerArrange = 0.008, staggerSpan = 0.06
    static func stagger(_ i: Int, _ n: Int, _ step: Double) -> Double {
        Double(i) * min(step, staggerSpan / Double(max(n, 1)))
    }

    /// The camera: one recipe for every move of the view that your hand does not make (DESIGN.md, motion
    /// table). See Fly (Geometry.swift).
    enum Flight {
        /// Response by distance D (screen points at the larger zoom, W = view width; D' = max(D, 0.6 W
        /// |log2 zoom ratio|)): r = 0.2 + 0.04 log2(D' / 1.2 W), 0.2 to 0.24 s. Damping 0.95, not 1: it
        /// goes past its end by 0.007% of the way (0.1 point in 1700) and lands 17% sooner. The pointer and
        /// the keyboard go in at the landing. A response of 0.3 to 0.36 reached 95% after 204 to 270 ms,
        /// which felt slow; 0.26 read as a cut. A neighbour jump (D about 1.07 W): 90% of the way in 107 ms
        /// (calculated).
        static let response: CGFloat = 0.16, perDoubling: CGFloat = 0.035, responseMax: CGFloat = 0.215,
            damping: CGFloat = 0.955
        /// The arc: flights over 1.2 W with a zoom change under 2x dip their zoom by max(0.4, 1.2 W / D)
        /// mid-way, on sin(pi p), p = part of the way.
        static let arcFrom: CGFloat = 1.2, arcDepth: CGFloat = 0.4
        /// The dim of the other tiles: to 0.72 in 90 ms, long flights only (the ones that arc or travel
        /// over 1.2 W); back in 120 ms from 95% of the way. Cubic ease-out both ways.
        static let dim: CGFloat = 0.28, dimIn = 0.09, dimOut = 0.12, liftAt: CGFloat = 0.95
        /// A zoom past its limit springs back with this response (critically damped). The rubber band: at
        /// most ln 1.25 past a limit, at 0.55 of your hand's speed and less.
        static let settle: CGFloat = 0.16, band: CGFloat = log(1.25), bandGive: CGFloat = 0.55
        /// Let go of a drag above 150 points a second: the view coasts on and slows as e^(-2 t) (Apple's
        /// 0.998 per ms). A pinch let go above 0.8 ln zoom a second coasts 0.12 s of its speed further
        /// (decay rate 1 / 0.12).
        static let panDecay: CGFloat = 2, flickPan: CGFloat = 150, zoomCoast: CGFloat = 0.12, flickZoom: CGFloat = 0.8
    }
    /// A render-server spring on `key`. Motion off: at its end by the next frame.
    static func spring(_ key: String, _ s: Spring) -> CABasicAnimation {
        if calm {
            let a = CABasicAnimation(keyPath: key)
            a.duration = calmFade
            a.timingFunction = easeOut
            return a
        }
        let a = CASpringAnimation(perceptualDuration: s.response, bounce: 1 - s.damping)
        a.keyPath = key
        a.duration = a.settlingDuration  // else Core Animation cuts the spring at its default 0.25 s
        return a
    }
}

/// WCAG contrast of `ink` at strength `a` laid over `bg` (both sRGB, bg opaque). 4.5 for text, 3 for large text and
/// marks.
func contrast(_ ink: NSColor, _ a: CGFloat, on bg: NSColor) -> CGFloat {
    func lum(_ c: [CGFloat]) -> CGFloat {
        let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }
    let f = ink.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    let b = bg.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    let back = [b.redComponent, b.greenComponent, b.blueComponent]
    let fore = [f.redComponent, f.greenComponent, f.blueComponent].enumerated().map { $1 * a + back[$0] * (1 - a) }
    let x = lum(fore)
    let y = lum(back)
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}
