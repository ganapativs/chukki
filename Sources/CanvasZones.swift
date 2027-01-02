// CanvasZones: lightweight flat tinted world-space frames rendered behind tiles (0 GPU blur, 0 NSVisualEffectView
// in world) for grouping related windows, dragging them together, hiding/showing their contents, and optionally
// auto-hiding marked zones when screen sharing is detected (reusing existing recording/share state, 0 polling timers).
import AppKit

/// Pure Codable model for one canvas zone.
struct CanvasZone: Codable, Equatable, Identifiable {
    /// Ordered palette indices matching Tokens.darkColours / Tokens.paperColours (0...5) plus Neutral (-1).
    static let paletteNames = ["Blue", "Orange", "Green", "Purple", "Mint", "Pink"]
    static let sidePadding: CGFloat = 28
    static let bottomPadding: CGFloat = 28
    static let topPadding: CGFloat = 84
    static let headerHeight: CGFloat = 32
    static let cornerRadius: CGFloat = 18

    var id: String
    var name: String
    /// 0...5 map to Blue, Orange, Green, Purple, Mint, Pink in Tokens; -1 maps to Neutral ink.
    var colorIndex: Int
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var concealed: Bool
    var autoHideOnShare: Bool
    /// True only while this zone was automatically concealed by screen-share detection (never persisted as true).
    var autoHiddenByShare: Bool

    var worldRect: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            x = Double(newValue.origin.x)
            y = Double(newValue.origin.y)
            width = Double(max(120, newValue.size.width))
            height = Double(max(100, newValue.size.height))
        }
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        colorIndex: Int = 0,
        worldRect: CGRect,
        concealed: Bool = false,
        autoHideOnShare: Bool = false,
        autoHiddenByShare: Bool = false
    ) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.x = Double(worldRect.origin.x)
        self.y = Double(worldRect.origin.y)
        self.width = Double(max(120, worldRect.size.width))
        self.height = Double(max(100, worldRect.size.height))
        self.concealed = concealed
        self.autoHideOnShare = autoHideOnShare
        self.autoHiddenByShare = autoHiddenByShare
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, colorIndex, x, y, width, height, concealed, autoHideOnShare
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        width = try c.decode(Double.self, forKey: .width)
        height = try c.decode(Double.self, forKey: .height)
        concealed = try c.decodeIfPresent(Bool.self, forKey: .concealed) ?? false
        autoHideOnShare = try c.decodeIfPresent(Bool.self, forKey: .autoHideOnShare) ?? false
        autoHiddenByShare = false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(colorIndex, forKey: .colorIndex)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(concealed, forKey: .concealed)
        try c.encode(autoHideOnShare, forKey: .autoHideOnShare)
    }

    /// Computes a zone frame enclosing all member tile frames with 28 pt sides/bottom and 76 pt top header room.
    static func enclosingRect(for tileFrames: [CGRect]) -> CGRect {
        guard let first = tileFrames.first else {
            return CGRect(x: -300, y: -200, width: 600, height: 400)
        }
        let union = tileFrames.dropFirst().reduce(first) { $0.union($1) }
        return CGRect(
            x: union.minX - sidePadding,
            y: union.minY - bottomPadding,
            width: union.width + sidePadding * 2,
            height: union.height + bottomPadding + topPadding)
    }

    /// Smoothstep opacity factor (`0...1`) fading Zone headers out cleanly across small screen sizes
    /// (`96...150 pt` wide, `72...110 pt` tall) instead of shrinking the header font into unreadable ants.
    static func headerPresence(for worldRect: CGRect, camScale: CGFloat) -> CGFloat {
        let s = max(camScale, Camera.minScale)
        let sw = worldRect.width * s
        let sh = worldRect.height * s
        let tw = min(max((sw - 96) / 54, 0), 1)
        let th = min(max((sh - 72) / 38, 0), 1)
        return (tw * tw * (3 - 2 * tw)) * (th * th * (3 - 2 * th))
    }

    /// Cubic smoothstep factor (`0...1`) ramping Zone strip/gap padding continuously across resting member screen
    /// widths `96...128 pt` so Zone container height morphs pixel-by-pixel with zero binary step jump on zoom.
    /// Strictly hover-independent so hovering a tile inside a Zone never balloons the Zone's height.
    static func stripPresence(maxScreenWidth: CGFloat, maxScreenHeight: CGFloat) -> CGFloat {
        let tw = min(max((maxScreenWidth - 88) / 48, 0), 1)
        let th = min(max((maxScreenHeight - 40) / 16, 0), 1)
        return (tw * tw * (3 - 2 * tw)) * (th * th * (3 - 2 * th))
    }

    /// Visual copy expanded upward as needed at every zoom level so the zone header keeps exact screen-space
    /// breathing room above top-row member tile strips without mutating persisted `worldRect` or tile membership.
    func visualZone(
        memberMaxY: CGFloat?, camScale: CGFloat, memberStripsVisible: Bool = true, stripPresence: CGFloat? = nil
    ) -> CanvasZone {
        guard let maxMemberY = memberMaxY else { return self }
        var rect = worldRect
        let s = max(camScale, Camera.minScale)
        let presence = stripPresence ?? (memberStripsVisible ? 1 : 0)
        // Explicit `stripPresence` (live rendering/hit-testing) fades header padding smoothly to 0 at micro-zoom;
        // legacy callers omitting it still expect full header clearance above the strip.
        let headerP = stripPresence == nil ? 1.0 : Self.headerPresence(for: worldRect, camScale: s)
        let stripScreenH = (CanvasView.header + 13) * presence
        let headerScreenH = (CanvasZone.headerHeight + 4) * headerP
        let topPadWorld = max(CanvasZone.bottomPadding, (stripScreenH + headerScreenH) / s)
        let requiredMaxY = maxMemberY + topPadWorld
        if requiredMaxY > rect.maxY {
            rect.size.height = requiredMaxY - rect.minY
        }
        var copy = self
        copy.worldRect = rect
        return copy
    }

    /// Resolves the palette accent colour from `Tokens.darkColours` / `Tokens.paperColours` (never hardcoded hex).
    static func paletteColor(index: Int, light: Bool) -> NSColor? {
        guard paletteNames.indices.contains(index) else { return nil }
        let name = paletteNames[index]
        let table = light ? Tokens.paperColours : Tokens.darkColours
        return table.first { $0.name == name }?.color
    }

    /// A tile belongs to a zone when its centre lies inside the zone's world rectangle.
    func containsTileFrame(_ frame: CGRect) -> Bool {
        worldRect.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Returns a copy translated by `delta` in world coordinates.
    func moved(by delta: CGPoint) -> CanvasZone {
        var copy = self
        copy.x += Double(delta.x)
        copy.y += Double(delta.y)
        return copy
    }

    /// World-space header band at the top edge of the zone, matching `CanvasZoneLayer` rendering.
    func headerRect(camScale: CGFloat) -> CGRect {
        zoneHeaderGeometry(zone: self, camScale: camScale).headerRect
    }

    /// World-space hit rect for the trailing Hide/Show toggle capsule in the header, matching `CanvasZoneLayer`.
    func hideButtonRect(camScale: CGFloat) -> CGRect {
        zoneHeaderGeometry(zone: self, camScale: camScale).hideButtonRect
    }

    /// World-space hit rect for the hover-only Fill Screen icon button beside Hide/Show in the header.
    func fillButtonRect(camScale: CGFloat) -> CGRect {
        zoneHeaderGeometry(zone: self, camScale: camScale).fillButtonRect
    }

    /// True when zone chrome must stay hidden so it never leaks behind Focus Mode, Split Focus, Page Full, Stack Fan,
    /// or an empty/no-stage canvas with zero live tiles.
    static func shouldHideZoneLayers(
        solidMode: Bool, immersed: Bool, splitActive: Bool, pageFullActive: Bool, fanActive: Bool,
        noTiles: Bool = false
    ) -> Bool {
        solidMode || immersed || splitActive || pageFullActive || fanActive || noTiles
    }
}

/// Shared world-space header geometry used by both `CanvasZoneLayer` rendering and `CanvasZone` hit testing.
struct ZoneHeaderGeometry: Equatable {
    let invScale: CGFloat
    let localWidth: CGFloat
    let localHeight: CGFloat
    let topOffset: CGFloat
    let headerRect: CGRect
    let fillButtonRect: CGRect
    let hideButtonRect: CGRect
}

func zoneHeaderGeometry(zone: CanvasZone, camScale: CGFloat) -> ZoneHeaderGeometry {
    let rect = zone.worldRect
    let s = max(camScale, Camera.minScale)
    let invScale = 1 / s
    let localWidth = rect.width / invScale
    let localHeight = CanvasZone.headerHeight
    let topOffset = 4 * invScale
    let worldHeaderH = min(rect.height, localHeight * invScale)
    let maxY = max(rect.minY, rect.maxY - topOffset)
    let minY = max(rect.minY, maxY - worldHeaderH)
    let headerRect = CGRect(x: rect.minX, y: minY, width: rect.width, height: max(0, maxY - minY))
    let toggleW: CGFloat = 54
    let toggleH: CGFloat = 22
    let toggleLocalX = max(120, localWidth - toggleW - 12)
    let btnW = min(rect.width, toggleW * invScale)
    let btnH = min(headerRect.height, max(24, toggleH) * invScale)
    let btnX = min(rect.maxX - btnW, rect.minX + toggleLocalX * invScale)
    let hideRect = CGRect(
        x: max(rect.minX, btnX),
        y: headerRect.midY - btnH / 2,
        width: btnW,
        height: btnH)
    let fillW: CGFloat = 22
    let fillLocalX = max(92, toggleLocalX - fillW - 6)
    let fillWorldW = min(rect.width, fillW * invScale)
    let fillX = min(hideRect.minX - 6 * invScale - fillWorldW, rect.minX + fillLocalX * invScale)
    let fillRect = CGRect(
        x: max(rect.minX, fillX),
        y: headerRect.midY - btnH / 2,
        width: fillWorldW,
        height: btnH)
    return ZoneHeaderGeometry(
        invScale: invScale,
        localWidth: localWidth,
        localHeight: localHeight,
        topOffset: topOffset,
        headerRect: headerRect,
        fillButtonRect: fillRect,
        hideButtonRect: hideRect)
}

/// Pure reconciliation for Auto-Hide on Screen Share: hides unmarked-concealed protected zones when sharing starts
/// and restores ONLY the zones that were auto-hidden when sharing stops (never unmasking manually hidden zones).
func reconcileZonesForScreenShare(
    zones: [CanvasZone], isSharing: Bool, skipHideIDs: Set<String> = []
) -> (zones: [CanvasZone], toHideIDs: [String], toShowIDs: [String]) {
    var updated = zones
    var toHide: [String] = []
    var toShow: [String] = []
    for i in updated.indices {
        if isSharing {
            if updated[i].autoHideOnShare, !updated[i].concealed, !skipHideIDs.contains(updated[i].id) {
                updated[i].concealed = true
                updated[i].autoHiddenByShare = true
                toHide.append(updated[i].id)
            }
        } else {
            if updated[i].autoHiddenByShare {
                updated[i].concealed = false
                updated[i].autoHiddenByShare = false
                toShow.append(updated[i].id)
            }
        }
    }
    return (updated, toHide, toShow)
}

/// JSON store in `UserDefaults` for persisted Canvas Zones. Injectable defaults keep offscreen tests isolated.
final class CanvasZoneStore {
    static let shared = CanvasZoneStore()
    static let defaultKey = "canvasZones"

    private let defaults: UserDefaults
    private let key: String
    private(set) var zones: [CanvasZone] = []

    init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
        load()
    }

    private static func sanitize(_ zone: CanvasZone) -> CanvasZone? {
        guard zone.x.isFinite, zone.y.isFinite, zone.width.isFinite, zone.height.isFinite,
            zone.width >= 40, zone.height >= 40
        else { return nil }
        var clean = zone
        clean.width = max(120, zone.width)
        clean.height = max(100, zone.height)
        return clean
    }

    func load() {
        guard let data = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode([CanvasZone].self, from: data)
        else {
            zones = []
            return
        }
        zones = decoded.compactMap(Self.sanitize)
    }

    func save() {
        if zones.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(zones) else { return }
        defaults.set(data, forKey: key)
    }

    func upsert(_ zone: CanvasZone, persist: Bool = true) {
        guard let clean = Self.sanitize(zone) else { return }
        if let idx = zones.firstIndex(where: { $0.id == clean.id }) {
            zones[idx] = clean
        } else {
            zones.append(clean)
        }
        if persist { save() }
    }

    func replaceAll(_ next: [CanvasZone]) {
        zones = next.compactMap(Self.sanitize)
        save()
    }

    func remove(id: String) {
        zones.removeAll { $0.id == id }
        save()
    }

    func zone(id: String) -> CanvasZone? {
        zones.first { $0.id == id }
    }
}

