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
    static let topPadding: CGFloat = 76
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

    /// Visual copy expanded upward only as needed at zoomed-out scales so the zone header keeps a 12 screen pt
    /// gap above member tile header strips without mutating persisted `worldRect` or tile membership.
    /// When `memberStripsVisible` is false (micro-zoom hidden strips), drops strip/gap padding so empty boxes
    /// do not balloon above hidden thumbnails.
    func visualZone(memberMaxY: CGFloat?, camScale: CGFloat, memberStripsVisible: Bool = true) -> CanvasZone {
        guard let maxMemberY = memberMaxY else { return self }
        var rect = worldRect
        let safeScale = max(camScale, 0.15)
        let stripScale = max(camScale, Camera.minScale)
        let invScale = min(max(1 / safeScale, 1.0), 3.0)
        let stripWorldH = memberStripsVisible ? CanvasView.header / stripScale : 0
        let gapWorldH = memberStripsVisible ? 12 / stripScale : 0
        let headerBandWorldH = (CanvasZone.headerHeight + 4) * invScale
        let requiredMaxY = maxMemberY + stripWorldH + gapWorldH + headerBandWorldH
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
    let hideButtonRect: CGRect
}

func zoneHeaderGeometry(zone: CanvasZone, camScale: CGFloat) -> ZoneHeaderGeometry {
    let rect = zone.worldRect
    let safeScale = max(camScale, 0.15)
    let invScale = min(max(1 / safeScale, 1.0), 3.0)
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
    return ZoneHeaderGeometry(
        invScale: invScale,
        localWidth: localWidth,
        localHeight: localHeight,
        topOffset: topOffset,
        headerRect: headerRect,
        hideButtonRect: hideRect)
}

