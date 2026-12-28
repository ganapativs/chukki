// Themes: 13 built-in studio canvases across Minimal, Craft, and Light categories, plus user-imported custom images
// (`ThemeCategory.custom`). Each theme exposes an explicit capability truth table so Settings never shows controls
// that do not apply to the active canvas.
import AppKit

enum GridStyle: String, CaseIterable {
    case dots = "Dots"
    case lines = "Lines"
    case off = "Off"
}

/// How a theme that shows a picture shows it: as it is, or as glass (Backgrounds.glass).
enum Finish: String, CaseIterable {
    case sharp = "Sharp"
    case clear = "Clear"
    case frosted = "Frosted"
}

/// Visual family of a theme so the Settings gallery can filter or group canvases without string matching.
enum ThemeCategory: String, CaseIterable, Equatable {
    case minimal
    case craft
    case light
    case custom = "Your Images"

    var displayName: String {
        switch self {
        case .minimal: return "Minimal"
        case .craft: return "Craft"
        case .light: return "Light"
        case .custom: return rawValue
        }
    }
}

/// Persisted metadata for one user-imported custom background stored by `CustomWallStore`.
struct CustomWallEntry: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let light: Bool
    let baseHex: String
    let createdAt: Double
    let pixelWidth: Int
    let pixelHeight: Int
}

/// "#2B1763" as a colour, and back. nil: not one.
func colour(_ s: String) -> NSColor? {
    s.hasPrefix("#") && s.count == 7 ? UInt32(s.dropFirst(), radix: 16).map { hex($0) } : nil
}
func hexText(_ c: NSColor) -> String {
    let b = Backgrounds.bytes(c)
    return String(format: "#%02X%02X%02X", b.0, b.1, b.2)
}

/// The Dusk gradient: 3 colours and an angle in degrees (0 = up, 90 = right, as in CSS). Kept as text,
/// "#2B1763,#102A52,#07070A,135".
struct Gradient: Equatable {
    var colors: [NSColor], angle: CGFloat
    static let dusk = Gradient(colors: [hex(0x2B1763), hex(0x102A52), hex(0x07070A)], angle: 135)
    init(colors: [NSColor], angle: CGFloat) {
        self.colors = colors
        self.angle = angle
    }
    /// Anything that does not parse gives Dusk's own values.
    init(_ text: String) { self = Gradient.parse(text) ?? .dusk }
    static func parse(_ text: String) -> Gradient? {
        let p = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let c = p.prefix(3).compactMap(colour)
        guard c.count == 3, p.count == 4, let a = Double(p[3]), a.isFinite else { return nil }
        let wrapped = CGFloat(a).truncatingRemainder(dividingBy: 360)
        return Gradient(colors: c, angle: wrapped < 0 ? wrapped + 360 : wrapped)
    }
    var text: String {
        let deg = angle.isFinite ? Int(angle.rounded()) : 135
        return colors.map(hexText).joined(separator: ",") + ",\(deg)"
    }
    /// As it is drawn: colours that Dusk's white text cannot be read on go towards black in steps of a tenth
    /// (Theme.wearing). The wells show your own.
    var shown: Gradient {
        let dark = (0...10).lazy.map { k in
            Gradient(colors: colors.map { mix(.black, over: $0, CGFloat(k) / 10) }, angle: angle)
        }
        return dark.first {
            $0.colors.allSatisfy { contrast(.white, Tokens.inks(light: false).tertiary, on: $0) >= 4.5 }
        } ?? .dusk
    }
    /// Start and end of the axis in a unit square with y up (Core Animation's space on the Mac).
    var points: (CGPoint, CGPoint) {
        let r = angle * .pi / 180
        let d = CGPoint(x: sin(r) / 2, y: cos(r) / 2)
        return (CGPoint(x: 0.5 - d.x, y: 0.5 - d.y), CGPoint(x: 0.5 + d.x, y: 0.5 + d.y))
    }
}

/// A texture is one small tile drawn once (Backgrounds.tile) and repeated by a replicator layer, fixed to the
/// window, over the theme's light: Topo's contour lines, Wave's fans. color and alpha: the tile's ink and its
/// strength.
enum Texture {
    case contours, waves
    static let scale: CGFloat = 2  // pixels per point: the lines stay sharp
}