/// Flat tinted world-space CALayer for one CanvasZone. Strictly zero GPU blur and zero NSVisualEffectView.
final class CanvasZoneLayer: CALayer {
    let zoneID: String
    let fillLayer = CALayer()
    let borderLayer = CAShapeLayer()
    let headerLayer = CALayer()
    let dotLayer = CALayer()
    let titleLayer = CATextLayer()
    let countPill = CALayer()
    let countLabel = CATextLayer()
    let shieldLayer = CALayer()
    let shareBadgePill = CALayer()
    let shareBadgeLabel = CATextLayer()
    let fillPill = CALayer()
    let fillIconLayer = CALayer()
    let togglePill = CALayer()
    let toggleLabel = CATextLayer()

    private var highlighted = false
    private var lastBorderSize: CGSize = .zero
    private var lastMeasuredTitle: String = ""
    private var lastMeasuredTitleW: CGFloat = 0
    private var lastShieldKey: String = ""
    private var lastFillIconKey: String = ""

    init(zoneID: String) {
        self.zoneID = zoneID
        super.init()
        zPosition = -2  // Always cleanly behind every tile and shadow in `world`.
        actions = Chrome.still("position", "bounds", "frame", "opacity", "hidden", "transform")

        fillLayer.cornerRadius = CanvasZone.cornerRadius
        fillLayer.cornerCurve = .continuous
        fillLayer.actions = Chrome.still("frame", "bounds", "position", "backgroundColor")
        addSublayer(fillLayer)

        borderLayer.fillColor = nil
        borderLayer.actions = Chrome.still("path", "frame", "lineWidth", "strokeColor", "lineDashPattern")
        addSublayer(borderLayer)

        headerLayer.actions = Chrome.still("frame", "bounds", "position", "transform")
        addSublayer(headerLayer)

        dotLayer.cornerRadius = 4
        dotLayer.actions = Chrome.still("frame", "backgroundColor")
        headerLayer.addSublayer(dotLayer)

        let titleFont = Tokens.font((13, .semibold, 0))
        titleLayer.font = titleFont
        titleLayer.fontSize = 13
        titleLayer.truncationMode = .end
        titleLayer.contentsScale = 2
        titleLayer.actions = Chrome.still("frame", "string", "foregroundColor")
        headerLayer.addSublayer(titleLayer)

        countPill.cornerRadius = 8
        countPill.cornerCurve = .continuous
        countPill.actions = Chrome.still("frame", "backgroundColor")
        countLabel.font = Tokens.font(Tokens.badge)
        countLabel.fontSize = Tokens.badge.size
        countLabel.alignmentMode = .center
        countLabel.contentsScale = 2
        countLabel.actions = Chrome.still("frame", "string", "foregroundColor")
        countPill.addSublayer(countLabel)
        headerLayer.addSublayer(countPill)

        shieldLayer.contentsGravity = .resizeAspect
        shieldLayer.contentsScale = 2
        shieldLayer.actions = Chrome.still("frame", "hidden", "contents")
        headerLayer.addSublayer(shieldLayer)

        shareBadgePill.cornerRadius = 9
        shareBadgePill.cornerCurve = .continuous
        shareBadgePill.actions = Chrome.still("frame", "hidden", "backgroundColor")
        shareBadgeLabel.font = Tokens.font((10.5, .semibold, 0))
        shareBadgeLabel.fontSize = 10.5
        shareBadgeLabel.alignmentMode = .center
        shareBadgeLabel.contentsScale = 2
        shareBadgeLabel.string = "Hidden for screen share"
        shareBadgeLabel.actions = Chrome.still("frame", "foregroundColor")
        shareBadgePill.addSublayer(shareBadgeLabel)
        headerLayer.addSublayer(shareBadgePill)

        fillPill.cornerRadius = 11
        fillPill.cornerCurve = .continuous
        fillPill.opacity = 0
        fillPill.actions = Chrome.still("frame", "backgroundColor", "borderColor", "borderWidth", "opacity")
        fillIconLayer.contentsGravity = .resizeAspect
        fillIconLayer.contentsScale = 2
        fillIconLayer.actions = Chrome.still("frame", "contents")
        fillPill.addSublayer(fillIconLayer)
        headerLayer.addSublayer(fillPill)

        togglePill.cornerRadius = 11
        togglePill.cornerCurve = .continuous
        togglePill.actions = Chrome.still("frame", "backgroundColor", "borderColor", "borderWidth", "opacity")
        toggleLabel.font = Tokens.font((11, .semibold, 0))
        toggleLabel.fontSize = 11
        toggleLabel.alignmentMode = .center
        toggleLabel.contentsScale = 2
        toggleLabel.actions = Chrome.still("frame", "string", "foregroundColor")
        togglePill.addSublayer(toggleLabel)
        headerLayer.addSublayer(togglePill)
    }

    override init(layer: Any) {
        self.zoneID = (layer as? CanvasZoneLayer)?.zoneID ?? ""
        super.init(layer: layer)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setHighlighted(_ on: Bool, zone: CanvasZone, light: Bool, ink: NSColor) {
        guard highlighted != on else { return }
        highlighted = on
        let baseColor = CanvasZone.paletteColor(index: zone.colorIndex, light: light) ?? ink
        let alpha: CGFloat = highContrast ? 0.65 : (on ? 0.55 : (light ? 0.30 : 0.26))
        let target = baseColor.withAlphaComponent(alpha).cgColor
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.time(on ? 0.08 : 0.15))
        CATransaction.setAnimationTimingFunction(easeOut)
        borderLayer.strokeColor = target
        CATransaction.commit()
    }

    func update(
        zone: CanvasZone, memberCount: Int, camScale: CGFloat, light: Bool, ink: NSColor, backingScale: CGFloat,
        memberMaxY: CGFloat? = nil, memberStripsVisible: Bool = true, stripPresence: CGFloat? = nil,
        hovered: Bool = false, selected: Bool = false, moving: Bool = false
    ) {
        let displayZone = zone.visualZone(
            memberMaxY: memberMaxY, camScale: camScale, memberStripsVisible: memberStripsVisible,
            stripPresence: stripPresence)
        let rect = displayZone.worldRect
        frame = rect
        fillLayer.frame = bounds
        borderLayer.frame = bounds
        if lastBorderSize != bounds.size {
            lastBorderSize = bounds.size
            borderLayer.path = CGPath(
                roundedRect: bounds, cornerWidth: CanvasZone.cornerRadius, cornerHeight: CanvasZone.cornerRadius,
                transform: nil)
        }

        let baseColor = CanvasZone.paletteColor(index: zone.colorIndex, light: light) ?? ink
        let fillAlpha: CGFloat = selected ? (light ? 0.10 : 0.11) : (light ? 0.06 : 0.07)
        fillLayer.backgroundColor = baseColor.withAlphaComponent(fillAlpha).cgColor

        let safeScale = max(camScale, Camera.minScale)
        let strokePts: CGFloat = selected ? 2.0 : (highContrast ? 1.5 : 1.0)
        borderLayer.lineWidth = strokePts / safeScale
        let borderAlpha: CGFloat =
            selected
            ? 0.85
            : (highContrast ? 0.65 : (highlighted || hovered ? 0.55 : (light ? 0.30 : 0.26)))
        borderLayer.strokeColor = baseColor.withAlphaComponent(borderAlpha).cgColor
        borderLayer.lineDashPattern =
            zone.concealed ? [NSNumber(value: Double(4 / safeScale)), NSNumber(value: Double(4 / safeScale))] : nil

        // Smooth header zoom-fade across screenW 180 -> 120 pt (and screenH 120 -> 80 pt) instead of binary snap.
        let headerAlpha = CanvasZoneRuntime.headerAlpha(for: bounds, camScale: camScale)
        headerLayer.opacity = headerAlpha
        headerLayer.isHidden = headerAlpha <= 0.01

        // Shared header geometry so rendering and hit testing match at every zoom level.
        let geo = zoneHeaderGeometry(zone: displayZone, camScale: camScale)
        let invScale = geo.invScale
        let headerW = geo.localWidth
        let headerH = geo.localHeight
        headerLayer.bounds = CGRect(x: 0, y: 0, width: headerW, height: headerH)
        headerLayer.position = CGPoint(x: bounds.midX, y: bounds.maxY - (headerH * invScale) / 2 - geo.topOffset)
        headerLayer.setAffineTransform(CGAffineTransform(scaleX: invScale, y: invScale))

        if !moving {
            let pixelScale = max(1, backingScale)
            titleLayer.contentsScale = pixelScale
            countLabel.contentsScale = pixelScale
            shareBadgeLabel.contentsScale = pixelScale
            toggleLabel.contentsScale = pixelScale
            shieldLayer.contentsScale = pixelScale
            fillIconLayer.contentsScale = pixelScale
        }

        dotLayer.frame = CGRect(x: 14, y: (headerH - 8) / 2, width: 8, height: 8)
        dotLayer.backgroundColor = baseColor.cgColor

        let toggleW: CGFloat = 54
        let toggleH: CGFloat = 22
        let toggleX = max(120, headerW - toggleW - 12)
        togglePill.frame = CGRect(x: toggleX, y: (headerH - toggleH) / 2, width: toggleW, height: toggleH)
        let amber = Tokens.semanticText(named: "Orange", light: light)
        let showActions = hovered || selected
        if zone.concealed {
            togglePill.backgroundColor = amber.withAlphaComponent(highContrast ? 0.28 : 0.18).cgColor
            togglePill.borderWidth = highContrast ? 1.0 : Tokens.hairline
            togglePill.borderColor = amber.withAlphaComponent(highContrast ? 0.75 : 0.45).cgColor
            toggleLabel.foregroundColor = amber.cgColor
            toggleLabel.string = "Show"
            togglePill.opacity = 1
        } else {
            togglePill.backgroundColor = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.08).cgColor
            togglePill.borderWidth = highContrast ? 1.0 : 0
            togglePill.borderColor = ink.withAlphaComponent(0.50).cgColor
            toggleLabel.foregroundColor = ink.withAlphaComponent(Tokens.inkPrimary).cgColor
            toggleLabel.string = "Hide"
            togglePill.opacity = showActions ? 1 : 0
        }
        toggleLabel.frame = CGRect(x: 0, y: 4, width: toggleW, height: 14)