/// Pure reconciliation for Auto-Hide on Screen Share: hides unmarked-concealed protected zones when sharing starts
/// and restores ONLY the zones that were auto-hidden when sharing stops (never unmasking manually hidden zones).
func reconcileZonesForScreenShare(
    zones: [CanvasZone], isSharing: Bool
) -> (zones: [CanvasZone], toHideIDs: [String], toShowIDs: [String]) {
    var updated = zones
    var toHide: [String] = []
    var toShow: [String] = []
    for i in updated.indices {
        if isSharing {
            if updated[i].autoHideOnShare, !updated[i].concealed {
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
    let togglePill = CALayer()
    let toggleLabel = CATextLayer()

    private var highlighted = false
    private var lastBorderSize: CGSize = .zero
    private var lastMeasuredTitle: String = ""
    private var lastMeasuredTitleW: CGFloat = 0
    private var lastShieldKey: String = ""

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

        togglePill.cornerRadius = 11
        togglePill.cornerCurve = .continuous
        togglePill.actions = Chrome.still("frame", "backgroundColor", "borderColor", "borderWidth")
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
        memberMaxY: CGFloat? = nil, memberStripsVisible: Bool = true
    ) {
        let displayZone = zone.visualZone(
            memberMaxY: memberMaxY, camScale: camScale, memberStripsVisible: memberStripsVisible)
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
        let fillAlpha: CGFloat = light ? 0.06 : 0.07
        fillLayer.backgroundColor = baseColor.withAlphaComponent(fillAlpha).cgColor

        let safeScale = max(camScale, 0.15)
        let strokePts: CGFloat = highContrast ? 1.5 : 1.0
        borderLayer.lineWidth = strokePts / safeScale
        let borderAlpha: CGFloat = highContrast ? 0.65 : (highlighted ? 0.55 : (light ? 0.30 : 0.26))
        borderLayer.strokeColor = baseColor.withAlphaComponent(borderAlpha).cgColor
        borderLayer.lineDashPattern =
            zone.concealed ? [NSNumber(value: Double(4 / safeScale)), NSNumber(value: Double(4 / safeScale))] : nil

        // Hide zone header completely once the zone shrinks below legible screen bounds.
        let screenW = bounds.width * camScale
        let screenH = bounds.height * camScale
        headerLayer.isHidden = screenW < 140 || screenH < 100

        // Shared header geometry so rendering and hit testing match at every zoom level.
        let geo = zoneHeaderGeometry(zone: displayZone, camScale: camScale)
        let invScale = geo.invScale
        let headerW = geo.localWidth
        let headerH = geo.localHeight
        headerLayer.bounds = CGRect(x: 0, y: 0, width: headerW, height: headerH)
        headerLayer.position = CGPoint(x: bounds.midX, y: bounds.maxY - (headerH * invScale) / 2 - geo.topOffset)
        headerLayer.setAffineTransform(CGAffineTransform(scaleX: invScale, y: invScale))

        let pixelScale = max(1, backingScale)
        titleLayer.contentsScale = pixelScale
        countLabel.contentsScale = pixelScale
        shareBadgeLabel.contentsScale = pixelScale
        toggleLabel.contentsScale = pixelScale
        shieldLayer.contentsScale = pixelScale

        dotLayer.frame = CGRect(x: 14, y: (headerH - 8) / 2, width: 8, height: 8)
        dotLayer.backgroundColor = baseColor.cgColor

        let toggleW: CGFloat = 54
        let toggleH: CGFloat = 22
        let toggleX = max(120, headerW - toggleW - 12)
        togglePill.frame = CGRect(x: toggleX, y: (headerH - toggleH) / 2, width: toggleW, height: toggleH)
        let amber = Tokens.semanticText(named: "Orange", light: light)
        if zone.concealed {
            togglePill.backgroundColor = amber.withAlphaComponent(highContrast ? 0.28 : 0.18).cgColor
            togglePill.borderWidth = highContrast ? 1.0 : Tokens.hairline
            togglePill.borderColor = amber.withAlphaComponent(highContrast ? 0.75 : 0.45).cgColor
            toggleLabel.foregroundColor = amber.cgColor
            toggleLabel.string = "Show"
        } else {
            togglePill.backgroundColor = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.08).cgColor
            togglePill.borderWidth = highContrast ? 1.0 : 0
            togglePill.borderColor = ink.withAlphaComponent(0.50).cgColor
            toggleLabel.foregroundColor = ink.withAlphaComponent(Tokens.inkPrimary).cgColor
            toggleLabel.string = "Hide"
        }
        toggleLabel.frame = CGRect(x: 0, y: 4, width: toggleW, height: 14)

        var rightCursor = toggleX - 6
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
    var dragging:
        (
            zoneID: String, startWorld: CGPoint, lastWorld: CGPoint,
            startZoneRect: CGRect, tileStartPositions: [CGWindowID: CGPoint]
        )?
    var lastShareState = false
    var desktopSharing = false
    /// Per-zone set of tile IDs hidden specifically by screen-share auto-hide (never includes manually hidden tiles).
    var autoHiddenTiles: [String: Set<CGWindowID>] = [:]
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

    /// Restores saved zone rectangles without dropping zone metadata.
    func restoreZoneRectSnapshot(_ snapshot: [String: CGRect]) {
        guard !snapshot.isEmpty else { return }
        var changed = false
        var updated = zoneStore.zones
        for i in updated.indices {
            if let r = snapshot[updated[i].id], updated[i].worldRect != r {
                updated[i].worldRect = r
                changed = true
            }
        }
        if changed { zoneStore.replaceAll(updated) }
        layoutZones()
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
    func expandContainingZone(for tile: Tile) {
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
        let rt = zoneRuntime()
        if rt.renaming?.zoneID == id { endZoneRename(commit: false) }
        guard let removed = rt.store.zone(id: id) else { return }
        rt.autoHiddenTiles[id] = nil
        rt.store.remove(id: id)
        rt.layers[id]?.removeFromSuperlayer()
        rt.layers[id] = nil
        haptic(.press)
        showToast("Removed zone \"\(removed.name)\"", action: "Undo") { [weak self] in
            self?.restoreZone(removed)
        }
        registerZoneRemoveUndo(removed)
        postZoneAnnouncement("Removed zone \(removed.name)")
    }

    private func restoreZone(_ zone: CanvasZone) {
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
                        let rt = v2.zoneRuntime()
                        rt.store.remove(id: zone.id)
                        rt.layers[zone.id]?.removeFromSuperlayer()
                        rt.layers[zone.id] = nil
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
    }

    /// Updates a zone's palette colour index (0...5 or -1 neutral).
    func setZoneColor(id: String, colorIndex: Int) {
        guard var zone = zoneStore.zone(id: id) else { return }
        zone.colorIndex = colorIndex
        zoneStore.upsert(zone)
        layoutZones()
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
        haptic(.change)
        postZoneAnnouncement(
            enabled
                ? "\(zone.name) will auto-hide on screen share"
                : "Auto-hide on screen share disabled for \(zone.name)")
    }

    /// Moves a zone and every enclosed group leader together by `worldDelta`, registering a single `"Move Zone"` undo step.
    /// `layPiles()` carries stacked cards and split halves cleanly with their leaders.
    @discardableResult func moveZone(id: String, by worldDelta: CGPoint, undoable: Bool = true) -> [CGWindowID] {
        guard var zone = zoneStore.zone(id: id) else { return [] }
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
        }
        rt.store.upsert(zone)
        applyZoneConcealState(zoneID: id, hide: wantHide, onlyIDs: nil, at: viewPoint)
        layoutZones()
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
        rt.lastShareState = activeShare
        let result = reconcileZonesForScreenShare(zones: rt.store.zones, isSharing: activeShare)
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

    private func memberStripsVisible(for members: [Tile]) -> Bool {
        guard !members.isEmpty else { return false }
        let s = cam.scale
        return members.contains { t in
            !t.strip.isHidden && t.strip.opacity > 0.05
                && t.layer.frame.width * s >= 110 && t.layer.frame.height * s >= 64
        }
    }

    private func displayZone(for zone: CanvasZone, members: [Tile]? = nil) -> CanvasZone {
        let list = members ?? tilesInZone(zone.id)
        return zone.visualZone(
            memberMaxY: list.map(\.layer.frame.maxY).max(), camScale: cam.scale,
            memberStripsVisible: memberStripsVisible(for: list))
    }

    /// Synchronizes world-space `CanvasZoneLayer`s behind tiles (0 GPU blur, 0 NSVisualEffectView).
    /// Safe to call from `apply()`, `paintTheme()`, and tile layout updates.
    func layoutZones() {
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
            layer.update(
                zone: zone, memberCount: members.count, camScale: cam.scale,
                light: light, ink: inkColor, backingScale: backing,
                memberMaxY: members.map(\.layer.frame.maxY).max(),
                memberStripsVisible: memberStripsVisible(for: members))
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

    /// Handles pointer-down on a zone header or its Hide/Show capsule. Returns true when consumed.
    func handleZoneMouseDown(at viewPoint: CGPoint) -> Bool {
        guard !bg.isHidden && !immersed && splitPair == nil && full == nil && page == nil && fan == nil,
            !tiles.values.allSatisfy(\.closing)
        else {
            return false
        }
        let rt = zoneRuntime()
        guard !rt.store.zones.isEmpty else { return false }
        guard underPointer(viewPoint).1 == nil, headerTile(at: viewPoint) == nil else { return false }
        let wp = cam.toWorld(viewPoint)
        for zone in rt.store.zones.reversed() {
            let dz = displayZone(for: zone)
            if dz.hideButtonRect(camScale: cam.scale).contains(wp) {
                toggleZoneConceal(id: zone.id, at: viewPoint)
                return true
            }
            if dz.headerRect(camScale: cam.scale).contains(wp) {
                if NSApp.currentEvent?.clickCount == 2 {
                    beginZoneRename(id: zone.id)
                    return true
                }
                let leaders = zoneLeaderTiles(zone.id)
                let starts = Dictionary(uniqueKeysWithValues: leaders.map { ($0.id, $0.layer.position) })
                rt.dragging = (zone.id, wp, wp, zone.worldRect, starts)
                rt.layers[zone.id]?.setHighlighted(true, zone: zone, light: Settings.shared.theme.light, ink: ink)
                return true
            }
        }
        return false
    }

    /// Handles pointer-drag while dragging a zone header, moving the zone and all enclosed tiles together 1:1.
    /// Keeps zone updates in memory during drag and persists once in `handleZoneMouseUp`.
    func handleZoneMouseDragged(at viewPoint: CGPoint) -> Bool {
        let rt = zoneRuntime()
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
        let wp = cam.toWorld(viewPoint)
        let step = CGPoint(x: wp.x - drag.lastWorld.x, y: wp.y - drag.lastWorld.y)
        guard abs(step.x) > 0.01 || abs(step.y) > 0.01 else { return true }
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
    func handleZoneMouseUp(at viewPoint: CGPoint) -> Bool {
        let rt = zoneRuntime()
        guard let drag = rt.dragging else { return false }
        rt.dragging = nil
        if let zone = rt.store.zone(id: drag.zoneID) {
            rt.layers[zone.id]?.setHighlighted(false, zone: zone, light: Settings.shared.theme.light, ink: ink)
            if zone.worldRect != drag.startZoneRect {
                rt.store.save()
                registerZoneMoveUndo(
                    zoneID: zone.id, fromRect: drag.startZoneRect, toRect: zone.worldRect,
                    tileBefore: drag.tileStartPositions)
                savePlaces()
                layoutMap()
                haptic(.snap)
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
            colourMenu.addItem(item)
        }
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
        addSubview(field)
        positionZoneRenameField(id: id)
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
        active.field.removeFromSuperview()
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

    @objc private func zoneRemoveItem(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { removeZone(id: id) }
    }

    private func postZoneAnnouncement(_ message: String) {
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