/// One soft spot of colour of a mesh: its centre and radius in parts of the window (the radius of its width).
struct Blob {
    var color: NSColor
    let x, y, r: CGFloat
    init(_ c: UInt32, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        color = hex(c)
        self.x = x
        self.y = y
        self.r = r
    }
    init(color: NSColor, x: CGFloat, y: CGFloat, r: CGFloat) {
        self.color = color
        self.x = x
        self.y = y
        self.r = r
    }
    /// Deterministic layout permutation for `variant` (0...7); variant 0 preserves the original coordinates.
    func shifted(variant: Int, index: Int) -> Blob {
        let v = min(max(variant, 0), 7)
        guard v > 0 else { return self }
        let angle = CGFloat(v) * (.pi / 4) + CGFloat(index) * 1.17
        let cosA = cos(angle)
        let sinA = sin(angle)
        let dx = x - 0.5
        let dy = y - 0.5
        let nx = min(max(0.5 + dx * cosA - dy * sinA * 0.82, 0.04), 0.96)
        let ny = min(max(0.5 + dx * sinA * 0.82 + dy * cosA, 0.04), 0.96)
        let nr = r * (0.92 + 0.03 * CGFloat((v + index) % 5))
        return Blob(color: color, x: nx, y: ny, r: nr)
    }
}

struct Theme {
    /// The light under the grid. radial: a CAGradientLayer from `light` at start to the base, its radii end -
    /// start (points y-up, in parts of the window). axial: the Dusk gradient of Settings. mesh: blobs of colour
    /// at a strength, a small picture stretched over the window. custom: user-imported image stored in `CustomWallStore`.
    enum Backdrop {
        case solid
        case radial(NSColor, start: CGPoint, end: CGPoint)
        case axial
        case mesh([Blob], CGFloat)
        case halftone(NSColor)
        case desktop
        case custom(String)
    }
    /// Stable persisted identifier (`"Graphite"`, `"Paper"`, or `"custom:<id>"` for user images).
    let name: String
    /// Human-readable label shown in UI swatches and headers (equals `name` for built-in themes).
    let displayName: String
    let category: ThemeCategory
    var base: NSColor, backdrop: Backdrop
    let ink: NSColor  // text and icons of the name strips, HUD, toolbar and map, at the Tokens ink strengths
    var gridColor: NSColor
    // grid: the style when the gridStyle setting is unset; Void has none at all
    let minor: CGFloat, major: CGFloat, grid: GridStyle
    /// edge: a 1 point hairline of the ink at this strength round every tile; every theme has one, and Increase
    /// Contrast lifts it to 0.3 at least (paintInk). shadow: the tile shadow's strength at rest, of the 0.75
    /// picture. A black shadow does not show on a dark canvas, so every dark theme has a light hairline too,
    /// strongest on the busy dither.
    var edge: CGFloat = 0, shadow: Float = 0.6
    var texture: (kind: Texture, color: NSColor, alpha: CGFloat)?
    var light = false
    /// Deterministic seed 0...7 shifting mesh blob layouts.
    var variant: Int = 0
    /// Per-theme parallax depth response multiplier in 0...1.
    var parallaxStrength: CGFloat = 0

    /// Directional studio azimuth in degrees (0 = up, 90 = right), read from the radial axis.
    var lightAngle: CGFloat {
        get {
            switch backdrop {
            case .radial(_, let a, let b):
                let deg = atan2(b.x - a.x, b.y - a.y) * 180 / .pi
                return deg < 0 ? deg + 360 : deg
            default: return 315
            }
        }
        set { _ = newValue }
    }

    init(
        name: String,
        displayName: String? = nil,
        category: ThemeCategory,
        base: NSColor,
        backdrop: Backdrop,
        ink: NSColor,
        gridColor: NSColor,
        minor: CGFloat,
        major: CGFloat,
        grid: GridStyle,
        edge: CGFloat = 0,
        shadow: Float = 0.6,
        texture: (kind: Texture, color: NSColor, alpha: CGFloat)? = nil,
        light: Bool = false,
        variant: Int = 0,
        parallaxStrength: CGFloat? = nil
    ) {
        self.name = name
        self.displayName = displayName ?? name
        self.category = category
        self.base = base
        self.backdrop = backdrop
        self.ink = ink
        self.gridColor = gridColor
        self.minor = minor
        self.major = major
        self.grid = grid
        self.edge = edge
        self.shadow = shadow
        self.texture = texture
        self.light = light
        self.variant = min(max(variant, 0), 7)
        if let parallaxStrength {
            self.parallaxStrength = min(max(parallaxStrength, 0), 1)
        } else {
            self.parallaxStrength = 0
        }
    }