        let fillW: CGFloat = 22
        let fillX = max(92, toggleX - fillW - 6)
        fillPill.frame = CGRect(x: fillX, y: (headerH - toggleH) / 2, width: fillW, height: toggleH)
        fillPill.backgroundColor = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.08).cgColor
        fillPill.borderWidth = highContrast ? 1.0 : 0
        fillPill.borderColor = ink.withAlphaComponent(0.50).cgColor
        fillPill.opacity = showActions && memberCount > 0 ? 1 : 0
        fillIconLayer.frame = CGRect(x: 4, y: 4, width: 14, height: 14)
        let fillIconKey = "\(light ? 1 : 0)-\(highContrast ? 1 : 0)"
        if lastFillIconKey != fillIconKey || fillIconLayer.contents == nil {
            lastFillIconKey = fillIconKey
            fillIconLayer.contents = Chrome.mark(
                ink.withAlphaComponent(Tokens.inkPrimary),
                "arrow.up.left.and.arrow.down.right", "Fill Screen", size: 10.5, weight: .semibold)
        }

        var rightCursor = (showActions || zone.concealed) ? (fillX - 6) : (headerW - 12)
        if zone.autoHiddenByShare && zone.concealed && headerW > 320 {
            let bw: CGFloat = 136
            shareBadgePill.isHidden = false
            shareBadgePill.frame = CGRect(x: rightCursor - bw, y: (headerH - 18) / 2, width: bw, height: 18)
            shareBadgePill.backgroundColor = amber.withAlphaComponent(0.16).cgColor
            shareBadgeLabel.foregroundColor = amber.cgColor
            shareBadgeLabel.frame = CGRect(x: 0, y: 2, width: bw, height: 14)
            rightCursor -= bw + 6
        } else {
            shareBadgePill.isHidden = true
        }

        if zone.autoHideOnShare {
            shieldLayer.isHidden = false
            shieldLayer.frame = CGRect(x: rightCursor - 16, y: (headerH - 14) / 2, width: 14, height: 14)
            let shieldKey = "\(zone.concealed ? 1 : 0)-\(light ? 1 : 0)-\(highContrast ? 1 : 0)"
            if lastShieldKey != shieldKey || shieldLayer.contents == nil {
                lastShieldKey = shieldKey
                shieldLayer.contents = Chrome.mark(
                    zone.concealed ? amber : ink.withAlphaComponent(Tokens.inkSecondary),
                    "video.slash", "Auto-hide on screen share", size: 11, weight: .semibold)
            }
            rightCursor -= 22
        } else {
            shieldLayer.isHidden = true
        }

        let countText = "\(memberCount)"
        let countW = max(20, CGFloat(countText.count) * 7 + 10)
        let titleMaxW = max(48, rightCursor - 28 - countW - 8)
        if lastMeasuredTitle != zone.name {
            lastMeasuredTitle = zone.name
            lastMeasuredTitleW =
                (zone.name as NSString).size(withAttributes: [.font: Tokens.font((13, .semibold, 0))]).width
        }
        let titleW = min(ceil(lastMeasuredTitleW) + 4, titleMaxW)

        titleLayer.string = zone.name
        // On Paper, primary ink guarantees >= 4.5:1 WCAG contrast on every zone tint while dot + border carry colour.
        titleLayer.foregroundColor =
            (light ? ink.withAlphaComponent(Tokens.inkPrimary) : baseColor.withAlphaComponent(0.95)).cgColor
        titleLayer.frame = CGRect(x: 28, y: (headerH - 17) / 2, width: titleW, height: 17)

        countPill.frame = CGRect(x: 28 + titleW + 6, y: (headerH - 16) / 2, width: countW, height: 16)
        countPill.backgroundColor = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.08).cgColor
        countLabel.string = countText
        countLabel.foregroundColor = ink.withAlphaComponent(Tokens.inkSecondary).cgColor
        countLabel.frame = CGRect(x: 0, y: 1.5, width: countW, height: 13)
    }
}

/// VoiceOver accessibility element exposing a CanvasZone as a semantic `.group` with custom actions.
final class ZoneAccessibilityElement: NSAccessibilityElement {
    let zoneID: String
    weak var canvas: CanvasView?
    private let title: String
    private let memberCount: Int
    private let concealed: Bool
    private let autoHideOnShare: Bool

    init(
        zone: CanvasZone, memberCount: Int, screenFrame: CGRect, canvas: CanvasView
    ) {
        self.zoneID = zone.id
        self.canvas = canvas
        self.title = zone.name
        self.memberCount = memberCount
        self.concealed = zone.concealed
        self.autoHideOnShare = zone.autoHideOnShare
        super.init()
        setAccessibilityParent(canvas)
        setAccessibilityRole(.group)
        let stateDesc = zone.concealed ? "hidden" : "visible"
        let shareDesc = zone.autoHideOnShare ? ", auto-hide on screen share" : ""
        setAccessibilityLabel(
            "Zone: \(zone.name), \(memberCount) window\(memberCount == 1 ? "" : "s"), \(stateDesc)\(shareDesc)")
        setAccessibilityFrame(screenFrame)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let toggleTitle = concealed ? "Show All" : "Hide All"
        let shareTitle = autoHideOnShare ? "Disable Auto-Hide on Screen Share" : "Enable Auto-Hide on Screen Share"
        return [
            NSAccessibilityCustomAction(name: toggleTitle) { [weak self] in
                guard let self, let canvas = self.canvas else { return false }
                canvas.toggleZoneConceal(id: self.zoneID)
                return true
            },
            NSAccessibilityCustomAction(name: shareTitle) { [weak self] in
                guard let self, let canvas = self.canvas else { return false }
                canvas.setZoneAutoHideOnShare(id: self.zoneID, enabled: !self.autoHideOnShare)
                return true
            },
            NSAccessibilityCustomAction(name: "Remove Zone") { [weak self] in
                guard let self, let canvas = self.canvas else { return false }
                canvas.removeZone(id: self.zoneID)
                return true
            },
        ]
    }
}

private final class ZoneRenameDelegate: NSObject, NSTextFieldDelegate {
    weak var canvas: CanvasView?
    init(canvas: CanvasView) { self.canvas = canvas }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            canvas?.endZoneRename(commit: true)
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            canvas?.endZoneRename(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        canvas?.endZoneRename(commit: true)
    }
}

/// Per-CanvasView state kept outside CanvasView.swift so CanvasZones owns all of its storage cleanly.
private final class CanvasZoneRuntime {
    weak var owner: CanvasView?
    var store: CanvasZoneStore = .shared
    var layers: [String: CanvasZoneLayer] = [:]
    /// Shared header fade-out alpha so hit-testing skips invisible headers/buttons when zoomed out or tiny.
    static func headerAlpha(for worldRect: CGRect, camScale: CGFloat) -> Float {
        Float(CanvasZone.headerPresence(for: worldRect, camScale: camScale))
    }

    var dragging:
        (
            zoneID: String, downViewPoint: CGPoint, startWorld: CGPoint, lastWorld: CGPoint,
            startZoneRect: CGRect, tileStartPositions: [CGWindowID: CGPoint], activated: Bool
        )?
    /// Defers empty-interior zone selection until mouseUp so dragging inside a zone starts a marquee box.
    /// Stores the pointer-down location so tiny trackpad tremors (< 2.5 pt) still select the zone on mouseUp.
    var pendingSelectZone: (id: String, downAt: CGPoint)?
    var lastShareState = false
    var desktopSharing = false
    /// Per-zone set of tile IDs hidden specifically by screen-share auto-hide (never includes manually hidden tiles).
    var autoHiddenTiles: [String: Set<CGWindowID>] = [:]
    /// Zones manually revealed (via header eye or revealing their last auto-hidden tile) during the current share,
    /// so subsequent share polls keep them open until the share ends.
    var manuallyRevealedDuringShare: Set<String> = []
    var renaming: (zoneID: String, field: NSTextField, delegate: ZoneRenameDelegate)?
    var lastLayoutScale: CGFloat = -1
    var lastZonesHidden = false

    init(owner: CanvasView) { self.owner = owner }
}

private var zoneRuntimes: [ObjectIdentifier: CanvasZoneRuntime] = [:]

extension CanvasView {
    private func zoneRuntime() -> CanvasZoneRuntime {
        zoneRuntimes = zoneRuntimes.filter { $0.value.owner != nil }
        let key = ObjectIdentifier(self)
        if let rt = zoneRuntimes[key] { return rt }
        let rt = CanvasZoneRuntime(owner: self)
        zoneRuntimes[key] = rt
        return rt
    }

    /// Injects an isolated `CanvasZoneStore` (used by offscreen tests).
    func setZoneStore(_ store: CanvasZoneStore) {
        let rt = zoneRuntime()
        rt.store = store
        layoutZones()
    }

    var zoneStore: CanvasZoneStore { zoneRuntime().store }
    var canvasZones: [CanvasZone] { zoneRuntime().store.zones }
    var isDraggingZone: Bool { zoneRuntime().dragging != nil }
    var hasAutoHideZone: Bool { zoneStore.zones.contains(where: \.autoHideOnShare) }