    // MARK: Explicit Capability Truth Table

    var isAxial: Bool {
        if case .axial = backdrop { return true }
        return false
    }

    var isHalftone: Bool {
        if case .halftone = backdrop { return true }
        return false
    }

    var isCustom: Bool {
        if case .custom = backdrop { return true }
        return false
    }

    /// Your own desktop picture, sharp and in its place: the canvas looks like the Mac's desktop.
    var isDesktop: Bool {
        if case .desktop = backdrop { return true }
        return false
    }

    var customID: String? {
        if case .custom(let id) = backdrop { return id }
        return nil
    }

    /// True only for `.mesh` (`Chukki`, `Ember`, `Tide`, `Dawn`).
    var supportsVariants: Bool {
        if case .mesh = backdrop { return true }
        return false
    }

    var supportsParallax: Bool { false }

    var supportsLightAngle: Bool { false }

    /// True only for themes with editable colour wells (excludes custom images, Dusk, Desktop, Void).
    var supportsColourWells: Bool { !colours.isEmpty }

    var supportsGrid: Bool { name != "Void" }

    var supportsRipple: Bool { name != "Void" && !isHalftone }

    /// The theme shows one picture: your desktop or an image of yours.
    var supportsFinish: Bool { isDesktop || isCustom }

    var hasCustomizations: Bool {
        supportsFinish || supportsVariants || supportsParallax || supportsLightAngle || supportsColourWells || isAxial
            || isHalftone
    }

    /// The theme has a picture made off the main thread (Backgrounds.backdrop): the backdrop's own, or a
    /// texture's tile.
    var bitmap: Bool {
        if texture != nil { return true }
        switch backdrop {
        case .mesh, .halftone, .desktop, .custom: return true
        default: return false
        }
    }

    /// The colours text may sit on (selfCheck: every ink strength is 4.5:1 on each).
    var surfaces: [NSColor] {
        let plain: [NSColor]
        switch backdrop {
        case .radial(let l, _, _): plain = [base, l]
        case .axial: plain = [base] + Gradient.dusk.colors
        case .mesh(let blobs, let a): plain = [base] + blobs.map { mix($0.color, over: base, a) }
        case .halftone(let lit): plain = [base, lit]
        case .solid, .custom, .desktop: plain = [base]
        }
        return plain + (texture.map { t in plain.map { mix(t.color, over: $0, t.alpha) } } ?? [])
    }

    /// The colours you can choose in Settings, in the order of their wells: the base, the light and the lines
    /// (Topo, Wave: the texture's; else the grid's); a mesh: its spots; Halftone: the base and the cells.
    var colours: [NSColor] {
        switch backdrop {
        case .radial(let l, _, _): return [base, l, texture?.color ?? gridColor]
        case .mesh(let b, _): return b.map(\.color)
        case .halftone(let lit): return [base, lit]
        default: return []
        }
    }

    /// This theme in colours `c`. Its ink stays, so colours that text cannot be read on go towards black (a
    /// light theme: white) in steps of a tenth, until every ink strength has 4.5:1 on each surface.
    func wearing(_ c: [NSColor]) -> Theme {
        guard c.count == colours.count, !c.isEmpty else { return self }
        for k in 0...10 {
            let d = c.map { mix(light ? Theme.white : Theme.black, over: $0, CGFloat(k) / 10) }
            var t = self
            switch backdrop {
            case .radial(_, let a, let b):
                t.base = d[0]
                t.backdrop = .radial(d[1], start: a, end: b)
                if var tex = t.texture {
                    tex.color = d[2]
                    t.texture = tex
                } else {
                    t.gridColor = c[2]
                }
            case .mesh(let b, let s):
                t.backdrop = .mesh(
                    zip(b, d).map {
                        var n = $0
                        n.color = $1
                        return n
                    }, s)
            case .halftone:
                t.base = d[0]
                t.backdrop = .halftone(d[1])
            default: break
            }
            if t.surfaces.allSatisfy({ contrast(ink, Tokens.inks(light: light).tertiary, on: $0) >= 4.5 }) { return t }
        }
        return self
    }

    /// Behind an open stack (Stacks.swift, showShade): the theme's own base, a dark one nearly half as bright,
    /// so the cards stand out and their titles read.
    var shade: NSColor { light ? base : mix(.black, over: base, 0.45) }

    static let white = NSColor.white, black = NSColor.black

    /// Builds a `Theme` backed by a user-imported custom image entry (`name == "custom:<id>"`, `displayName == entry.name`).
    static func customTheme(for entry: CustomWallEntry) -> Theme {
        let baseColor = colour(entry.baseHex) ?? (entry.light ? hex(0xF2F1ED) : hex(0x0D0E10))
        let inkColor = entry.light ? hex(0x1D1D1F) : white
        let gridColor = entry.light ? black : white
        return Theme(
            name: "custom:\(entry.id)",
            displayName: entry.name,
            category: .custom,
            base: baseColor,
            backdrop: .custom(entry.id),
            ink: inkColor,
            gridColor: gridColor,
            minor: entry.light ? 0.12 : 0.09,
            major: entry.light ? 0.16 : 0.18,
            grid: .off,
            edge: 0.10,
            shadow: entry.light ? 0.32 : 0.6,
            light: entry.light,
            parallaxStrength: 0)
    }

    /// Desktop's text is dark on a light desktop picture and white on a dark one (Settings.theme).
    static func desktop(light: Bool) -> Theme {
        Theme(
            name: "Desktop", category: .minimal, base: light ? hex(0xF2F1ED) : hex(0x0C0C0E), backdrop: .desktop,
            ink: light ? hex(0x1D1D1F) : white, gridColor: light ? black : white, minor: 0.14, major: 0.18, grid: .off,
            edge: 0.12, light: light)
    }