    /// Snapshot of persisted zone rectangles for Undo/Redo in Arrange and Magic Fit.
    func zoneRectSnapshot() -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: zoneStore.zones.map { ($0.id, $0.worldRect) })
    }

    /// Restores saved zone rectangles without dropping zone metadata. When `animated` is true and motion is on,
    /// springs changed zone frames alongside morphing tiles instead of snapping on frame 0.
    func restoreZoneRectSnapshot(_ snapshot: [String: CGRect], animated: Bool = false) {
        guard !snapshot.isEmpty else { return }
        let rt = zoneRuntime()
        var oldRects: [String: CGRect] = [:]
        var changed = false
        var updated = zoneStore.zones
        for i in updated.indices {
            if let r = snapshot[updated[i].id], updated[i].worldRect != r {
                if animated, !calm, let layer = rt.layers[updated[i].id] {
                    oldRects[updated[i].id] = layer.frame
                }
                updated[i].worldRect = r
                changed = true
            }
        }
        if changed { zoneStore.replaceAll(updated) }
        layoutZones()
        guard animated, !calm, !oldRects.isEmpty else { return }
        for (id, oldFrame) in oldRects {
            guard let layer = rt.layers[id] else { continue }
            let newFrame = layer.frame
            let dx = oldFrame.midX - newFrame.midX
            let dy = oldFrame.midY - newFrame.midY
            let dw = oldFrame.width - newFrame.width
            let dh = oldFrame.height - newFrame.height
            guard abs(dx) > 0.5 || abs(dy) > 0.5 || abs(dw) > 0.5 || abs(dh) > 0.5 else { continue }
            let posAnim = Tokens.spring("position", Tokens.arrange)
            posAnim.isAdditive = true
            posAnim.fromValue = NSValue(point: CGPoint(x: dx, y: dy))
            posAnim.toValue = NSValue(point: .zero)
            layer.add(posAnim, forKey: "zoneMorphPos")
            if abs(dw) > 0.5 || abs(dh) > 0.5 {
                let szAnim = Tokens.spring("bounds.size", Tokens.arrange)
                szAnim.isAdditive = true
                szAnim.fromValue = NSValue(size: CGSize(width: dw, height: dh))
                szAnim.toValue = NSValue(size: .zero)
                layer.add(szAnim, forKey: "zoneMorphSize")
                let subPos = Tokens.spring("position", Tokens.arrange)
                subPos.isAdditive = true
                subPos.fromValue = NSValue(point: CGPoint(x: dw / 2, y: dh / 2))
                subPos.toValue = NSValue(point: .zero)
                for sub in [layer.fillLayer, layer.borderLayer] {
                    sub.add(szAnim.copy() as! CAAnimation, forKey: "zoneSubSize")
                    sub.add(subPos.copy() as! CAAnimation, forKey: "zoneSubPos")
                }
                if let newPath = layer.borderLayer.path {
                    let oldBounds = CGRect(origin: .zero, size: oldFrame.size)
                    let oldPath = CGPath(
                        roundedRect: oldBounds, cornerWidth: CanvasZone.cornerRadius,
                        cornerHeight: CanvasZone.cornerRadius, transform: nil)
                    let pAnim = Tokens.spring("path", Tokens.arrange)
                    pAnim.fromValue = oldPath
                    pAnim.toValue = newPath
                    layer.borderLayer.add(pAnim, forKey: "zoneMorphPath")
                }
            }
        }
    }

    /// Replaces active zones (used by Scene restore/undo).
    func replaceZones(_ zones: [CanvasZone]) {
        zoneRuntime().autoHiddenTiles.removeAll()
        zoneStore.replaceAll(zones)
        layoutZones()
    }

    /// Union of visible zone world rects for `allView()` / `fitAll()`.
    func visibleZonesUnionRect() -> CGRect? {
        guard !bg.isHidden && !immersed && splitPair == nil && full == nil && page == nil && fan == nil,
            !tiles.values.allSatisfy(\.closing)
        else {
            return nil
        }
        let rt = zoneRuntime()
        guard !rt.store.zones.isEmpty else { return nil }
        return rt.store.zones.reduce(nil as CGRect?) { acc, zone in
            let r = displayZone(for: zone).worldRect
            return acc?.union(r) ?? r
        }
    }

    /// Expands any zone containing `tile` minimally when resizing makes the tile extend beyond the zone edge.
    /// Skipped while Focus, Split Focus, or PageFull owns the tile so full-screen frames never swallow neighbors.
    func expandContainingZone(for tile: Tile) {
        guard !bg.isHidden && full?.id != tile.id && !inSplit(tile) && page?.id != tile.id else { return }
        let rt = zoneRuntime()
        guard !rt.store.zones.isEmpty else { return }
        let frame = block(tile)
        let needed = CanvasZone.enclosingRect(for: [frame])
        var changed = false
        var updated = rt.store.zones
        for i in updated.indices where updated[i].containsTileFrame(frame) {
            let expanded = updated[i].worldRect.union(needed)
            if expanded != updated[i].worldRect {
                updated[i].worldRect = expanded
                changed = true
            }
        }
        if changed {
            rt.store.replaceAll(updated)
            layoutZones()
        }
    }

    /// Returns group-atomic leaders inside `zone`: checks `zone.containsTileFrame(block(leader))` on `!isUnder` leaders.
    func zoneLeaderTiles(_ zoneID: String) -> [Tile] {
        guard let zone = zoneStore.zone(id: zoneID) else { return [] }
        return ordered.filter { !isUnder($0) && zone.containsTileFrame(block($0)) }
    }

    /// Returns all group-atomic tiles belonging to the given zone (leaders + all cards/split halves in their pile).
    func tilesInZone(_ zoneID: String) -> [Tile] {
        var seen = Set<CGWindowID>()
        var out: [Tile] = []
        for leader in zoneLeaderTiles(zoneID) {
            let group = pile(leader) ?? [leader]
            for m in group where seen.insert(m.id).inserted { out.append(m) }
        }
        return out
    }

    /// Returns the zone ID containing `tile` (resolved by its group leader's block), if any.
    func zoneID(for tile: Tile) -> String? {
        let leader = pile(tile)?.first ?? tile
        let f = block(leader)
        return canvasZones.first { $0.containsTileFrame(f) }?.id
    }

    /// Dims empty-match zones cleanly while a Filter Lens is active.
    func applyZoneLensOpacity(_ lens: FilterLens) {
        let rt = zoneRuntime()
        guard !rt.layers.isEmpty else { return }
        let dur = Tokens.time(0.14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for zone in rt.store.zones {
            guard let layer = rt.layers[zone.id] else { continue }
            let members = tilesInZone(zone.id)
            let matches = lens == .all || members.contains { lens.matches($0) }
            let target = FilterLens.dimOpacity(matches: matches, highContrast: highContrast)
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = layer.presentation()?.opacity ?? layer.opacity
            anim.toValue = target
            anim.duration = dur
            anim.timingFunction = easeOut
            layer.add(anim, forKey: "lensDim")
            layer.opacity = target
        }
        CATransaction.commit()
    }

    /// Creates a new CanvasZone around `members` (expanding split pairs & stacks atomically) and renders it behind tiles.
    @discardableResult func createZone(
        named name: String,
        colorIndex: Int = 0,
        around members: [Tile],
        autoHideOnShare: Bool = false
    ) -> CanvasZone {
        var seen = Set<CGWindowID>()
        var expanded: [Tile] = []
        for m in members {
            let group = pile(m) ?? [m]
            for t in group where seen.insert(t.id).inserted { expanded.append(t) }
        }
        let frames = expanded.map { block($0) }
        let rect = CanvasZone.enclosingRect(for: frames)
        let zone = CanvasZone(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Zone" : name,
            colorIndex: colorIndex,
            worldRect: rect,
            concealed: false,
            autoHideOnShare: autoHideOnShare)
        zoneStore.upsert(zone)
        layoutZones()
        haptic(.snap)
        postZoneAnnouncement("Created zone \(zone.name)")
        return zone
    }

    /// Removes a zone frame (never closes the windows inside it), with Undo support via toast and Command-Z.
    func removeZone(id: String) {
        guard let removed = tearDownZone(id: id) else { return }
        haptic(.press)
        showToast("Removed zone \"\(removed.name)\"", action: "Undo") { [weak self] in
            self?.restoreZone(removed)
        }
        registerZoneRemoveUndo(removed)
        postZoneAnnouncement("Removed zone \(removed.name)")
    }

    @discardableResult
    private func tearDownZone(id: String) -> CanvasZone? {
        let rt = zoneRuntime()
        if rt.renaming?.zoneID == id { endZoneRename(commit: false) }
        if selectedZoneID == id { selectedZoneID = nil }
        if case .zone(let zid) = activeWorkingScope?.kind, zid == id { clearWorkingScope(animated: true) }
        guard let removed = rt.store.zone(id: id) else { return nil }
        rt.autoHiddenTiles[id] = nil
        rt.store.remove(id: id)
        rt.layers[id]?.removeFromSuperlayer()
        rt.layers[id] = nil
        return removed
    }

    private func restoreZone(_ zone: CanvasZone) {
        guard zoneStore.zone(id: zone.id) == nil else { return }
        zoneStore.upsert(zone)
        layoutZones()
        haptic(.snap)
        postZoneAnnouncement("Restored zone \(zone.name)")
    }

    private func registerZoneRemoveUndo(_ zone: CanvasZone) {
        undoStep("Remove Zone") {
            $0.registerUndo(withTarget: self) { v in
                v.restoreZone(zone)
                v.undoStep("Remove Zone") {
                    $0.registerUndo(withTarget: v) { v2 in
                        _ = v2.tearDownZone(id: zone.id)
                        v2.registerZoneRemoveUndo(zone)
                    }
                }
            }
        }
    }

    /// Renames a zone and updates its world header.
    func renameZone(id: String, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, var zone = zoneStore.zone(id: id) else { return }
        zone.name = clean
        zoneStore.upsert(zone)
        layoutZones()
        if selectedZoneID == id { layoutZoneActionBar() }
        pruneWorkingScope()
    }

    /// Updates a zone's palette colour index (0...5 or -1 neutral).
    func setZoneColor(id: String, colorIndex: Int) {
        guard var zone = zoneStore.zone(id: id) else { return }
        zone.colorIndex = colorIndex
        zoneStore.upsert(zone)
        layoutZones()
        if selectedZoneID == id { layoutZoneActionBar() }
    }

    /// Sets whether a zone automatically hides when screen sharing is active.
    func setZoneAutoHideOnShare(id: String, enabled: Bool) {
        let rt = zoneRuntime()
        guard var zone = rt.store.zone(id: id) else { return }
        zone.autoHideOnShare = enabled
        if !enabled {
            zone.autoHiddenByShare = false
            rt.autoHiddenTiles[id] = nil
        }
        rt.store.upsert(zone)
        layoutZones()
        if selectedZoneID == id { layoutZoneActionBar() }
        haptic(.change)
        postZoneAnnouncement(
            enabled
                ? "\(zone.name) will auto-hide on screen share"
                : "Auto-hide on screen share disabled for \(zone.name)")
    }

    private func updateWorkingScopeAfterZoneMove(zoneID: String, delta: CGPoint) {
        guard delta != .zero, var scope = activeWorkingScope, scope.kind == .zone(zoneID) else { return }
        scope.worldRect = scope.worldRect.offsetBy(dx: delta.x, dy: delta.y)
        scope.camera.offset.x -= delta.x * scope.camera.scale
        scope.camera.offset.y -= delta.y * scope.camera.scale
        activeWorkingScope = scope
    }

    /// Moves a zone and every enclosed group leader together by `worldDelta`, registering a single `"Move Zone"` undo step.
    /// `layPiles()` carries stacked cards and split halves cleanly with their leaders.
    @discardableResult func moveZone(id: String, by worldDelta: CGPoint, undoable: Bool = true) -> [CGWindowID] {
        guard free(.positions), var zone = zoneStore.zone(id: id) else { return [] }
        let beforeRect = zone.worldRect
        let leaders = zoneLeaderTiles(id)
        let members = tilesInZone(id)
        let beforePositions = Dictionary(uniqueKeysWithValues: leaders.map { ($0.id, $0.layer.position) })
        zone = zone.moved(by: worldDelta)
        zoneStore.upsert(zone)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in leaders {
            let p = t.layer.position
            put(t, CGPoint(x: p.x + worldDelta.x, y: p.y + worldDelta.y))
        }
        CATransaction.commit()
        layPiles()
        layoutZones()
        updateWorkingScopeAfterZoneMove(zoneID: id, delta: worldDelta)
        savePlaces()
        layoutMap()

        if undoable {
            registerZoneMoveUndo(
                zoneID: id, fromRect: beforeRect, toRect: zone.worldRect,
                tileBefore: beforePositions)
        }
        return members.map(\.id)
    }

    private func registerZoneMoveUndo(
        zoneID: String, fromRect: CGRect, toRect: CGRect, tileBefore: [CGWindowID: CGPoint]
    ) {
        undoStep("Move Zone") {
            $0.registerUndo(withTarget: self) { v in
                if v.splitPair != nil { v.endSplitPair(animated: false) }
                v.gather(follow: false)
                if var z = v.zoneStore.zone(id: zoneID) {
                    z.worldRect = fromRect
                    v.zoneStore.upsert(z)
                }
                var curPositions: [CGWindowID: CGPoint] = [:]
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for (tid, oldPos) in tileBefore {
                    if let t = v.tiles[tid] {
                        curPositions[tid] = t.layer.position
                        v.put(t, oldPos)
                    }
                }
                CATransaction.commit()
                v.layPiles()
                v.layoutZones()
                v.updateWorkingScopeAfterZoneMove(
                    zoneID: zoneID,
                    delta: CGPoint(x: fromRect.origin.x - toRect.origin.x, y: fromRect.origin.y - toRect.origin.y))
                v.savePlaces()
                v.layoutMap()
                v.registerZoneMoveUndo(
                    zoneID: zoneID, fromRect: toRect, toRect: fromRect, tileBefore: curPositions)
            }
        }
    }

    /// Toggles Conceal (Hide Contents) on a zone and all enclosed windows, reusing Chukki's `Conceal.swift` frost.
    /// Rejects before mutating state if any enclosed window currently owns Page Full.
    func toggleZoneConceal(id: String, at viewPoint: CGPoint? = nil) {
        let rt = zoneRuntime()
        guard var zone = rt.store.zone(id: id) else { return }
        let wantHide = !zone.concealed
        let members = tilesInZone(id)
        if wantHide, members.contains(where: { page?.id == $0.id }) {
            showToast(Copy.Toast.hideNotNow)
            return
        }
        zone.concealed = wantHide
        if !wantHide {
            zone.autoHiddenByShare = false
            rt.autoHiddenTiles[id] = nil
            if rt.lastShareState { rt.manuallyRevealedDuringShare.insert(id) }
        } else {
            rt.manuallyRevealedDuringShare.remove(id)
        }
        rt.store.upsert(zone)
        applyZoneConcealState(zoneID: id, hide: wantHide, onlyIDs: nil, at: viewPoint)
        layoutZones()
        if selectedZoneID == id { layoutZoneActionBar() }
        haptic(.change)
        postZoneAnnouncement("\(zone.name) \(wantHide ? "hidden" : "shown")")
    }

    private func applyZoneConcealState(
        zoneID: String, hide: Bool, onlyIDs: Set<CGWindowID>? = nil, at viewPoint: CGPoint? = nil
    ) {
        let members = tilesInZone(zoneID)
        let scoped = onlyIDs.map { allowed in members.filter { allowed.contains($0.id) } } ?? members
        let toToggle = scoped.filter { isConcealed($0) != hide }
        guard !toToggle.isEmpty else { return }
        // Use existing Conceal flow for live tiles; also sync concealed set cleanly for synthetic offscreen tiles.
        let realWindows = toToggle.filter { $0.window != nil && !$0.closing }
        if !realWindows.isEmpty {
            toggleConcealed(realWindows, at: viewPoint)
        }
        for t in toToggle where t.window == nil {
            if hide {
                concealed.insert(String(t.id))
                frost(t)
                setPaused(t, .concealed)
            } else {
                concealed.remove(String(t.id))
                t.frost?.removeFromSuperlayer()
                t.frost = nil
                setPaused(t, nil)
            }
        }
    }

    /// Synchronizes zones marked `autoHideOnShare` against active browser recording/sharing OR desktop app calls.
    /// Tracks per-tile ownership in `autoHiddenTiles` so share-end NEVER reveals manually concealed windows.
    @discardableResult func syncZonesWithScreenShare(
        isSharing: Bool? = nil, desktopSharing: Bool? = nil
    ) -> (hidden: [String], shown: [String]) {
        let rt = zoneRuntime()
        if let desktopSharing { rt.desktopSharing = desktopSharing }
        let browserShare = tiles.values.contains { $0.media == .recording }
        let activeShare = isSharing ?? (browserShare || rt.desktopSharing)
        let starts = activeShare && !rt.lastShareState
        rt.lastShareState = activeShare
        if !activeShare { rt.manuallyRevealedDuringShare.removeAll() }
        var zones = rt.store.zones
        // hidden by hand, and one window shown again since: not hidden. At the start only: what you show in a share stays
        for i in zones.indices
        where starts && zones[i].autoHideOnShare && !zones[i].autoHiddenByShare && zones[i].concealed
            && tilesInZone(zones[i].id).contains(where: { !isConcealed($0) })
        { zones[i].concealed = false }
        let result = reconcileZonesForScreenShare(
            zones: zones, isSharing: activeShare, skipHideIDs: rt.manuallyRevealedDuringShare)
        guard !result.toHideIDs.isEmpty || !result.toShowIDs.isEmpty else {
            return ([], [])
        }
        rt.store.replaceAll(result.zones)
        for id in result.toHideIDs {
            let newlyHidden = Set(tilesInZone(id).filter { !isConcealed($0) && page?.id != $0.id }.map(\.id))
            rt.autoHiddenTiles[id] = newlyHidden
            if !newlyHidden.isEmpty {
                applyZoneConcealState(zoneID: id, hide: true, onlyIDs: newlyHidden)
            }
        }
        for id in result.toShowIDs {
            let owned = rt.autoHiddenTiles.removeValue(forKey: id) ?? []
            if !owned.isEmpty {
                applyZoneConcealState(zoneID: id, hide: false, onlyIDs: owned)
            }
        }
        layoutZones()
        if !result.toHideIDs.isEmpty {
            postZoneAnnouncement(
                "Hidden \(result.toHideIDs.count) zone\(result.toHideIDs.count == 1 ? "" : "s") for screen share")
        } else if !result.toShowIDs.isEmpty {
            postZoneAnnouncement("Restored \(result.toShowIDs.count) zone\(result.toShowIDs.count == 1 ? "" : "s")")
        }
        return (result.toHideIDs, result.toShowIDs)
    }

    /// Removes a closed tile ID from any zone's share-auto-hidden ownership map.
    func clearAutoHiddenZoneTile(_ id: CGWindowID) {
        let rt = zoneRuntime()
        for key in Array(rt.autoHiddenTiles.keys) {
            rt.autoHiddenTiles[key]?.remove(id)
        }
    }

    /// Drops `id` from share-auto-hide ownership on manual reveal, clearing `concealed` / `autoHiddenByShare`
    /// once no auto-hidden (or concealed) tiles remain so a later share-end never surprises the user.
    func noteZoneTileRevealed(_ id: CGWindowID) {
        let rt = zoneRuntime()
        var touched = false
        for key in Array(rt.autoHiddenTiles.keys) {
            guard rt.autoHiddenTiles[key]?.remove(id) != nil else { continue }
            touched = true
            let remaining = rt.autoHiddenTiles[key] ?? []
            let members = tilesInZone(key)
            if remaining.isEmpty || members.allSatisfy({ !isConcealed($0) }) {
                rt.autoHiddenTiles[key] = nil
                if rt.lastShareState { rt.manuallyRevealedDuringShare.insert(key) }
                if var zone = rt.store.zone(id: key), zone.concealed || zone.autoHiddenByShare {
                    zone.concealed = false
                    zone.autoHiddenByShare = false
                    rt.store.upsert(zone)
                }
            }
        }
        if touched { layoutZones() }
    }

    /// Lightweight camera-frame hook: skips completely when no zones exist or when panning without a zoom or mode change.
    func layoutZonesIfScaleChanged() {
        let rt = zoneRuntime()
        guard !rt.store.zones.isEmpty else { return }
        let hideNow = CanvasZone.shouldHideZoneLayers(
            solidMode: bg.isHidden, immersed: immersed, splitActive: splitPair != nil,
            pageFullActive: page != nil, fanActive: fan != nil,
            noTiles: tiles.values.allSatisfy(\.closing))
        guard abs(cam.scale - rt.lastLayoutScale) > 0.005 || hideNow != rt.lastZonesHidden else {
            if let active = rt.renaming { positionZoneRenameField(id: active.zoneID) }
            return
        }
        layoutZones()
    }

    private func memberStripPresence(for members: [Tile]) -> CGFloat {
        guard !members.isEmpty else { return 0 }
        let s = cam.scale
        var best: CGFloat = 0
        // Strictly resting tile screen width — never `t.strip.opacity` or `hovered` — so hovering a tile inside a
        // zoomed-out Zone never balloons the Zone's top height.
        for t in members where !t.strip.isHidden {
            let p = CanvasZone.stripPresence(
                maxScreenWidth: t.layer.bounds.width * s,
                maxScreenHeight: t.layer.bounds.height * s)
            if p > best { best = p }
            if best >= 1 { break }
        }
        return best
    }

    /// Tracks pointer hover over zone headers to smoothly reveal hover-only `Fill` + `Hide` header controls.
    func hoverZone(at viewPoint: CGPoint?) {
        let rt = zoneRuntime()
        guard !rt.store.zones.isEmpty, !bg.isHidden, !immersed, splitPair == nil, full == nil, page == nil,
            fan == nil
        else {
            if hoveredZoneID != nil {
                hoveredZoneID = nil
                layoutZones()
            }
            return
        }
        let nextID: String? = viewPoint.flatMap { p in
            let wp = cam.toWorld(p)
            return rt.store.zones.reversed().first { zone in
                displayZone(for: zone).headerRect(camScale: cam.scale).contains(wp)
            }?.id
        }
        guard nextID != hoveredZoneID else { return }
        let prevID = hoveredZoneID
        hoveredZoneID = nextID
        CATransaction.begin()
        CATransaction.setAnimationDuration(nextID != nil ? Tokens.hoverReveal : Tokens.hoverOut)
        CATransaction.setAnimationTimingFunction(Tokens.uiEaseOut)
        for zid in [prevID, nextID].compactMap({ $0 }) {
            guard let zone = rt.store.zone(id: zid), let layer = rt.layers[zid] else { continue }
            let members = tilesInZone(zid)
            let isHov = zid == nextID
            let isSel = zid == selectedZoneID
            let presence = memberStripPresence(for: members)
            layer.update(
                zone: zone, memberCount: members.count, camScale: cam.scale,
                light: Settings.shared.theme.light, ink: ink,
                backingScale: window?.backingScaleFactor ?? 2.0,
                memberMaxY: members.map(\.layer.frame.maxY).max(),
                memberStripsVisible: presence > 0.01, stripPresence: presence,
                hovered: isHov, selected: isSel)
        }
        CATransaction.commit()
    }

    private func displayZone(for zone: CanvasZone, members: [Tile]? = nil) -> CanvasZone {
        let list = members ?? tilesInZone(zone.id)
        let presence = memberStripPresence(for: list)
        let targetScale = fly?.to.scale ?? cam.scale
        return zone.visualZone(
            memberMaxY: list.map(\.layer.frame.maxY).max(), camScale: targetScale,
            memberStripsVisible: presence > 0.01, stripPresence: presence)
    }

    /// Synchronizes world-space `CanvasZoneLayer`s behind tiles (0 GPU blur, 0 NSVisualEffectView).
    /// Safe to call from `apply(flying:)`, `paintTheme()`, and tile layout updates.
    func layoutZones(moving: Bool = false) {
        let rt = zoneRuntime()
        let activeIDs = Set(rt.store.zones.map(\.id))
        for (id, layer) in rt.layers where !activeIDs.contains(id) {
            layer.removeFromSuperlayer()
            rt.layers[id] = nil
        }
        guard !rt.store.zones.isEmpty else {
            if rt.renaming != nil { endZoneRename(commit: false) }
            rt.lastLayoutScale = -1
            rt.lastZonesHidden = false
            return
        }
        let hideNow = CanvasZone.shouldHideZoneLayers(
            solidMode: bg.isHidden, immersed: immersed, splitActive: splitPair != nil,
            pageFullActive: page != nil, fanActive: fan != nil,
            noTiles: tiles.values.allSatisfy(\.closing))
        rt.lastZonesHidden = hideNow
        if hideNow {
            if rt.renaming != nil { endZoneRename(commit: true) }
            if let drag = rt.dragging {
                rt.dragging = nil
                if let zone = rt.store.zone(id: drag.zoneID) {
                    rt.layers[drag.zoneID]?.setHighlighted(
                        false, zone: zone, light: Settings.shared.theme.light, ink: ink)
                }
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in rt.layers.values { layer.isHidden = true }
            CATransaction.commit()
            return
        }
        rt.lastLayoutScale = cam.scale
        let light = Settings.shared.theme.light
        let inkColor = ink
        let backing = window?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var clearedConcealed = false
        for var zone in rt.store.zones {
            let members = tilesInZone(zone.id)
            if zone.concealed, !members.isEmpty, members.allSatisfy({ !isConcealed($0) }) {
                zone.concealed = false
                zone.autoHiddenByShare = false
                rt.autoHiddenTiles[zone.id] = nil
                rt.store.upsert(zone, persist: false)
                clearedConcealed = true
            }
            let layer: CanvasZoneLayer
            if let existing = rt.layers[zone.id] {
                layer = existing
                if layer.superlayer !== world {
                    world.insertSublayer(layer, at: 0)
                }
            } else {
                layer = CanvasZoneLayer(zoneID: zone.id)
                world.insertSublayer(layer, at: 0)
                rt.layers[zone.id] = layer
            }
            layer.isHidden = false
            let presence = memberStripPresence(for: members)
            layer.update(
                zone: zone, memberCount: members.count, camScale: cam.scale,
                light: light, ink: inkColor, backingScale: backing,
                memberMaxY: members.map(\.layer.frame.maxY).max(),
                memberStripsVisible: presence > 0.01, stripPresence: presence,
                hovered: hoveredZoneID == zone.id,
                selected: selectedZoneID == zone.id,
                moving: moving)
            if rt.renaming?.zoneID == zone.id {
                layer.titleLayer.isHidden = true
                positionZoneRenameField(id: zone.id)
            } else if layer.titleLayer.isHidden {
                layer.titleLayer.isHidden = false
            }
        }
        if clearedConcealed { rt.store.save() }
        CATransaction.commit()
    }

    /// Handles pointer-down on a zone header, Fill/Hide header buttons, or empty zone interior. Returns true when consumed.
    func handleZoneMouseDown(at viewPoint: CGPoint) -> Bool {
        guard !bg.isHidden && !immersed && splitPair == nil && full == nil && page == nil && fan == nil,
            !tiles.values.allSatisfy(\.closing)
        else {
            return false
        }
        let rt = zoneRuntime()
        guard !rt.store.zones.isEmpty else { return false }
        let hit = underPointer(viewPoint)
        guard hit.0 != .bar, hit.1 == nil, headerTile(at: viewPoint) == nil else {
            if hit.0 != .bar, selectedZoneID != nil { selectedZoneID = nil }
            return false
        }
        let wp = cam.toWorld(viewPoint)
        for zone in rt.store.zones.reversed() {
            let dz = displayZone(for: zone)
            // Never accept clicks on invisible/faded-out zone headers or buttons when zoomed out or tiny.
            guard CanvasZone.headerPresence(for: dz.worldRect, camScale: cam.scale) > 0.05 else { continue }
            if dz.hideButtonRect(camScale: cam.scale).contains(wp) {
                toggleZoneConceal(id: zone.id, at: viewPoint)
                if selectedZoneID == zone.id { layoutZoneActionBar() }
                return true
            }
            if dz.fillButtonRect(camScale: cam.scale).contains(wp), !tilesInZone(zone.id).isEmpty {
                fillZone(id: zone.id)
                return true
            }
            if dz.headerRect(camScale: cam.scale).contains(wp) {
                if NSApp.currentEvent?.clickCount == 2 {
                    beginZoneRename(id: zone.id)
                    return true
                }
                let leaders = zoneLeaderTiles(zone.id)
                let starts = Dictionary(uniqueKeysWithValues: leaders.map { ($0.id, $0.layer.position) })
                rt.dragging = (zone.id, viewPoint, wp, wp, zone.worldRect, starts, false)
                rt.layers[zone.id]?.setHighlighted(true, zone: zone, light: Settings.shared.theme.light, ink: ink)
                return true
            }
        }
        // Single-click inside a zone's empty frame selects that zone on mouseUp; dragging starts a marquee box
        // instead so users can drag-select windows (including hidden/concealed ones) inside a Zone.
        // Never arm pending selection over minimap, stack openers, resize corners, moved-out marks, or double-clicks.
        rt.pendingSelectZone = nil
        let addsSelection =
            NSApp.currentEvent.map { !$0.modifierFlags.isDisjoint(with: [.shift, .command]) } ?? false
        let isDoubleClick = NSApp.currentEvent?.clickCount == 2
        if !addsSelection, !isDoubleClick,
            mapPoint(at: viewPoint) == nil, opener(at: viewPoint) == nil, outMark(at: viewPoint) == nil
        {
            for zone in rt.store.zones.reversed() {
                let dz = displayZone(for: zone)
                if dz.worldRect.contains(wp) {
                    rt.pendingSelectZone = (zone.id, viewPoint)
                    return false
                }
            }
        }
        if selectedZoneID != nil { selectedZoneID = nil }
        return false
    }

    func clearPendingZoneSelect() {
        zoneRuntime().pendingSelectZone = nil
    }

    func cancelZoneDrag(restore: Bool = false) {
        let rt = zoneRuntime()
        rt.pendingSelectZone = nil
        guard let drag = rt.dragging else { return }
        rt.dragging = nil
        guard var zone = rt.store.zone(id: drag.zoneID) else { return }
        rt.layers[zone.id]?.setHighlighted(false, zone: zone, light: Settings.shared.theme.light, ink: ink)
        let movedScreen = hypot(
            (zone.worldRect.origin.x - drag.startZoneRect.origin.x) * cam.scale,
            (zone.worldRect.origin.y - drag.startZoneRect.origin.y) * cam.scale)
        if restore || movedScreen <= 4 || zone.worldRect == drag.startZoneRect {
            if drag.activated {
                zone.worldRect = drag.startZoneRect
                rt.store.upsert(zone, persist: false)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for (tid, pos) in drag.tileStartPositions {
                    if let t = tiles[tid] { put(t, pos) }
                }
                CATransaction.commit()
                layPiles()
                layoutZones()
                layoutMap()
            }
        } else {
            rt.store.save()
            registerZoneMoveUndo(
                zoneID: zone.id, fromRect: drag.startZoneRect, toRect: zone.worldRect,
                tileBefore: drag.tileStartPositions)
            updateWorkingScopeAfterZoneMove(
                zoneID: zone.id,
                delta: CGPoint(
                    x: zone.worldRect.origin.x - drag.startZoneRect.origin.x,
                    y: zone.worldRect.origin.y - drag.startZoneRect.origin.y))
            savePlaces()
            layoutMap()
        }
    }

    /// Handles pointer-drag while dragging a zone header, moving the zone and all enclosed tiles together 1:1.
    /// Keeps zone updates in memory during drag and persists once in `handleZoneMouseUp`.
    func handleZoneMouseDragged(at viewPoint: CGPoint) -> Bool {
        let rt = zoneRuntime()
        if let pending = rt.pendingSelectZone,
            hypot(viewPoint.x - pending.downAt.x, viewPoint.y - pending.downAt.y) >= 2.5
        {
            rt.pendingSelectZone = nil
        }
        guard var drag = rt.dragging else { return false }
        guard !bg.isHidden && !immersed && splitPair == nil && full == nil && page == nil && fan == nil,
            var zone = rt.store.zone(id: drag.zoneID)
        else {
            rt.dragging = nil
            if let z = rt.store.zone(id: drag.zoneID) {
                rt.layers[drag.zoneID]?.setHighlighted(false, zone: z, light: Settings.shared.theme.light, ink: ink)
            }
            return false
        }
        // Don't nudge windows or the zone rect until pointer movement crosses the 4 pt click-vs-drag dead zone.
        if !drag.activated {
            guard hypot(viewPoint.x - drag.downViewPoint.x, viewPoint.y - drag.downViewPoint.y) > 4 else {
                return true
            }
            guard free(.positions) else {
                rt.dragging = nil
                rt.layers[zone.id]?.setHighlighted(false, zone: zone, light: Settings.shared.theme.light, ink: ink)
                pressOver = true
                return true
            }
            drag.activated = true
            drag.lastWorld = drag.startWorld
        }
        let wp = cam.toWorld(viewPoint)
        let step = CGPoint(x: wp.x - drag.lastWorld.x, y: wp.y - drag.lastWorld.y)
        guard abs(step.x) > 0.01 || abs(step.y) > 0.01 else {
            rt.dragging = drag
            return true
        }
        drag.lastWorld = wp
        rt.dragging = drag
        zone = zone.moved(by: step)
        rt.store.upsert(zone, persist: false)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tid in drag.tileStartPositions.keys {
            if let t = tiles[tid] {
                put(t, CGPoint(x: t.layer.position.x + step.x, y: t.layer.position.y + step.y))
            }
        }
        CATransaction.commit()
        layPiles()
        layoutZones()
        layoutMap()
        return true
    }

    /// Finishes an active zone header drag, persisting once and registering one `"Move Zone"` undo step.
    /// A click with drag <= 4 screen pt selects the zone and raises the curated Zone Action Bar.
    func handleZoneMouseUp(at viewPoint: CGPoint) -> Bool {
        let rt = zoneRuntime()
        if let pending = rt.pendingSelectZone {
            rt.pendingSelectZone = nil
            if rt.store.zone(id: pending.id) != nil {
                selectedZoneID = pending.id
                haptic(.press)
                return true
            }
        }
        guard let drag = rt.dragging else { return false }
        rt.dragging = nil
        if var zone = rt.store.zone(id: drag.zoneID) {
            rt.layers[zone.id]?.setHighlighted(false, zone: zone, light: Settings.shared.theme.light, ink: ink)
            let movedScreen = hypot(
                (zone.worldRect.origin.x - drag.startZoneRect.origin.x) * cam.scale,
                (zone.worldRect.origin.y - drag.startZoneRect.origin.y) * cam.scale)
            if movedScreen > 4, zone.worldRect != drag.startZoneRect {
                rt.store.save()
                registerZoneMoveUndo(
                    zoneID: zone.id, fromRect: drag.startZoneRect, toRect: zone.worldRect,
                    tileBefore: drag.tileStartPositions)
                updateWorkingScopeAfterZoneMove(
                    zoneID: zone.id,
                    delta: CGPoint(
                        x: zone.worldRect.origin.x - drag.startZoneRect.origin.x,
                        y: zone.worldRect.origin.y - drag.startZoneRect.origin.y))
                savePlaces()
                layoutMap()
                haptic(.snap)
            } else {
                if drag.activated, zone.worldRect != drag.startZoneRect {
                    zone.worldRect = drag.startZoneRect
                    rt.store.upsert(zone, persist: false)
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    for (tid, pos) in drag.tileStartPositions {
                        if let t = tiles[tid] { put(t, pos) }
                    }
                    CATransaction.commit()
                    layPiles()
                    layoutZones()
                    layoutMap()
                }
                selectedZoneID = zone.id
                haptic(.press)
            }
        }
        return true
    }

    /// Builds VoiceOver accessibility elements for all active CanvasZones (to append to CanvasView.accessibilityChildren).
    func zoneAccessibilityElements() -> [NSAccessibilityElement] {
        guard !bg.isHidden && !immersed && splitPair == nil && full == nil && page == nil && fan == nil,
            !tiles.values.allSatisfy(\.closing), !canvasZones.isEmpty
        else { return [] }
        return canvasZones.map { zone in
            let members = tilesInZone(zone.id)
            let dz = displayZone(for: zone, members: members)
            let vr = cam.toView(dz.worldRect)
            let screenRect = window?.convertToScreen(convert(vr, to: nil)) ?? vr
            return ZoneAccessibilityElement(
                zone: dz, memberCount: members.count, screenFrame: screenRect, canvas: self)
        }
    }

    /// Builds a right-click context menu when right-clicking a zone header, or nil if `viewPoint` is outside zone headers.
    func zoneContextMenu(at viewPoint: CGPoint) -> NSMenu? {
        guard !bg.isHidden && !immersed && splitPair == nil && full == nil && page == nil && fan == nil else {
            return nil
        }
        guard underPointer(viewPoint).1 == nil, headerTile(at: viewPoint) == nil else { return nil }
        let wp = cam.toWorld(viewPoint)
        guard
            let zone = canvasZones.reversed().first(where: { zone in
                displayZone(for: zone).headerRect(camScale: cam.scale).contains(wp)
            })
        else {
            return nil
        }
        let menu = NSMenu(title: zone.name)
        let n = tilesInZone(zone.id).count
        let th = Settings.shared.theme
        let fillItem = NSMenuItem(
            title: "Fill Screen", action: #selector(zoneFillScreenItem(_:)), keyEquivalent: "")
        fillItem.target = self
        fillItem.representedObject = zone.id
        fillItem.isEnabled = n > 0
        fillItem.image = NSImage(
            systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        menu.addItem(fillItem)

        let arrangeMenu = NSMenu(title: "Arrange")
        for k in [Layout.grid, .profile, .around, .recent, .fill] {
            let item = arrangeMenu.addItem(
                withTitle: k.title, action: #selector(zoneArrangeBarItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = k.index
            item.representedObject = zone.id
            item.isEnabled = n > 0
        }
        arrangeMenu.addItem(.separator())
        let fitCam = arrangeMenu.addItem(
            withTitle: "Fit Camera Only", action: #selector(zoneFitCameraItem(_:)), keyEquivalent: "")
        fitCam.target = self
        fitCam.representedObject = zone.id
        let arrangeRoot = NSMenuItem(title: "Arrange", action: nil, keyEquivalent: "")
        arrangeRoot.submenu = arrangeMenu
        menu.addItem(arrangeRoot)

        let selectAll = NSMenuItem(
            title: "Select All Windows (\(n))", action: #selector(zoneSelectAllWindowsItem(_:)), keyEquivalent: "")
        selectAll.target = self
        selectAll.representedObject = zone.id
        selectAll.isEnabled = n > 0
        menu.addItem(selectAll)
        menu.addItem(.separator())

        let toggle = NSMenuItem(
            title: zone.concealed ? "Show All Windows" : "Hide All Windows",
            action: #selector(zoneToggleConcealItem(_:)), keyEquivalent: "")
        toggle.target = self
        toggle.representedObject = zone.id
        menu.addItem(toggle)

        let rename = NSMenuItem(
            title: "Rename Zone\u{2026}", action: #selector(zoneRenameItem(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = zone.id
        menu.addItem(rename)

        let autoHide = NSMenuItem(
            title: "Auto-Hide on Screen Share",
            action: #selector(zoneToggleAutoHideItem(_:)), keyEquivalent: "")
        autoHide.target = self
        autoHide.state = zone.autoHideOnShare ? .on : .off
        autoHide.representedObject = zone.id
        menu.addItem(autoHide)

        let colourMenu = NSMenu(title: "Colour")
        for (idx, name) in CanvasZone.paletteNames.enumerated() {
            let item = NSMenuItem(title: name, action: #selector(zonePickColorItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.representedObject = zone.id
            item.state = zone.colorIndex == idx ? .on : .off
            item.image = Chrome.swatch(CanvasZone.paletteColor(index: idx, light: th.light), key: "z-\(idx)")
            colourMenu.addItem(item)
        }
        let neutral = NSMenuItem(title: "Neutral", action: #selector(zonePickColorItem(_:)), keyEquivalent: "")
        neutral.target = self
        neutral.tag = -1
        neutral.representedObject = zone.id
        neutral.state = zone.colorIndex == -1 ? .on : .off
        neutral.image = Chrome.swatch(nil, key: "z-none")
        colourMenu.addItem(neutral)
        let colourRoot = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        colourRoot.submenu = colourMenu
        menu.addItem(colourRoot)

        menu.addItem(.separator())
        let remove = NSMenuItem(title: "Remove Zone", action: #selector(zoneRemoveItem(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = zone.id
        menu.addItem(remove)
        return menu
    }

    @objc private func zoneToggleConcealItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { toggleZoneConceal(id: id) }
    }

    private func positionZoneRenameField(id: String) {
        let rt = zoneRuntime()
        guard let active = rt.renaming, active.zoneID == id,
            let zone = rt.store.zone(id: id),
            let layer = rt.layers[id]
        else { return }
        let dz = displayZone(for: zone)
        let hr = dz.headerRect(camScale: cam.scale)
        let viewHR = cam.toView(hr)
        let geo = zoneHeaderGeometry(zone: dz, camScale: cam.scale)
        let titleLocalX: CGFloat = 24
        let screenW = max(120, min(260, geo.localWidth - titleLocalX - 80))
        let h: CGFloat = 24
        let fx = layer.headerLayer.isHidden ? viewHR.minX + 12 : viewHR.minX + titleLocalX * geo.invScale * cam.scale
        let fy = viewHR.midY - h / 2
        active.field.frame = NSRect(x: fx.rounded(), y: fy.rounded(), width: screenW.rounded(), height: h)
    }

    /// Starts inline renaming directly on the zone header (replaces modal `NSAlert`).
    func beginZoneRename(id: String) {
        let rt = zoneRuntime()
        guard let zone = rt.store.zone(id: id) else { return }
        endZoneRename(commit: false)
        if inside != nil { leaveTile(why: "zoneRename") }
        let th = Settings.shared.theme
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
        configureCenteredInput(
            field,
            font: Tokens.font((13, .semibold, 0)),
            textColor: th.ink.withAlphaComponent(Tokens.inkPrimary),
            placeholder: "Zone name",
            placeholderColor: th.ink.withAlphaComponent(Tokens.inkSecondary))
        field.wantsLayer = true
        field.layer?.backgroundColor =
            (th.light ? NSColor(white: 1, alpha: 0.92) : NSColor(white: 0.14, alpha: 0.94)).cgColor
        field.layer?.cornerRadius = 6
        field.layer?.cornerCurve = .continuous
        field.layer?.borderWidth = 1
        field.layer?.borderColor = Tokens.accent.cgColor
        field.stringValue = zone.name
        field.setAccessibilityLabel("Zone name")
        let delegate = ZoneRenameDelegate(canvas: self)
        field.delegate = delegate
        rt.renaming = (id, field, delegate)
        rt.layers[id]?.titleLayer.isHidden = true
        field.alphaValue = 0
        addSubview(field)
        positionZoneRenameField(id: id)
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.time(0.08)
            $0.timingFunction = easeOut
            field.animator().alphaValue = 1
        }
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Ends active inline zone rename, committing when requested and restoring first responder.
    func endZoneRename(commit: Bool) {
        let rt = zoneRuntime()
        guard let active = rt.renaming else { return }
        rt.renaming = nil
        let newText = active.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        active.field.delegate = nil
        active.field.isEnabled = false
        sink(active.field, Tokens.hoverOut, to: 0)
        rt.layers[active.zoneID]?.titleLayer.isHidden = false
        if commit, !newText.isEmpty {
            renameZone(id: active.zoneID, to: newText)
        } else {
            layoutZones()
        }
        if modal == nil, newWindowPopover == nil { window?.makeFirstResponder(self) }
    }

    var isRenamingZone: Bool { zoneRuntime().renaming != nil }

    @objc private func zoneRenameItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        beginZoneRename(id: id)
    }

    @objc private func zoneToggleAutoHideItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String, let z = zoneStore.zone(id: id) {
            setZoneAutoHideOnShare(id: id, enabled: !z.autoHideOnShare)
        }
    }

    @objc private func zonePickColorItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            setZoneColor(id: id, colorIndex: sender.tag)
        }
    }

    @objc private func zoneFillScreenItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { fillZone(id: id) }
    }

    @objc private func zoneRemoveItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { removeZone(id: id) }
    }

    /// Packs Zone members via `fillPlan`, refits `zone.worldRect` (respecting top-clearance invariant),
    /// glides to fill screen, activates `activeWorkingScope(.zone(id))`, and registers 1-step Undo.
    func fillZone(id: String) {
        guard free(.arrange), let zone = zoneStore.zone(id: id) else { return }
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        gather(follow: false)
        let leaders = zoneLeaderTiles(id)
        guard !leaders.isEmpty else {
            fitZoneCamera(id: id)
            return
        }
        if leaders.count == 1, let single = leaders.first {
            let beforeZones = zoneRectSnapshot()
            let refit = CanvasZone.enclosingRect(for: [block(single)])
            if refit != zone.worldRect {
                var next = beforeZones
                next[id] = refit
                restoreZoneRectSnapshot(next, animated: true)
                registerUndo("Fill Zone", centres(), zooms: zooms(), zones: beforeZones)
            }
            let tv = tileView(single)
            activeWorkingScope = WorkingScope(
                kind: .zone(id), camera: tv, worldRect: refit, label: zone.name)
            glide(to: tv)
            haptic(.land)
            return
        }
        let gap = Tokens.fillGap
        let clear = clearRoom(gap)
        let innerW = max(160, clear.width - CanvasZone.sidePadding * 2)
        let innerH = max(120, clear.height - CanvasZone.bottomPadding - CanvasZone.topPadding + CanvasView.header)
        let whole = { (t: Tile) -> CGSize in self.layoutNaturalSize(t) }
        let big = (leaders.first { $0 === focus } ?? leaders.max { ($0.used, $1.id) < ($1.used, $0.id) }).flatMap { f in
            leaders.firstIndex { $0 === f }
        }
        guard
            let plan = fillPlan(
                leaders.map(whole), in: CGSize(width: innerW, height: innerH),
                gap: gap, header: CanvasView.header, big: big)
        else {
            arrangeZone(id: id, kind: .grid)
            fitZoneCamera(id: id, activateScope: true)
            return
        }
        let before = centres()
        let beforeZooms = zooms()
        let beforeZones = zoneRectSnapshot()
        let memberIDs = Set(tilesInZone(id).map(\.id))
        let nonMembers =
            tiles.values.filter { !memberIDs.contains($0.id) }.map(\.layer.frame)
            + canvasZones.filter { $0.id != id }.map(\.worldRect)
        // Center the packed plan symmetrically inside the enclosing Zone rect so repeated Fill / Arrange clicks
        // are strictly idempotent (refitRect.mid == mid, 0.0 pt drift or shaking).
        let planMaxX = plan.map(\.maxX).max() ?? 0
        let planMaxY = plan.map(\.maxY).max() ?? 0
        let planMinX = plan.map(\.minX).min() ?? 0
        let planMinY = plan.map(\.minY).min() ?? 0
        let planW = max(0, planMaxX - planMinX)
        let planH = max(0, planMaxY - planMinY)
        var mid = CGPoint(x: zone.worldRect.midX.rounded(), y: zone.worldRect.midY.rounded())
        let plannedOuter = CGRect(
            x: mid.x - planW / 2 - CanvasZone.sidePadding,
            y: mid.y - planH / 2 - (CanvasZone.bottomPadding + CanvasZone.topPadding) / 2,
            width: planW + CanvasZone.sidePadding * 2,
            height: planH + CanvasZone.bottomPadding + CanvasZone.topPadding)
        let shift = clearBy(plannedOuter, nonMembers)
        mid = CGPoint(x: (mid.x + shift.x).rounded(), y: (mid.y + shift.y).rounded())
        let innerLeft = mid.x - (planMinX + planMaxX) / 2
        let innerTop = mid.y + (planMinY + planMaxY) / 2 - (CanvasZone.topPadding - CanvasZone.bottomPadding) / 2

        var to: [CGWindowID: (CGPoint, CGFloat)] = [:]
        var toCentresOnly: [CGWindowID: CGPoint] = [:]
        var toZoomsOnly: [CGWindowID: CGFloat] = [:]
        var memberRects: [CGRect] = []
        var pendingFitted: [CGWindowID: (CGFloat, CGFloat)] = [:]
        for (t, r) in zip(leaders, plan) {
            if let p = split(of: t) {
                let k = r.width / max(whole(t).width, 1)
                let mPt = CGPoint(x: innerLeft + r.midX, y: innerTop - r.midY)
                to[t.id] = (leftSpot(p, mid: mPt, zoom: k), k)
                toCentresOnly[t.id] = mPt
                toZoomsOnly[t.id] = k
                memberRects.append(
                    CGRect(x: innerLeft + r.minX, y: innerTop - r.maxY, width: r.width, height: r.height))
            } else {
                let c = pile(t) ?? [t]
                let own = { (m: Tile) -> CGFloat in
                    let sz = m.size
                    return min(r.width / max(sz.width, 1), r.height / max(sz.height, 1), 1)
                }
                let out = pileReach(
                    c.map { m in
                        let sz = m.size
                        let oz = own(m)
                        return CGSize(width: sz.width * oz, height: sz.height * oz)
                    },
                    step: pileOffset(1), snug: Tokens.pileSnug)
                let k = max(min((r.width - out.width) / r.width, (r.height - out.height) / r.height), 0.5)
                let w = r.width * k
                let h = r.height * k
                let ox = innerLeft + r.minX
                let oy = innerTop - r.minY - h
                let tSz = t.size
                let z = w / max(tSz.width, 1)
                let cPt = CGPoint(x: ox + w / 2, y: oy + h / 2)
                to[t.id] = (cPt, z)
                toCentresOnly[t.id] = cPt
                toZoomsOnly[t.id] = z
                memberRects.append(
                    CGRect(x: innerLeft + r.minX, y: innerTop - r.maxY, width: r.width, height: r.height))
                for m in c.dropFirst() { pendingFitted[m.id] = (own(m), m.zoom) }
            }
        }
        let refitRect = CanvasZone.enclosingRect(for: memberRects)
        var nextZones = beforeZones
        nextZones[id] = refitRect

        var targetCam = cam
        targetCam.scale = 1
        targetCam.look(at: CGPoint(x: refitRect.midX, y: refitRect.midY), in: bounds.size)
        targetCam.offset.y += clear.midY - bounds.height / 2
        targetCam.pin(refitRect)
        if isLayoutNoOp(
            leaders: leaders, toCentres: toCentresOnly, toZooms: toZoomsOnly,
            nextZones: nextZones, beforeZones: beforeZones)
        {
            activeWorkingScope = WorkingScope(
                kind: .zone(id), camera: targetCam, worldRect: refitRect, label: zone.name)
            if !cam.near(targetCam) { glide(to: targetCam) }
            return
        }
        for (mid, val) in pendingFitted { fitted[mid] = val }
        layPiles(Tokens.arrange, step: pileOffset(1), after: morph(to))
        restoreZoneRectSnapshot(nextZones, animated: true)
        registerUndo("Fill Zone", before, zooms: beforeZooms, zones: beforeZones)
        haptic(.land)
        syncLastLayout(.fill)
        layoutMap()
        savePlaces()

        activeWorkingScope = WorkingScope(
            kind: .zone(id), camera: targetCam, worldRect: refitRect, label: zone.name)
        glide(to: targetCam)
        if selectedZoneID == id { layoutZoneActionBar() }
        log("zone: fill screen \(zone.name), \(leaders.count) windows")
    }

    /// Arranges only the member tiles of `zoneID` using `kind` at uniform 1.0 zoom and refits the zone
    /// rectangle clear of other tiles/zones with 1-step Undo.
    func arrangeZone(id: String, kind: Layout) {
        if kind == .fill {
            fillZone(id: id)
            return
        }
        guard free(.arrange), let zone = zoneStore.zone(id: id) else { return }
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        gather(follow: false)
        let leaders = zoneLeaderTiles(id)
        guard !leaders.isEmpty else { return }
        let before = centres()
        let beforeZooms = zooms()
        let beforeZones = zoneRectSnapshot()
        let memberIDs = Set(tilesInZone(id).map(\.id))
        let nonMembers =
            tiles.values.filter { !memberIDs.contains($0.id) }.map(\.layer.frame)
            + canvasZones.filter { $0.id != id }.map(\.worldRect)
        let f = leaders.first { $0 === focus } ?? leaders.max { ($0.used, $1.id) < ($1.used, $0.id) }
        let mid = CGPoint(x: zone.worldRect.midX, y: zone.worldRect.midY)
        // Offset tile center downward by half the top/bottom padding asymmetry so enclosingRect stays centered at
        // `mid` and repeated Arrange clicks never march the Zone upward by +28 pt per click.
        let tileMid = CGPoint(
            x: mid.x, y: mid.y - (CanvasZone.topPadding - CanvasZone.bottomPadding) / 2)
        var to = arrangement(
            kind,
            leaders.map {
                LayoutItem(
                    id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used,
                    size: layoutNaturalSize($0))
            }, around: tileMid, focus: f?.id)
        let memberRects = leaders.compactMap { t -> CGRect? in
            guard let c = to[t.id] else { return nil }
            let s = layoutNaturalSize(t)
            return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
        }
        var refit = CanvasZone.enclosingRect(for: memberRects)
        let shift = clearBy(refit, nonMembers)
        if shift != .zero {
            to = to.mapValues { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
            refit = refit.offsetBy(dx: shift.x, dy: shift.y)
        }
        var nextZones = beforeZones
        nextZones[id] = refit
        let targetCam = allView(refit)
        if isLayoutNoOp(leaders: leaders, toCentres: to, nextZones: nextZones, beforeZones: beforeZones) {
            if activeWorkingScope?.kind == .zone(id) {
                activeWorkingScope = WorkingScope(
                    kind: .zone(id), camera: targetCam, worldRect: refit, label: zone.name)
            }
            if !cam.near(targetCam) { glide(to: targetCam) }
            return
        }
        let waits = applyNormalizedLayout(to, leaders: leaders, from: mid)
        restoreZoneRectSnapshot(nextZones, animated: true)
        layPiles(Tokens.arrange, step: pileOffset(targetCam.scale), after: waits)
        let zoomsChanged = zooms() != beforeZooms
        registerUndo(
            "Arrange Zone", before, zooms: zoomsChanged ? beforeZooms : nil, zones: beforeZones)
        if activeWorkingScope?.kind == .zone(id) {
            activeWorkingScope = WorkingScope(
                kind: .zone(id), camera: targetCam, worldRect: refit, label: zone.name)
        }
        haptic(.land)
        syncLastLayout(kind)
        layoutMap()
        savePlaces()
        glide(to: targetCam)
    }

    /// Frames `zoneID` with the camera without altering tile positions or sizes.
    func fitZoneCamera(id: String, activateScope: Bool = false) {
        guard free(.view), let zone = zoneStore.zone(id: id) else { return }
        let dz = displayZone(for: zone)
        let target = allView(dz.worldRect)
        if activateScope {
            activeWorkingScope = WorkingScope(
                kind: .zone(id), camera: target, worldRect: dz.worldRect, label: zone.name)
        }
        glide(to: target)
    }

    /// Curated 36 pt bottom-center Zone Action Bar matching PickBar's exact glass slot (mutually exclusive with PickBar):
    /// `[● Zone 1  4 | Fill Screen | Arrange ▾ | Colour ▾ | Hide/Show | ⋯ | ×]`.
    func layoutZoneActionBar() {
        let host = workingScopeHost(for: self)
        defer {
            layoutClock()
            layoutWorkingScopeChip()
            layoutToastAndCoach()
            playBar?.place()
        }
        guard let zid = host.selectedZoneID, let zone = zoneStore.zone(id: zid),
            chosen.isEmpty, fan == nil, !isFocusedOrSingleTileView()
        else {
            if let bar = host.zoneActionBar {
                host.zoneActionBar = nil
                host.zoneActionBarSig = ""
                sink(bar, Tokens.panelClose)
            }
            return
        }
        let members = tilesInZone(zid)
        let n = members.count
        let th = Settings.shared.theme
        let left: CGFloat =
            Settings.shared.string(.toolbarPlace) == "Left" ? (toolbar?.frame.maxX ?? Shelf.edge) : Shelf.edge
        let right = bounds.maxX - Shelf.edge - rightDockClearance() - (playBar == nil ? 0 : PlayBar.least + Shelf.gap)
        let room = right - left - 32
        let sig =
            "\(zid)-\(zone.name)-\(zone.colorIndex)-\(zone.concealed)-\(zone.autoHideOnShare)-\(n)-\(Int((room / 40).rounded()))-\(th.name)-\(solidMaterials)"
        if let bar = host.zoneActionBar, host.zoneActionBarSig == sig {
            let px = max(min(((bounds.width - bar.frame.width) / 2).rounded(), right - 8 - bar.frame.width), left + 8)
            bar.setFrameOrigin(NSPoint(x: px, y: 16))
            return
        }

        let old = host.zoneActionBar
        let baseColor = CanvasZone.paletteColor(index: zone.colorIndex, light: th.light) ?? ink
        let amber = Tokens.semanticText(named: "Orange", light: th.light)

        func popUp(_ m: NSMenu, from b: Press) {
            let o = b.convert(NSPoint.zero, to: self)
            m.withIcons.popUp(positioning: m.items.last, at: CGPoint(x: o.x, y: CanvasView.aboveBar + 22), in: self)
        }
        func makeBtn(
            _ symbol: String, _ title: String, words: Bool, tint: NSColor? = nil, _ act: @escaping (Press) -> Void
        ) -> Press {
            let b = Press(title: words ? title : "") {}
            b.act = { [weak b] in if let b { act(b) } }
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
            b.imagePosition = words ? .imageLeading : .imageOnly
            b.imageHugsTitle = true
            b.isBordered = false
            b.font = Tokens.font(Tokens.pill)
            b.contentTintColor = tint ?? ink.withAlphaComponent(Tokens.inkPrimary)
            b.hoverInk = ink
            b.press = true
            b.wantsLayer = true
            b.setAccessibilityLabel(title)
            if !words { b.toolTip = title }
            b.frame.size = NSSize(width: words ? b.fittingSize.width.rounded(.up) + 18 : 28, height: 28)
            return b
        }

        // Lead button: [● Zone 1  4] -> click triggers inline rename.
        let leadTitle = "\(zone.name)  \(n)"
        let leadBtn = Press(title: leadTitle) { [weak self] in self?.beginZoneRename(id: zid) }
        leadBtn.isBordered = false
        leadBtn.font = Tokens.font(Tokens.pill)
        leadBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        leadBtn.hoverInk = ink
        leadBtn.press = true
        leadBtn.wantsLayer = true
        leadBtn.toolTip = "Click to rename zone"
        leadBtn.setAccessibilityLabel("Zone \(zone.name), \(n) \(n == 1 ? "window" : "windows")")
        let leadW = min(max(leadBtn.fittingSize.width.rounded(.up) + 22, 64), 160)
        leadBtn.frame = NSRect(x: 10, y: 4, width: leadW, height: 28)

        let dot = NSView(frame: NSRect(x: 12, y: 14, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = baseColor.cgColor

        func buildButtons(words: Bool) -> [Press] {
            let fill = makeBtn("arrow.up.left.and.arrow.down.right", "Fill Screen", words: words) { [weak self] _ in
                self?.fillZone(id: zid)
            }
            fill.isEnabled = n > 0
            let arrange = makeBtn("square.grid.2x2", "Arrange", words: words) { [weak self] b in
                guard let self else { return }
                let m = NSMenu(title: "Arrange")
                for k in [Layout.grid, .profile, .around, .recent, .fill] {
                    let i = m.addItem(
                        withTitle: k.title, action: #selector(self.zoneArrangeBarItem(_:)), keyEquivalent: "")
                    i.target = self
                    i.tag = k.index
                    i.representedObject = zid
                }
                m.addItem(.separator())
                let fit = m.addItem(
                    withTitle: "Fit Camera Only", action: #selector(self.zoneFitCameraItem(_:)), keyEquivalent: "")
                fit.target = self
                fit.representedObject = zid
                popUp(m, from: b)
            }
            arrange.isEnabled = n > 0
            let colour = makeBtn("paintpalette", "Colour", words: words) { [weak self] b in
                guard let self else { return }
                let m = NSMenu(title: "Colour")
                for (idx, name) in CanvasZone.paletteNames.enumerated() {
                    let i = m.addItem(withTitle: name, action: #selector(self.zonePickColorItem(_:)), keyEquivalent: "")
                    i.target = self
                    i.tag = idx
                    i.representedObject = zid
                    i.state = zone.colorIndex == idx ? .on : .off
                    i.image = Chrome.swatch(CanvasZone.paletteColor(index: idx, light: th.light), key: "z-\(idx)")
                }
                let neutral = m.addItem(
                    withTitle: "Neutral", action: #selector(self.zonePickColorItem(_:)), keyEquivalent: "")
                neutral.target = self
                neutral.tag = -1
                neutral.representedObject = zid
                neutral.state = zone.colorIndex == -1 ? .on : .off
                neutral.image = Chrome.swatch(nil, key: "z-none")
                popUp(m, from: b)
            }
            let hide = makeBtn(
                zone.concealed ? "eye" : "eye.slash",
                zone.concealed ? "Show" : "Hide",
                words: words,
                tint: zone.concealed ? amber : nil
            ) { [weak self] _ in
                self?.toggleZoneConceal(id: zid)
                self?.layoutZoneActionBar()
            }
            let more = makeBtn("ellipsis", "More", words: false) { [weak self] b in
                guard let self else { return }
                let m = NSMenu(title: "Zone Actions")
                let ren = m.addItem(
                    withTitle: "Rename Zone\u{2026}", action: #selector(self.zoneRenameItem(_:)), keyEquivalent: "")
                ren.target = self
                ren.representedObject = zid
                let auto = m.addItem(
                    withTitle: "Auto-Hide on Screen Share",
                    action: #selector(self.zoneToggleAutoHideItem(_:)), keyEquivalent: "")
                auto.target = self
                auto.representedObject = zid
                auto.state = zone.autoHideOnShare ? .on : .off
                let selAll = m.addItem(
                    withTitle: "Select All Windows (\(n))",
                    action: #selector(self.zoneSelectAllWindowsItem(_:)), keyEquivalent: "")
                selAll.target = self
                selAll.representedObject = zid
                selAll.isEnabled = n > 0
                m.addItem(.separator())
                let rem = m.addItem(
                    withTitle: "Remove Zone", action: #selector(self.zoneRemoveItem(_:)), keyEquivalent: "")
                rem.target = self
                rem.representedObject = zid
                popUp(m, from: b)
            }
            return [fill, arrange, colour, hide, more]
        }

        var btns = buildButtons(words: true)
        var totalW = btns.reduce(22 + leadW + 8 + 10 + 10 + 28 + 8) { $0 + $1.frame.width + 2 }
        if totalW > room {
            btns = buildButtons(words: false)
            totalW = btns.reduce(22 + leadW + 8 + 10 + 10 + 28 + 8) { $0 + $1.frame.width + 2 }
        }

        let (panel, content) = glass(NSSize(width: totalW, height: 36), radius: Tokens.Radius.toolbar)
        content.addSubview(dot)
        leadBtn.frame = NSRect(x: 22, y: 4, width: leadW, height: 28)
        content.addSubview(leadBtn)

        func addDiv(_ x: CGFloat) {
            let d = NSBox(frame: NSRect(x: x, y: 10, width: 1, height: 16))
            d.boxType = .separator
            content.addSubview(d)
        }
        var x = 22 + leadW + 6
        addDiv(x)
        x += 6
        for b in btns {
            b.setFrameOrigin(NSPoint(x: x, y: 4))
            content.addSubview(b)
            x += b.frame.width + 2
        }
        x += 2
        addDiv(x)
        x += 5
        let dismiss = makeBtn(
            "xmark.circle.fill", "Deselect zone", words: false, tint: ink.withAlphaComponent(Tokens.inkSecondary)
        ) { [weak self] _ in
            self?.selectedZoneID = nil
        }
        dismiss.setFrameOrigin(NSPoint(x: x, y: 4))
        content.addSubview(dismiss)

        let px = max(min(((bounds.width - totalW) / 2).rounded(), right - 8 - totalW), left + 8)
        panel.setFrameOrigin(NSPoint(x: px, y: 16))
        panel.autoresizingMask = [.minXMargin, .maxXMargin]
        panel.layer?.zPosition = 6
        panel.setAccessibilityElement(true)
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityLabel("Zone actions: \(zone.name)")
        host.zoneActionBar = panel
        host.zoneActionBarSig = sig
        if let old {
            addSubview(panel, positioned: .below, relativeTo: old)
            sink(old, Tokens.hoverOut, to: 0)
        } else {
            addSubview(panel)
            rise(panel)
        }
    }

    @objc private func zoneArrangeBarItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, Layout.allCases.indices.contains(sender.tag) else { return }
        arrangeZone(id: id, kind: Layout.allCases[sender.tag])
    }

    @objc private func zoneFitCameraItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { fitZoneCamera(id: id) }
    }

    @objc private func zoneSelectAllWindowsItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let ids = Set(tilesInZone(id).map(\.id))
        selectedZoneID = nil
        if !ids.isEmpty { choose(ids) }
    }

    private func postZoneAnnouncement(_ message: String) {
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