    /// 13 built-in studio themes. Removed worlds migrate cleanly to Graphite via `renamed`.
    static let all: [Theme] = [
        // Default signature studio canvas echoing the Chukki app icon: deep night-plum ground, warm raspberry-plum
        // crown, subtle cool seafoam-mint corner accent, and crisp seafoam-tinted spatial dot grid.
        Theme(
            name: "Chukki", category: .minimal, base: hex(0x0C070B),
            backdrop: .mesh(
                [
                    Blob(0xC93A6B, 0.34, 1.04, 0.68), Blob(0x9A2350, 0.12, 0.74, 0.48),
                    Blob(0x64D6C4, 0.90, 0.10, 0.44),
                ], 0.22), ink: white, gridColor: hex(0xBFF0E6), minor: 0.12, major: 0.28, grid: .dots, edge: 0.09),
        Theme(
            name: "Graphite", category: .minimal, base: hex(0x0D0E10),
            backdrop: .radial(hex(0x24262B), start: CGPoint(x: 0.5, y: 1.08), end: CGPoint(x: 1.3, y: 0.05)),
            ink: white, gridColor: white, minor: 0.12, major: 0.28, grid: .dots, edge: 0.08),
        Theme(
            name: "Blueprint", category: .minimal, base: hex(0x0A1A33),
            backdrop: .radial(hex(0x10284D), start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 1.1, y: 1.25)),
            ink: hex(0xDCEBFF), gridColor: hex(0x6FB7FF), minor: 0.10, major: 0.22, grid: .lines, edge: 0.10),
        Theme(
            name: "Dusk", category: .minimal, base: hex(0x07070A), backdrop: .axial, ink: white, gridColor: white,
            minor: 0.12, major: 0.22, grid: .dots, edge: 0.09),
        Theme(
            name: "Ember", category: .minimal, base: hex(0x0D0807),
            backdrop: .mesh(
                [
                    Blob(0xE8552B, 0.24, 0.72, 0.52), Blob(0xC2185B, 0.66, 0.84, 0.46),
                    Blob(0xFFA040, 0.80, 0.30, 0.42), Blob(0xA3202E, 0.40, 0.12, 0.46),
                ], 0.30), ink: white, gridColor: white, minor: 0.10, major: 0.18, grid: .off, edge: 0.09),
        Theme(
            name: "Tide", category: .minimal, base: hex(0x03090F),
            backdrop: .mesh(
                [
                    Blob(0x0FB5AE, 0.10, 0.16, 0.56), Blob(0x1F6FEB, 0.58, 0.04, 0.52),
                    Blob(0x35C88A, 0.88, 0.52, 0.40), Blob(0x4B3FD1, 0.42, 0.98, 0.46),
                ], 0.34), ink: white, gridColor: white, minor: 0.10, major: 0.18, grid: .off, edge: 0.10),
        Theme(
            name: "Dawn", category: .light, base: hex(0xFDFAF7),
            backdrop: .mesh(
                [
                    Blob(0xFFD2B3, 0.12, 0.14, 0.46), Blob(0xFFCBDD, 0.62, 0.02, 0.42),
                    Blob(0xDCD2FF, 0.96, 0.62, 0.40), Blob(0xC4E3FF, 0.34, 0.98, 0.44),
                ], 0.45), ink: hex(0x1D1D1F), gridColor: black, minor: 0.12, major: 0.14, grid: .off, edge: 0.10,
            shadow: 0.32, light: true),
        Theme(
            name: "Topo", category: .craft, base: hex(0x06110F),
            backdrop: .radial(hex(0x0E2720), start: CGPoint(x: 0.28, y: 0.80), end: CGPoint(x: 1.10, y: -0.25)),
            ink: white, gridColor: white, minor: 0.10, major: 0.20, grid: .off, edge: 0.10,
            texture: (.contours, hex(0x8FE3BE), 0.17)),
        Theme(
            name: "Wave", category: .craft, base: hex(0x1C070C),
            backdrop: .radial(hex(0x3E101A), start: CGPoint(x: 0.75, y: 1.02), end: CGPoint(x: 1.70, y: -0.15)),
            ink: white, gridColor: white, minor: 0.10, major: 0.20, grid: .off, edge: 0.11,
            texture: (.waves, hex(0xF0B08C), 0.16)),
        Theme(
            name: "Halftone", category: .craft, base: hex(0x0A0A0A), backdrop: .halftone(Backgrounds.halftoneLit),
            ink: hex(0xF2EEE6), gridColor: white, minor: 0.16, major: 0.24, grid: .off, edge: 0.14, shadow: 0.9),
        Theme(
            name: "Void", category: .minimal, base: hex(0x000000), backdrop: .solid, ink: white, gridColor: white,
            minor: 0, major: 0, grid: .off, edge: 0.10, shadow: 0),
        Theme(
            name: "Paper", category: .light, base: hex(0xF2F1ED),
            backdrop: .radial(hex(0xFAFAF8), start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 1.1, y: 1.25)),
            ink: hex(0x1D1D1F), gridColor: black, minor: 0.14, major: 0.14, grid: .dots, edge: 0.10, shadow: 0.32,
            light: true),

        desktop(light: false),  // last, beside your own images: it is yours too, and easy to find
    ]

    /// Saved theme ids that went, and the survivor each one loads as (lower case).
    static let renamed = [
        "drafting": "Blueprint", "aurora": "Dusk",
        "thar": "Graphite", "taj": "Graphite", "borealis": "Graphite", "spiti": "Graphite", "citadel": "Graphite",
        "yamuna": "Graphite", "mehtab": "Graphite", "taj mahal": "Graphite",
        "monolith": "Graphite",
        "kolar": "Graphite", "khadi": "Graphite", "kintsugi": "Graphite",
        "horizon": "Graphite", "gridline": "Graphite",
        "caustic": "Graphite", "prism": "Graphite",
        "matcha": "Paper", "limestone": "Paper",
        "glass": "Desktop",  // with the Frosted finish (Settings.init)
    ]

    /// A theme by name in any case, a custom image by `"custom:<id>"`, or a removed theme by its survivor.
    /// nil: no such theme (or deleted custom image).
    static func find(_ s: String?) -> Theme? {
        guard let raw = s, !raw.isEmpty else { return nil }
        if raw.hasPrefix("custom:") {
            let id = String(raw.dropFirst("custom:".count))
            guard !id.isEmpty, let entry = CustomWallStore.entry(id: id) else { return nil }
            return customTheme(for: entry)
        }
        let k = raw.lowercased()
        return all.first { $0.name.lowercased() == (renamed[k]?.lowercased() ?? k) }
    }
    static func named(_ s: String?) -> Theme { find(s) ?? all[0] }

    /// The grid this theme shows for a stored style (nil = the theme's own). Void has no grid.
    func gridStyle(_ stored: String?) -> GridStyle {
        name == "Void"
            ? .off
            : stored.flatMap { s in GridStyle.allCases.first { $0.rawValue.lowercased() == s.lowercased() } } ?? grid
    }
    func ink(_ strength: CGFloat) -> NSColor { ink.withAlphaComponent(strength) }
}
