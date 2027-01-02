// Workspace / Canvas Snapshots ("Scenes"): save and restore named canvas layouts (positions, zooms, stacks, colours,
// custom names, Always-Live pins, and camera framing) matched by resilient URL/domain/app/profile/title fingerprints
// so Scenes survive CGWindowID resets across Mac reboots.
import AppKit

struct TileFingerprint: Codable, Equatable {
    let lastWindowID: UInt32
    let bundleID: String?
    let appName: String?
    let profile: String?
    let domain: String?
    let customName: String?
    let titleTokens: [String]
    let incognito: Bool

    init(
        lastWindowID: UInt32, appName: String?, profile: String?, domain: String?, customName: String?,
        titleTokens: [String], incognito: Bool, bundleID: String? = nil
    ) {
        self.lastWindowID = lastWindowID
        self.bundleID = bundleID
        self.appName = appName
        self.profile = profile
        self.domain = domain
        self.customName = customName
        self.titleTokens = titleTokens
        self.incognito = incognito
    }

    /// As savePlaces: no title and no site of a private page goes to disk.
    var forDisk: TileFingerprint {
        guard incognito else { return self }
        return TileFingerprint(
            lastWindowID: lastWindowID, appName: appName, profile: profile, domain: nil, customName: customName,
            titleTokens: [], incognito: true, bundleID: bundleID)
    }
}

struct SceneTile: Codable, Equatable {
    let fingerprint: TileFingerprint
    let x: Double
    let y: Double
    let zoom: Double
    let width: Double
    let height: Double
    let colour: String?
    let customName: String?
    let pinnedLive: Bool
    let stackGroup: Int?
    let url: String?
    let splitGroup: Int?
    let splitSide: Int?
    let splitRatio: Double?
    let zoneID: String?

    init(
        fingerprint: TileFingerprint, x: Double, y: Double, zoom: Double, width: Double, height: Double,
        colour: String?, customName: String?, pinnedLive: Bool, stackGroup: Int?,
        url: String? = nil, splitGroup: Int? = nil, splitSide: Int? = nil, splitRatio: Double? = nil,
        zoneID: String? = nil
    ) {
        self.fingerprint = fingerprint
        self.x = x
        self.y = y
        self.zoom = zoom
        self.width = width
        self.height = height
        self.colour = colour
        self.customName = customName
        self.pinnedLive = pinnedLive
        self.stackGroup = stackGroup
        self.url = url
        self.splitGroup = splitGroup
        self.splitSide = splitSide
        self.splitRatio = splitRatio
        self.zoneID = zoneID
    }
}

struct SavedCamera: Codable, Equatable {
    let scale: Double
    let offsetX: Double
    let offsetY: Double
}

struct CanvasScene: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var icon: String
    var updatedAt: Double
    var camera: SavedCamera
    var tiles: [SceneTile]
    var parked: Bool
    var skippedPrivateOrHidden: Int
    var zones: [CanvasZone]?

    init(
        id: String, name: String, icon: String, updatedAt: Double, camera: SavedCamera, tiles: [SceneTile],
        parked: Bool = false, skippedPrivateOrHidden: Int = 0, zones: [CanvasZone]? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.updatedAt = updatedAt
        self.camera = camera
        self.tiles = tiles
        self.parked = parked
        self.skippedPrivateOrHidden = skippedPrivateOrHidden
        self.zones = zones
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, updatedAt, camera, tiles, parked, skippedPrivateOrHidden, zones
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decode(String.self, forKey: .icon)
        updatedAt = try c.decode(Double.self, forKey: .updatedAt)
        camera = try c.decode(SavedCamera.self, forKey: .camera)
        tiles = try c.decode([SceneTile].self, forKey: .tiles)
        parked = try c.decodeIfPresent(Bool.self, forKey: .parked) ?? false
        skippedPrivateOrHidden = try c.decodeIfPresent(Int.self, forKey: .skippedPrivateOrHidden) ?? 0
        zones = try c.decodeIfPresent([CanvasZone].self, forKey: .zones)
    }
}

/// Strictly excludes Private/Incognito, Concealed, and closing windows when parking a workspace so sensitive pages
/// are never persisted to disk.
func parkableTiles(from tiles: [Tile], isConcealed: (Tile) -> Bool) -> (eligible: [Tile], skippedCount: Int) {
    var eligible: [Tile] = []
    var skipped = 0
    for t in tiles {
        if t.closing { continue }
        if t.incognito || isConcealed(t) || t.paused == .concealed {
            skipped += 1
            continue
        }
        eligible.append(t)
    }
    return (eligible, skipped)
}

/// Factual subtitle for a Parked Workspace card (zero invented memory/RAM telemetry).
func parkedSceneSubtitle(windowCount: Int, splitCount: Int, skippedCount: Int) -> String {
    var parts = ["\(windowCount) window\(windowCount == 1 ? "" : "s")", "Parked"]
    if splitCount > 0 {
        parts.append("\(splitCount) split\(splitCount == 1 ? "" : "s")")
    }
    if skippedCount > 0 {
        parts.append("Private & hidden skipped")
    }
    return parts.joined(separator: " \u{00B7} ")
}

/// Expected geometry/grouping for one arriving window during `wakeScene(_:)`. Zero timers when parked.
struct PendingWakePlan {
    let sceneID: String
    let sceneName: String
    var remaining: [SceneTile]
    var arrivedStackIDs: [Int: [CGWindowID]] = [:]
    var arrivedSplitIDs: [Int: (left: CGWindowID?, right: CGWindowID?, ratio: Double)] = [:]
    let createdAt: Double
    let expiresAt: Double
}

/// Matches an arriving window against remaining tiles in a `PendingWakePlan` using bundleID, URL/domain, and title.
func matchWakingTileIndex(
    bundleID: String?, domain: String?, title: String, in plan: PendingWakePlan
) -> Int? {
    guard !plan.remaining.isEmpty else { return nil }
    let normDom = domain?.lowercased()
    let incomingTokens = Set(titleTokens(from: title))
    var bestIdx: Int?
    var bestScore = -1
    for (i, st) in plan.remaining.enumerated() {
        let sb = st.fingerprint.bundleID
        if let sb, !sb.isEmpty, let lb = bundleID, !lb.isEmpty, sb != lb { continue }
        var score = 10
        if let sb, sb == bundleID { score += 20 }
        let savedDom = st.url.flatMap(normalizedDomain(from:)) ?? st.fingerprint.domain
        if let nd = normDom, !nd.isEmpty, let sd = savedDom?.lowercased(), nd == sd {
            score += 60
        }
        if !incomingTokens.isEmpty && !st.fingerprint.titleTokens.isEmpty {
            let inter = incomingTokens.intersection(st.fingerprint.titleTokens).count
            score += inter * 10
        }
        if score > bestScore {
            bestScore = score
            bestIdx = i
        }
    }
    return bestIdx
}

private final class PendingWakeBox {
    weak var owner: CanvasView?
    var plan: PendingWakePlan?
    init(owner: CanvasView) { self.owner = owner }
}

private var pendingWakeBoxes: [ObjectIdentifier: PendingWakeBox] = [:]

/// Tokenizes a window title into normalized lowercase alphanumeric words (dropping short stop words) for matching.
func titleTokens(from title: String) -> [String] {
    let stop: Set<String> = ["the", "and", "for", "with", "google", "chrome", "tab", "new", "window", "safari", "web"]
    let raw = title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    var seen: Set<String> = []
    var out: [String] = []
    for tok in raw where tok.count >= 2 && !stop.contains(tok) && seen.insert(tok).inserted {
        out.append(tok)
    }
    return Array(out.prefix(16))
}

func makeFingerprint(for t: Tile, customName: String?, domainHint: String? = nil) -> TileFingerprint {
    let rawTitle = t.tabTitle ?? t.window?.title ?? ""
    let dom = domainHint ?? normalizedDomain(from: rawTitle) ?? t.appName.flatMap(normalizedDomain(from:))
    return TileFingerprint(
        lastWindowID: t.id, appName: t.appName, profile: t.profile, domain: dom, customName: customName,
        titleTokens: titleTokens(from: rawTitle), incognito: t.incognito, bundleID: t.app?.bundleIdentifier)
}

/// Shared identity score for both Scene restore and reboot layout matching.
/// Higher scores indicate stronger `(bundleID, appName, profile, domain, customName, titleTokens)` agreement.
/// A reused `CGWindowID` alone never beats missing identity.
func fingerprintMatchScore(_ sf: TileFingerprint, _ lf: TileFingerprint) -> Int {
    guard sf.incognito == lf.incognito else { return 0 }
    // Different known browser bundleIDs must never steal each other's saved slot after a reboot.
    if let sb = sf.bundleID, !sb.isEmpty, let lb = lf.bundleID, !lb.isEmpty, sb != lb {
        return 0
    }
    var score = 0
    var hasIdentity = false
    if let sb = sf.bundleID, !sb.isEmpty, sb == lf.bundleID {
        let profileMatches = sf.profile == lf.profile
        let domainMatches = sf.domain != nil && !sf.domain!.isEmpty && sf.domain == lf.domain
        let customMatches = sf.customName != nil && !sf.customName!.isEmpty && sf.customName == lf.customName
        var tokenScore = 0
        if !sf.titleTokens.isEmpty && !lf.titleTokens.isEmpty {
            let sSet = Set(sf.titleTokens)
            let lSet = Set(lf.titleTokens)
            let inter = sSet.intersection(lSet).count
            let union = sSet.union(lSet).count
            if union > 0 { tokenScore = Int((Double(inter) / Double(union)) * 50.0) }
        }
        // When both windows share the same browser bundleID, distinguish windows by profile, domain, custom name,
        // and title tokens rather than treating every Chrome window as identical.
        if domainMatches {
            score = profileMatches ? 95 : 75
            hasIdentity = true
        } else if customMatches {
            score = profileMatches ? 90 : 70
            hasIdentity = true
        } else if tokenScore > 0 {
            score = (profileMatches ? 50 : 30) + tokenScore
            hasIdentity = true
        } else if let sa = sf.appName, !sa.isEmpty, sa == lf.appName {
            score = profileMatches ? 85 : 65
            hasIdentity = true
        } else if profileMatches && (sf.profile?.isEmpty == false) {
            score = 60
            hasIdentity = true
        } else if sf.incognito && lf.incognito {
            score = 45
            hasIdentity = true
        } else if sf.domain == nil && sf.titleTokens.isEmpty && lf.titleTokens.isEmpty {
            score = 40
            hasIdentity = true
        } else {
            score = 20
        }
    } else if let sa = sf.appName, !sa.isEmpty, sa == lf.appName {
        score = (sf.profile == lf.profile) ? 85 : 65
        hasIdentity = true
    } else if let sd = sf.domain, !sd.isEmpty, sd == lf.domain {
        score = (sf.profile == lf.profile) ? 75 : 55
        hasIdentity = true
    } else if let sc = sf.customName, !sc.isEmpty, sc == lf.customName {
        score = 70
        hasIdentity = true
    } else if !sf.titleTokens.isEmpty && !lf.titleTokens.isEmpty {
        let sSet = Set(sf.titleTokens)
        let lSet = Set(lf.titleTokens)
        let inter = sSet.intersection(lSet).count
        let union = sSet.union(lSet).count
        if union > 0 {
            score = Int((Double(inter) / Double(union)) * 50.0)
            hasIdentity = inter > 0
        }
    }
    let savedIsEmpty =
        (sf.appName ?? "").isEmpty && (sf.domain ?? "").isEmpty && (sf.customName ?? "").isEmpty
        && sf.titleTokens.isEmpty && (sf.bundleID ?? "").isEmpty
    // A reused CGWindowID after reboot must never beat app/domain/title identity on its own.
    if sf.lastWindowID > 0 && sf.lastWindowID == lf.lastWindowID && (hasIdentity || savedIsEmpty) {
        score += 25
    }
    return score
}

/// Deterministic 1-to-1 best-score matcher between saved window keys (from `layout.json` / `UserDefaults`)
/// and incoming windows after a Mac reboot when `CGWindowID`s have reset. Reuses `fingerprintMatchScore`.
func matchSavedWindowKeys(
    saved: [(key: String, fingerprint: TileFingerprint)],
    incoming: [(id: CGWindowID, fingerprint: TileFingerprint)],
    minScore: Int = 35
) -> [CGWindowID: String] {
    var candidates: [(score: Int, si: Int, li: Int)] = []
    for (si, s) in saved.enumerated() {
        for (li, inc) in incoming.enumerated() {
            let score = fingerprintMatchScore(s.fingerprint, inc.fingerprint)
            if score >= minScore { candidates.append((score, si, li)) }
        }
    }
    candidates.sort { a, b in
        if a.score != b.score { return a.score > b.score }
        if saved[a.si].key != saved[b.si].key { return saved[a.si].key < saved[b.si].key }
        return incoming[a.li].id < incoming[b.li].id
    }
    var usedSaved = Set<Int>()
    var usedIncoming = Set<CGWindowID>()
    var matched: [CGWindowID: String] = [:]
    for c in candidates {
        let wid = incoming[c.li].id
        guard !usedSaved.contains(c.si), !usedIncoming.contains(wid) else { continue }
        usedSaved.insert(c.si)
        usedIncoming.insert(wid)
        matched[wid] = saved[c.si].key
    }
    return matched
}

/// Deterministic 1-to-1 best-score matcher between saved Scene fingerprints and currently open tiles.
/// Survives CGWindowID resets across reboots via app/profile/domain/customName/token-Jaccard scoring.
func matchSceneTiles(
    _ saved: [SceneTile], to live: [Tile], fingerprints: [CGWindowID: TileFingerprint], minScore: Int = 35
) -> [(SceneTile, Tile)] {
    var candidates: [(score: Int, si: Int, li: Int)] = []
    for (si, st) in saved.enumerated() {
        for (li, lt) in live.enumerated() {
            guard let lf = fingerprints[lt.id] else { continue }
            let score = fingerprintMatchScore(st.fingerprint, lf)
            if score >= minScore { candidates.append((score, si, li)) }
        }
    }
    candidates.sort { a, b in
        a.score != b.score ? a.score > b.score : a.si != b.si ? a.si < b.si : a.li < b.li
    }
    var usedSaved = Set<Int>()
    var usedLive = Set<CGWindowID>()
    var matched: [(si: Int, tile: Tile)] = []
    for c in candidates {
        let lt = live[c.li]
        guard !usedSaved.contains(c.si), !usedLive.contains(lt.id) else { continue }
        usedSaved.insert(c.si)
        usedLive.insert(lt.id)
        matched.append((c.si, lt))
    }
    // in the scene's own order, which is how the cards of a stack lie
    return matched.sorted { $0.si < $1.si }.map { (saved[$0.si], $0.tile) }
}

final class SceneStore {
    static let shared = SceneStore()
    static let defaultURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chukki/scenes.json")
    }()
    let url: URL
    var backupURL: URL { url.appendingPathExtension("bak") }
    private(set) var scenes: [CanvasScene] = []

    init(url: URL = SceneStore.defaultURL) {
        self.url = url
        load()
    }

    private static func sanitize(_ scene: CanvasScene) -> CanvasScene {
        let camScale =
            scene.camera.scale.isFinite
            ? min(max(scene.camera.scale, Double(Camera.minScale)), Double(Camera.maxScale)) : 1.0
        let camX = scene.camera.offsetX.isFinite ? scene.camera.offsetX : 0.0
        let camY = scene.camera.offsetY.isFinite ? scene.camera.offsetY : 0.0
        let safeUpdated = scene.updatedAt.isFinite ? scene.updatedAt : 0.0
        let safeTiles = scene.tiles.compactMap { st -> SceneTile? in
            guard st.x.isFinite, st.y.isFinite, st.zoom.isFinite, st.width.isFinite, st.height.isFinite,
                st.width > 0, st.height > 0
            else { return nil }
            let clampedZoom = min(max(st.zoom, 0.1), 2.0)
            let safeRatio = st.splitRatio.flatMap { $0.isFinite ? min(max($0, 0.25), 0.75) : nil }
            return SceneTile(
                fingerprint: st.fingerprint.forDisk, x: st.x, y: st.y, zoom: clampedZoom, width: st.width,
                height: st.height, colour: st.colour, customName: st.customName, pinnedLive: st.pinnedLive,
                stackGroup: st.stackGroup, url: st.url, splitGroup: st.splitGroup, splitSide: st.splitSide,
                splitRatio: safeRatio, zoneID: st.zoneID)
        }
        return CanvasScene(
            id: scene.id, name: scene.name, icon: scene.icon, updatedAt: safeUpdated,
            camera: SavedCamera(scale: camScale, offsetX: camX, offsetY: camY), tiles: safeTiles,
            parked: scene.parked, skippedPrivateOrHidden: max(0, scene.skippedPrivateOrHidden), zones: scene.zones)
    }

    func load() {
        if let data = try? Data(contentsOf: url),
            let decoded = try? JSONDecoder().decode([CanvasScene].self, from: data)
        {
            scenes = decoded.map(Self.sanitize)
            return
        }
        guard let bakData = try? Data(contentsOf: backupURL),
            let recovered = try? JSONDecoder().decode([CanvasScene].self, from: bakData)
        else { return }
        scenes = recovered.map(Self.sanitize)
        log("scenes: recovered \(recovered.count) scene(s) from .bak fallback")
        try? bakData.write(to: url, options: .atomic)
    }

    func save() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing = try? Data(contentsOf: url),
                (try? JSONDecoder().decode([CanvasScene].self, from: existing)) != nil
            {
                try? existing.write(to: backupURL, options: .atomic)
            }
            let data = try JSONEncoder().encode(scenes)
            try data.write(to: url, options: .atomic)
            if !fm.fileExists(atPath: backupURL.path) {
                try? data.write(to: backupURL, options: .atomic)
            }
        } catch {
            log("scenes: failed to save (\(error.localizedDescription))")
        }
    }

    func upsert(_ scene: CanvasScene) {
        if let idx = scenes.firstIndex(where: { $0.id == scene.id }) {
            scenes[idx] = scene
        } else {
            scenes.insert(scene, at: 0)
        }
        save()
    }

    func delete(id: String) {
        scenes.removeAll { $0.id == id }
        save()
    }

    func insert(_ scene: CanvasScene, at index: Int) {
        scenes.removeAll { $0.id == scene.id }
        let clamped = min(max(0, index), scenes.count)
        scenes.insert(scene, at: clamped)
        save()
    }
}

/// Renders a miniature procedural preview of a saved Scene's actual tile geometry and colours.
final class SceneMiniMapView: NSView {
    let scene: CanvasScene
    let ink: NSColor
    let selected: Bool
    private let dashedBorder = CAShapeLayer()

    init(frame: NSRect, scene: CanvasScene, ink: NSColor, selected: Bool = false) {
        self.scene = scene
        self.ink = ink
        self.selected = selected
        super.init(frame: frame)
        wantsLayer = true
        layer!.cornerRadius = 6
        layer!.cornerCurve = .continuous
        layer!.backgroundColor =
            (selected ? NSColor.white.withAlphaComponent(0.16) : ink.withAlphaComponent(0.06)).cgColor
        if scene.parked && !highContrast {
            layer!.borderWidth = 0
            dashedBorder.frame = bounds
            dashedBorder.fillColor = nil
            dashedBorder.lineWidth = 1
            dashedBorder.lineDashPattern = [3, 3]
            dashedBorder.strokeColor =
                (selected ? NSColor.white.withAlphaComponent(0.45) : ink.withAlphaComponent(0.24)).cgColor
            dashedBorder.path = CGPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil)
            layer!.addSublayer(dashedBorder)
        } else {
            layer!.borderWidth = highContrast ? 1 : Tokens.hairline
            layer!.borderColor =
                (selected
                ? NSColor.white.withAlphaComponent(highContrast ? 0.65 : 0.28)
                : ink.withAlphaComponent(highContrast ? 0.50 : 0.12)).cgColor
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !scene.tiles.isEmpty else { return }
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for st in scene.tiles {
            guard st.width.isFinite, st.height.isFinite, st.zoom.isFinite, st.x.isFinite, st.y.isFinite,
                st.width > 0, st.height > 0, st.zoom > 0
            else { continue }
            let hw = CGFloat(st.width * st.zoom) / 2
            let hh = CGFloat(st.height * st.zoom) / 2
            minX = min(minX, CGFloat(st.x) - hw)
            maxX = max(maxX, CGFloat(st.x) + hw)
            minY = min(minY, CGFloat(st.y) - hh)
            maxY = max(maxY, CGFloat(st.y) + hh)
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return }
        let spanW = max(1, maxX - minX)
        let spanH = max(1, maxY - minY)
        let pad: CGFloat = 5
        let room = bounds.insetBy(dx: pad, dy: pad)
        let k = min(room.width / spanW, room.height / spanH)
        let ox = room.midX - (minX + maxX) / 2 * k
        let oy = room.midY - (minY + maxY) / 2 * k
        for st in scene.tiles {
            let rw = max(4, CGFloat(st.width * st.zoom) * k)
            let rh = max(3, CGFloat(st.height * st.zoom) * k)
            let r = NSRect(
                x: ox + CGFloat(st.x) * k - rw / 2, y: oy + CGFloat(st.y) * k - rh / 2, width: rw, height: rh)
            let parkedMul: CGFloat = scene.parked ? 0.45 : 1.0
            let fill: NSColor
            if selected {
                fill = NSColor.white.withAlphaComponent((st.pinnedLive ? 0.96 : 0.72) * parkedMul)
            } else if let cname = st.colour, let c = tileColourPalette(cname) {
                fill = c.withAlphaComponent(0.88 * parkedMul)
            } else {
                fill = ink.withAlphaComponent((st.pinnedLive ? 0.65 : 0.36) * parkedMul)
            }
            fill.setFill()
            NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

private func tileColourPalette(_ name: String) -> NSColor? {
    let table = Settings.shared.theme.light ? Tokens.paperColours : Tokens.darkColours
    return table.first { $0.name == name }?.color
}

/// Spotlight-style glass gallery modal for saving, parking, waking, updating, and restoring Scenes (`⌃⌥J`).
final class ScenesPanel: NSObject, NSTextFieldDelegate {
    enum FocusStop: Equatable, CaseIterable {
        case field
        case rows
        case park
        case save
    }

    static let iconChoices = [
        "sparkles", "chevron.left.forwardslash.chevron.right", "book", "music.note", "briefcase",
    ]
    unowned let v: CanvasView
    let store: SceneStore
    var wasApp: NSRunningApplication?
    let panel: NSView, content: NSView, field = NSTextField(), rows: SwitcherRows, empty: NSView, hintBar: NSTextField
    let parkBtn: Press
    let saveBtn: Press
    let closeBtn: Press
    private let iconView: NSImageView
    private let iconTray: NSView
    private let topLine: NSBox
    private let bottomLine: NSBox
    private let iconThumb = CALayer()
    private var iconButtons: [Press] = []
    private var selectedIcon = "sparkles"
    private(set) var pick = 0
    private(set) var focusStop: FocusStop = .field
    private var rowHeight: CGFloat = 58
    private var currentRowSlots: Int

    init(_ v: CanvasView, store: SceneStore = .shared) {
        self.v = v
        self.store = store
        let rowSlots = min(max(store.scenes.count, 3), 5)
        self.currentRowSlots = rowSlots
        let n = CGFloat(rowSlots)
        let H = 104 + 58 * n
        let (p, content) = glass(NSSize(width: 640, height: H), radius: Tokens.Radius.switcher)
        let ink = v.ink
        panel = p
        self.content = content
        panel.setAccessibilityRole(.sheet)
        panel.setAccessibilityLabel("Scenes")
        rows = SwitcherRows(frame: NSRect(x: 12, y: 34, width: 616, height: 58 * n))
        let emptyWrap = NSView(frame: NSRect(x: 40, y: 34, width: 560, height: 58 * n))
        let emptyIcon = NSImageView(frame: NSRect(x: (560 - 28) / 2, y: (58 * n) / 2 + 12, width: 28, height: 28))
        emptyIcon.image = Copy.icon("scenes")?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .light))
        emptyIcon.contentTintColor = ink.withAlphaComponent(0.32)
        let emptyTitle = textLabel(
            "No scenes saved yet", (14, .semibold, -0.1), ink.withAlphaComponent(Tokens.inkPrimary), align: .center)
        emptyTitle.frame = NSRect(x: 0, y: (58 * n) / 2 - 12, width: 560, height: 19)
        let emptySub = textLabel(
            "Name your layout above and press Save or Park.", Tokens.caption,
            ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
        emptySub.frame = NSRect(x: 0, y: (58 * n) / 2 - 30, width: 560, height: 15)
        emptyWrap.addSubview(emptyIcon)
        emptyWrap.addSubview(emptyTitle)
        emptyWrap.addSubview(emptySub)
        empty = emptyWrap
        hintBar = textLabel(
            "\u{2191}\u{2193} Select   \u{21A9} Restore / Wake   \u{21E5} Controls   \u{2318}\u{232B} Delete (empty field)   \u{238B} Dismiss",
            Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary))
        hintBar.alignment = .center

        var parkAction: (() -> Void)?
        var saveAction: (() -> Void)?
        var closeAction: (() -> Void)?
        parkBtn = Press(title: "Park\u{2026}") { parkAction?() }
        saveBtn = Press(title: "Save") { saveAction?() }
        closeBtn = Press(title: "") { closeAction?() }
        iconView = NSImageView(frame: NSRect(x: 18, y: H - 42, width: 20, height: 20))
        iconTray = NSView(frame: NSRect(x: 302, y: H - 46, width: 144, height: 28))
        topLine = NSBox(frame: NSRect(x: 0, y: H - 64, width: 640, height: 1))
        bottomLine = NSBox(frame: NSRect(x: 0, y: 28, width: 640, height: 1))

        super.init()
        parkAction = { [weak self] in self?.parkFromField() }
        saveAction = { [weak self] in self?.createFromField() }
        closeAction = { [weak self] in self?.v.closeModal() }
        rows.onStep = { [weak self] d in self?.move(d) }

        iconView.image = Copy.icon("scenes")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        iconView.imageScaling = .scaleNone
        iconView.imageAlignment = .alignCenter
        iconView.contentTintColor = Tokens.accent
        content.addSubview(iconView)

        configureCenteredInput(
            field, font: Tokens.font(Tokens.switcherField), textColor: ink.withAlphaComponent(Tokens.inkPrimary),
            placeholder: "Save or park workspace\u{2026}",
            placeholderColor: ink.withAlphaComponent(Tokens.inkTertiary), tracking: Tokens.switcherField.tracking)
        field.delegate = self
        field.setAccessibilityLabel("Workspace name")
        field.frame = NSRect(x: 44, y: H - 54, width: 250, height: 44)
        content.addSubview(field)

        // Unified continuous capsule tray holding 5 circular SF Symbol icon choices with a sliding accent thumb.
        iconTray.wantsLayer = true
        iconTray.layer!.cornerRadius = 14
        iconTray.layer!.cornerCurve = .continuous
        iconTray.layer!.backgroundColor = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.07).cgColor
        iconTray.layer!.borderWidth = highContrast ? 1 : Tokens.hairline
        iconTray.layer!.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.12).cgColor
        iconThumb.frame = CGRect(x: 2, y: 2, width: 24, height: 24)
        iconThumb.cornerRadius = 12
        iconThumb.cornerCurve = .continuous
        iconThumb.backgroundColor = Tokens.accentFill(v)
        iconTray.layer!.addSublayer(iconThumb)
        var ix: CGFloat = 2
        for (i, sym) in ScenesPanel.iconChoices.enumerated() {
            let b = Press(title: "") { [weak self] in
                guard let self else { return }
                haptic(.change)
                self.selectedIcon = ScenesPanel.iconChoices[i]
                self.paintIconChips(animated: true)
            }
            b.frame = NSRect(x: ix, y: 2, width: 24, height: 24)
            b.image = NSImage(systemSymbolName: sym, accessibilityDescription: sym)?
                .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
            b.isBordered = false
            b.imagePosition = .imageOnly
            b.press = true
            b.hoverInk = ink
            b.wantsLayer = true
            iconTray.addSubview(b)
            iconButtons.append(b)
            ix += 29
        }
        content.addSubview(iconTray)
        paintIconChips(animated: false)

        let accentBG = NSColor(cgColor: Tokens.accentFill(v)) ?? .selectedContentBackgroundColor
        let onAccent = NSColor(cgColor: Tokens.onAccent(v)) ?? .white

        parkBtn.frame = NSRect(x: 454, y: H - 46, width: 70, height: 28)
        parkBtn.isBordered = false
        parkBtn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        parkBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        parkBtn.attributedTitle = NSAttributedString(
            string: "Park\u{2026}",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: ink.withAlphaComponent(Tokens.inkPrimary),
            ])
        parkBtn.press = true
        parkBtn.hoverInk = ink
        parkBtn.wantsLayer = true
        parkBtn.ground = ink.withAlphaComponent(highContrast ? Tokens.keyCapFill : 0.10)
        parkBtn.toolTip = "Save layout and close windows"
        parkBtn.setAccessibilityLabel("Park workspace")
        content.addSubview(parkBtn)

        saveBtn.frame = NSRect(x: 530, y: H - 46, width: 68, height: 28)
        saveBtn.isBordered = false
        saveBtn.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        saveBtn.contentTintColor = onAccent
        saveBtn.attributedTitle = NSAttributedString(
            string: "Save",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: onAccent])
        saveBtn.press = true
        saveBtn.hoverInk = onAccent
        saveBtn.wantsLayer = true
        saveBtn.ground = accentBG
        saveBtn.setAccessibilityLabel("Save scene")
        content.addSubview(saveBtn)

        closeBtn.frame = NSRect(x: 604, y: H - 44, width: 24, height: 24)
        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        closeBtn.dress("xmark", "Close scenes")
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.layer!.cornerRadius = 6
        closeBtn.layer!.cornerCurve = .continuous
        closeBtn.toolTip = "Close (Esc)"
        closeBtn.setAccessibilityLabel("Close scenes")
        content.addSubview(closeBtn)

        topLine.boxType = .separator
        if highContrast {
            topLine.boxType = .custom
            topLine.borderWidth = 0
            topLine.fillColor = ink.withAlphaComponent(0.50)
        }
        content.addSubview(topLine)

        bottomLine.boxType = .separator
        if highContrast {
            bottomLine.boxType = .custom
            bottomLine.borderWidth = 0
            bottomLine.fillColor = ink.withAlphaComponent(0.50)
        }
        content.addSubview(bottomLine)

        hintBar.frame = NSRect(x: 16, y: 7, width: 608, height: 16)
        content.addSubview(rows)
        content.addSubview(empty)
        content.addSubview(hintBar)
        show()
    }

    private func relayoutHeightIfNeeded() {
        let wantSlots = min(max(store.scenes.count, 3), 5)
        guard wantSlots != currentRowSlots else { return }
        currentRowSlots = wantSlots
        let n = CGFloat(wantSlots)
        let H = 104 + rowHeight * n
        panel.frame.size = NSSize(width: 640, height: H)
        content.frame = panel.bounds
        if #available(macOS 26.0, *), panel is NSGlassEffectView {
        } else {
            machine(content, Settings.shared.theme)
        }
        iconView.frame.origin.y = H - 42
        field.frame.origin.y = H - 54
        iconTray.frame.origin.y = H - 46
        parkBtn.frame.origin.y = H - 46
        saveBtn.frame.origin.y = H - 46
        closeBtn.frame.origin.y = H - 44
        topLine.frame.origin.y = H - 64
        rows.frame = NSRect(x: 12, y: 34, width: 616, height: rowHeight * n)
        empty.frame = NSRect(x: 40, y: 34, width: 560, height: rowHeight * n)
        v.layoutModal()
    }

    private func paintIconChips(animated: Bool = true) {
        let ink = v.ink
        let idx = ScenesPanel.iconChoices.firstIndex(of: selectedIcon) ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || calm)
        CATransaction.setAnimationDuration(Tokens.time(0.16))
        CATransaction.setAnimationTimingFunction(easeOut)
        iconThumb.frame = CGRect(x: 2 + CGFloat(idx) * 29, y: 2, width: 24, height: 24)
        CATransaction.commit()
        let onAccent = NSColor(cgColor: Tokens.onAccent(v)) ?? .white
        for (i, b) in iconButtons.enumerated() {
            let on = i == idx
            b.contentTintColor = on ? onAccent : ink.withAlphaComponent(Tokens.inkSecondary)
            b.hoverInk = on ? nil : ink
        }
    }

    private func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .high) {
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    func cycleFocus(reverse: Bool = false) {
        let stops: [FocusStop] = store.scenes.isEmpty ? [.field, .park, .save] : FocusStop.allCases
        guard let idx = stops.firstIndex(of: focusStop) else {
            focusStop = .field
            syncFocusRings()
            return
        }
        let nextIdx = reverse ? (idx - 1 + stops.count) % stops.count : (idx + 1) % stops.count
        focusStop = stops[nextIdx]
        syncFocusRings()
        switch focusStop {
        case .field: announce("Workspace name field")
        case .rows:
            if store.scenes.indices.contains(pick) {
                let s = store.scenes[pick]
                announce(s.parked ? "\(s.name), Parked, \(s.tiles.count) windows" : s.name)
            }
        case .park: announce("Park workspace button")
        case .save: announce("Save scene button")
        }
    }

    private func syncFocusRings() {
        let ink = v.ink
        let ringW = Tokens.focusRing
        parkBtn.layer?.borderWidth = focusStop == .park ? ringW : (highContrast ? 1 : 0)
        parkBtn.layer?.borderColor =
            focusStop == .park ? Tokens.accent.cgColor : ink.withAlphaComponent(0.50).cgColor
        saveBtn.layer?.borderWidth = focusStop == .save ? ringW : (highContrast ? 1 : 0)
        saveBtn.layer?.borderColor =
            focusStop == .save ? Tokens.accent.cgColor : ink.withAlphaComponent(0.50).cgColor
    }

    private func createFromField() {
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "Scene \(store.scenes.count + 1)" : name
        v.saveScene(named: finalName, icon: selectedIcon, store: store)
        field.stringValue = ""
        pick = 0
        focusStop = .field
        show()
        announce("Saved scene \(finalName)")
    }

    private func parkFromField() {
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "Parked \(store.scenes.count + 1)" : name
        v.parkScene(named: finalName, icon: selectedIcon, store: store) { [weak self] parkedScene in
            guard let self, let parkedScene else { return }
            self.field.stringValue = ""
            self.pick = 0
            self.focusStop = .field
            self.show()
            self.announce("Parked \(parkedScene.name), \(parkedScene.tiles.count) windows")
        }
    }

    func move(_ d: Int) {
        guard !store.scenes.isEmpty else { return }
        let was = pick
        pick = min(max(pick + d, 0), store.scenes.count - 1)
        focusStop = .rows
        show()
        if pick != was {
            haptic(.pass)
            let s = store.scenes[pick]
            let label =
                s.parked
                ? "\(s.name), Parked, \(s.tiles.count) windows. Press Return to wake."
                : "\(s.name), \(s.tiles.count) windows"
            announce(label)
        }
    }

    func show() {
        relayoutHeightIfNeeded()
        rows.subviews.forEach { $0.removeFromSuperview() }
        let list = store.scenes
        empty.isHidden = !list.isEmpty
        syncFocusRings()
        guard !list.isEmpty else { return }
        pick = min(max(pick, 0), list.count - 1)
        let fit = max(1, Int(rows.bounds.height / rowHeight))
        let start = max(0, min(pick - fit / 2, list.count - fit))
        let liveTiles = Array(v.tiles.values)
        let fps = v.currentFingerprints()
        let ink = v.ink
        let light = Settings.shared.theme.light
        let infoBlue =
            (light ? Tokens.paperColours : Tokens.darkColours).first { $0.name == "Blue" }?.color ?? Tokens.accent

        let onAccent = NSColor(cgColor: Tokens.onAccent(v)) ?? .white
        for (i, scene) in list.enumerated().dropFirst(start).prefix(fit) {
            let on = i == pick
            let fg = on ? onAccent : ink
            let matchedCount = scene.parked ? 0 : matchSceneTiles(scene.tiles, to: liveTiles, fingerprints: fps).count
            let stackCount = Set(scene.tiles.compactMap(\.stackGroup)).count
            let splitCount = Set(scene.tiles.compactMap(\.splitGroup)).count
            let pinCount = scene.tiles.filter(\.pinnedLive).count
            let subtitleText: String
            if scene.parked {
                subtitleText = parkedSceneSubtitle(
                    windowCount: scene.tiles.count, splitCount: splitCount,
                    skippedCount: scene.skippedPrivateOrHidden)
            } else {
                let metaParts = [
                    "\(matchedCount) of \(scene.tiles.count) open",
                    stackCount > 0 ? "\(stackCount) stack\(stackCount == 1 ? "" : "s")" : "",
                    pinCount > 0 ? "\(pinCount) live" : "",
                ].filter { !$0.isEmpty }
                subtitleText = metaParts.joined(separator: " \u{00B7} ")
            }

            let row = SwitcherRow(
                frame: NSRect(
                    x: 0, y: rows.bounds.height - CGFloat(i - start + 1) * rowHeight, width: 616, height: rowHeight - 4)
            )
            row.wantsLayer = true
            row.layer!.cornerRadius = 10
            row.layer!.cornerCurve = .continuous
            row.layer!.backgroundColor = on ? Tokens.accentFill(v) : ink.withAlphaComponent(0.03).cgColor
            if highContrast {
                row.layer!.borderWidth = on ? Tokens.focusRing : 1
                row.layer!.borderColor = on ? Tokens.accent.cgColor : ink.withAlphaComponent(0.45).cgColor
            } else {
                row.layer!.borderWidth = (on && focusStop == .rows) ? Tokens.focusRing : 0
                row.layer!.borderColor = Tokens.accent.cgColor
            }
            row.ink = fg
            row.picked = on
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.button)
            row.setAccessibilitySelected(on)
            row.setAccessibilityLabel(
                scene.parked
                    ? "\(scene.name), Parked, \(scene.tiles.count) windows. Press Return to wake."
                    : "\(scene.name), \(subtitleText)")
            row.onClick = { [weak self] in
                guard let self else { return }
                withExtendedLifetime(self) {
                    self.pick = i
                    self.applySelected()
                }
            }

            let mini = SceneMiniMapView(
                frame: NSRect(x: 10, y: 7, width: 68, height: 40), scene: scene, ink: fg, selected: on)
            row.addSubview(mini)

            let badge = NSImageView(frame: NSRect(x: 90, y: 27, width: 16, height: 16))
            badge.image = NSImage(systemSymbolName: scene.icon, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            badge.imageScaling = .scaleNone
            badge.imageAlignment = .alignCenter
            badge.contentTintColor = on ? fg : Tokens.accent
            row.addSubview(badge)

            let titleW: CGFloat = scene.parked ? 240 : 320
            let title = textLabel(scene.name, (14, .semibold, -0.1), fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary))
            title.frame = NSRect(x: 112, y: 25, width: titleW, height: 19)
            row.addSubview(title)

            if scene.parked {
                let measured = min(
                    titleW,
                    ceil(
                        (scene.name as NSString).size(withAttributes: [.font: Tokens.font((14, .semibold, -0.1))]).width
                    )
                        + 6)
                let parkedPill = textLabel(
                    "Parked", (10, .semibold, 0), on ? onAccent : infoBlue, align: .center)
                parkedPill.frame = NSRect(x: 112 + measured + 4, y: 26, width: 48, height: 18)
                parkedPill.wantsLayer = true
                parkedPill.layer!.cornerRadius = 9
                parkedPill.layer!.cornerCurve = .continuous
                parkedPill.layer!.backgroundColor =
                    (on ? NSColor.white.withAlphaComponent(0.22) : infoBlue.withAlphaComponent(0.15)).cgColor
                row.addSubview(parkedPill)
            }

            let sub = textLabel(
                subtitleText, Tokens.caption,
                fg.withAlphaComponent(on ? 0.85 : Tokens.inkSecondary))
            sub.frame = NSRect(x: 90, y: 8, width: 386, height: 15)
            row.addSubview(sub)

            let actionTitle = scene.parked ? "Wake" : "Update"
            let actionBtn = Press(title: actionTitle) { [weak self] in
                guard let self else { return }
                if scene.parked {
                    let canvas = self.v
                    canvas.closeModal(restoreFocus: false)
                    canvas.wakeScene(scene)
                } else {
                    self.v.saveScene(named: scene.name, icon: scene.icon, id: scene.id, store: self.store)
                    self.show()
                }
            }
            actionBtn.frame = NSRect(x: 490, y: 15, width: 66, height: 24)
            actionBtn.isBordered = false
            actionBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let actionFG: NSColor =
                scene.parked
                ? onAccent
                : (on ? fg : ink.withAlphaComponent(Tokens.inkPrimary))
            actionBtn.contentTintColor = actionFG
            actionBtn.attributedTitle = NSAttributedString(
                string: actionTitle,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: actionFG,
                ])
            actionBtn.press = true
            actionBtn.hoverInk = actionFG
            actionBtn.wantsLayer = true
            if scene.parked {
                actionBtn.ground =
                    on
                    ? NSColor.white.withAlphaComponent(0.22)
                    : (NSColor(cgColor: Tokens.accentFill(v)) ?? .selectedContentBackgroundColor)
            } else {
                actionBtn.ground = on ? NSColor.white.withAlphaComponent(0.18) : ink.withAlphaComponent(0.08)
            }
            actionBtn.setAccessibilityLabel("\(actionTitle) \(scene.name)")
            row.addSubview(actionBtn)

            let delBtn = Press(title: "") { [weak self] in
                guard let self else { return }
                let deletedName = scene.name
                self.v.deleteScene(id: scene.id, store: self.store)
                self.show()
                self.announce("Deleted \(deletedName)")
            }
            delBtn.frame = NSRect(x: 568, y: 15, width: 24, height: 24)
            delBtn.isBordered = false
            delBtn.imagePosition = .imageOnly
            delBtn.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete Scene")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            delBtn.contentTintColor = fg.withAlphaComponent(on ? 0.92 : Tokens.inkSecondary)
            delBtn.press = true
            delBtn.hoverInk = on ? .white : Tokens.danger(light: light)
            delBtn.wantsLayer = true
            delBtn.setAccessibilityLabel("Delete \(scene.name)")
            row.addSubview(delBtn)

            rows.addSubview(row)
        }
    }

    private func applySelected() {
        guard store.scenes.indices.contains(pick) else { return }
        let scene = store.scenes[pick]
        let v = self.v
        v.closeModal(restoreFocus: false)
        if scene.parked {
            v.wakeScene(scene)
        } else {
            v.applyScene(scene)
        }
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        if sel == #selector(NSResponder.deleteToBeginningOfLine(_:)), mods.contains(.command) {
            guard field.stringValue.isEmpty else { return false }
            if store.scenes.indices.contains(pick) {
                let deletedName = store.scenes[pick].name
                v.deleteScene(id: store.scenes[pick].id, store: store)
                show()
                announce("Deleted \(deletedName)")
            }
            return true
        }
        if sel == #selector(NSResponder.insertTab(_:)) {
            cycleFocus(reverse: false)
            return true
        }
        if sel == #selector(NSResponder.insertBacktab(_:)) {
            cycleFocus(reverse: true)
            return true
        }
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)):
            switch focusStop {
            case .park:
                parkFromField()
            case .save:
                createFromField()
            case .rows:
                withExtendedLifetime(self) { applySelected() }
            case .field:
                if !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    createFromField()
                } else {
                    withExtendedLifetime(self) { applySelected() }
                }
            }
        case #selector(NSResponder.cancelOperation(_:)):
            let v = self.v
            let back = wasApp
            v.closeModal(restoreFocus: back == nil)
            back?.activate()
        default: return false
        }
        return true
    }
}

extension CanvasView {
    func currentFingerprints() -> [CGWindowID: TileFingerprint] {
        var out: [CGWindowID: TileFingerprint] = [:]
        for t in tiles.values {
            var dom: String?
            if BrowserRegistry.shared.isBridgeConnected {
                let title = t.tabTitle ?? t.window?.title ?? ""
                dom =
                    BrowserRegistry.shared.bridgeTabs(
                        forWindowID: t.id, title: title, bundleID: t.app?.bundleIdentifier
                    )
                    .first(where: \.active)?.domain
            }
            out[t.id] = makeFingerprint(for: t, customName: tileNames[String(t.id)], domainHint: dom)
        }
        return out
    }

    @discardableResult func saveScene(
        named name: String, icon: String = "sparkles", id: String = UUID().uuidString, store: SceneStore = .shared
    ) -> CanvasScene {
        let fps = currentFingerprints()
        let at = centres()
        let pileIndex: [CGWindowID: Int] = piles.enumerated().reduce(into: [:]) { acc, entry in
            for wid in entry.element { acc[wid] = entry.offset }
        }
        // the cards of each stack as they lie, top first: the left half of a split is the first
        let piled = piles.joined().compactMap { tiles[$0] }
        let savedTiles: [SceneTile] = (piled + ordered.filter { pileIndex[$0.id] == nil }).compactMap { t in
            guard let fp = fps[t.id]?.forDisk else { return nil }
            let pos = at[t.id] ?? t.layer.position
            let split = split(of: t)
            let sz = split?.was(t.id) ?? sizeKept(t)  // not the half's
            return SceneTile(
                fingerprint: fp,
                x: Double(pos.x), y: Double(pos.y),
                zoom: Double(ownZoom(t)),
                width: Double(sz.width), height: Double(sz.height),
                colour: tileColours[String(t.id)],
                customName: tileNames[String(t.id)],
                pinnedLive: pinnedLive.contains(t.id),
                stackGroup: pileIndex[t.id],
                splitGroup: split == nil ? nil : pileIndex[t.id],
                splitRatio: split.map { Double($0.ratio.rawValue) })
        }
        let view = viewToSave
        let scene = CanvasScene(
            id: id, name: name, icon: icon, updatedAt: Date().timeIntervalSince1970,
            camera: SavedCamera(
                scale: Double(view.scale), offsetX: Double(view.offset.x), offsetY: Double(view.offset.y)),
            tiles: savedTiles,
            zones: canvasZones.isEmpty ? nil : canvasZones)
        store.upsert(scene)
        haptic(.snap)
        showToast("Saved scene \"\(name)\"")
        log("scenes: saved one (\(savedTiles.count) tiles)")
        return scene
    }

    @discardableResult func applyScene(_ scene: CanvasScene) -> Int {
        guard free(.positions), free(.sizes), free(.arrange), free(.view) else { return 0 }
        guard page == nil else {
            showToast(Copy.Toast.pageStays)
            return 0
        }
        let liveTiles = Array(tiles.values)
        let matches = matchSceneTiles(scene.tiles, to: liveTiles, fingerprints: currentFingerprints())
        guard !matches.isEmpty else {
            showToast("No open windows match \"\(scene.name)\"")
            return 0
        }
        if full != nil { endFull() }
        if splitPair != nil { endSplitPair(animated: false) }
        if fan != nil { gather(follow: false) }
        let beforePos = centres()
        let beforeZoom = zooms()
        let beforePiles = piles
        let beforeSplits = splits
        let beforeColours = tileColours
        let beforeNames = tileNames
        let beforePins = pinnedLive
        let beforeZones = canvasZones
        let beforeCam = fly?.to ?? cam
        var targets: [CGWindowID: (CGPoint, CGFloat)] = [:]
        var groups: [Int: [CGWindowID]] = [:]
        let matchedIDs = Set(matches.map { $0.1.id })
        let maxPins = max(0, liveWanted - 1)
        var newPins = pinnedLive.filter { !matchedIDs.contains($0) }

        for (st, lt) in matches {
            guard st.x.isFinite, st.y.isFinite, st.zoom.isFinite else { continue }
            targets[lt.id] = (CGPoint(x: st.x, y: st.y), CGFloat(max(0.1, min(2.0, st.zoom))))
            if let cname = st.colour {
                tileColours[String(lt.id)] = cname
            }
            if let custom = st.customName, !custom.isEmpty {
                tileNames[String(lt.id)] = custom
            }
            if st.pinnedLive, newPins.count < maxPins, !newPins.contains(lt.id) { newPins.append(lt.id) }
            if let g = st.stackGroup { groups[g, default: []].append(lt.id) }
            paintColour(lt)
            name(lt)
        }
        let changedPinIDs = Set(beforePins).symmetricDifference(newPins)
        pinnedLive = newPins
        if !changedPinIDs.isEmpty { rebalancePinnedSlots() }
        for id in changedPinIDs {
            if let t = tiles[id] { updateStateMark(t) }
        }
        var keptPiles = piles.map { $0.filter { !matchedIDs.contains($0) } }.filter { $0.count > 1 }
        let scenePiles = groups.keys.sorted().compactMap { g -> [CGWindowID]? in
            let ids = groups[g] ?? []
            return ids.count > 1 ? ids : nil
        }
        keptPiles.append(contentsOf: scenePiles)
        piles = keptPiles
        // not split(of:): the stacks are the scene's already, and a half has still the size of a half
        let old = { (t: Tile) in self.splits.first { $0.has(t.id) } }
        let size = { (t: Tile) in old(t)?.was(t.id) ?? self.sizeKept(t) }
        let own = { (t: Tile) in old(t)?.zoom(t.id) ?? self.ownZoom(t) }
        let sides = Dictionary(grouping: matches.filter { $0.0.splitGroup != nil }, by: { $0.0.splitGroup! }).values
        let pairs = sides.filter { $0.count == 2 }.map { h in
            let (l, r) = (h[0].1, h[1].1)
            return SplitPair(
                left: l.id, right: r.id, leftWas: size(l), rightWas: size(r), leftZoom: own(l), rightZoom: own(r),
                ratio: SplitRatio(rawValue: CGFloat(h[0].0.splitRatio ?? 0.5)) ?? .even)
        }
        // a split the scene takes apart gets its own scales back before the scene sets them
        setSplits(splits + pairs.filter { p in !splits.contains(where: p.same) })
        UserDefaults.standard.set(tileColours, forKey: "colours")
        UserDefaults.standard.set(tileNames, forKey: "names")
        morph(targets)
        settlePiles(Tokens.arrange)
        if let savedZones = scene.zones {
            replaceZones(savedZones)
        } else {
            layoutZones()
        }
        registerSceneUndo(
            "Scene: \(scene.name)", pos: beforePos, zoom: beforeZoom, piles: beforePiles, splits: beforeSplits,
            colours: beforeColours,
            names: beforeNames, pins: beforePins, zones: beforeZones, cam: beforeCam)
        let safeScale = scene.camera.scale.isFinite ? max(Camera.minScale, CGFloat(scene.camera.scale)) : cam.scale
        let safeX = scene.camera.offsetX.isFinite ? CGFloat(scene.camera.offsetX) : cam.offset.x
        let safeY = scene.camera.offsetY.isFinite ? CGFloat(scene.camera.offsetY) : cam.offset.y
        let camTo = Camera(scale: safeScale, offset: CGPoint(x: safeX, y: safeY))
        glide(to: adaptCamera(camTo))
        savePlaces()
        layoutMap()
        haptic(.snap)
        showToast("Restored \"\(scene.name)\" (\(matches.count) of \(scene.tiles.count) windows)")
        return matches.count
    }

    private func registerSceneUndo(
        _ actionName: String,
        pos: [CGWindowID: CGPoint],
        zoom: [CGWindowID: CGFloat],
        piles snapPiles: [[CGWindowID]],
        splits snapSplits: [SplitPair],
        colours snapColours: [String: String],
        names snapNames: [String: String],
        pins snapPins: [CGWindowID],
        zones snapZones: [CanvasZone]? = nil,
        cam snapCam: Camera
    ) {
        undoStep(actionName) {
            $0.registerUndo(withTarget: self) { v in
                // as undoPiles and putBack: what is open is a passing look, the places are the canvas's
                if v.splitPair != nil { v.endSplitPair(animated: false) }
                v.endFull()
                v.gather(follow: false)
                let curPos = v.centres()
                let curZoom = v.zooms()
                let curPiles = v.piles
                let curSplits = v.splits
                let curColours = v.tileColours
                let curNames = v.tileNames
                let curPins = v.pinnedLive
                let curZones = v.canvasZones
                let curCam = v.fly?.to ?? v.cam
                v.piles = snapPiles
                v.setSplits(snapSplits)
                v.tileColours = snapColours
                v.tileNames = snapNames
                UserDefaults.standard.set(v.tileColours, forKey: "colours")
                UserDefaults.standard.set(v.tileNames, forKey: "names")
                v.pinnedLive = snapPins
                if curPins != snapPins { v.rebalancePinnedSlots() }
                var targets: [CGWindowID: (CGPoint, CGFloat)] = [:]
                for (id, c) in pos where v.tiles[id] != nil {
                    targets[id] = (c, zoom[id] ?? v.tiles[id]!.zoom)
                }
                if !targets.isEmpty { v.morph(targets) }
                for t in v.tiles.values {
                    v.paintColour(t)
                    v.name(t)
                    v.updateStateMark(t)
                }
                v.settlePiles(Tokens.arrange)
                if let snapZones {
                    v.replaceZones(snapZones)
                } else {
                    v.layoutZones()
                }
                v.glide(to: v.adaptCamera(snapCam))
                v.savePlaces()
                v.layoutMap()
                v.registerSceneUndo(
                    actionName, pos: curPos, zoom: curZoom, piles: curPiles, splits: curSplits, colours: curColours,
                    names: curNames, pins: curPins, zones: curZones, cam: curCam)
            }
        }
    }

    func deleteScene(id: String, store: SceneStore = .shared) {
        guard let idx = store.scenes.firstIndex(where: { $0.id == id }) else { return }
        let removed = store.scenes[idx]
        store.delete(id: id)
        haptic(.press)
        showToast("Deleted \"\(removed.name)\"", action: "Undo") { [weak self] in
            store.insert(removed, at: idx)
            self?.scenesPanel?.show()
            haptic(.snap)
        }
        registerSceneDeleteUndo(removed, index: idx, store: store)
    }

    private func registerSceneDeleteUndo(_ scene: CanvasScene, index: Int, store: SceneStore) {
        undoStep("Delete Scene") {
            $0.registerUndo(withTarget: self) { v in
                store.insert(scene, at: index)
                v.scenesPanel?.show()
                v.undoStep("Delete Scene") {
                    $0.registerUndo(withTarget: v) { v2 in
                        store.delete(id: scene.id)
                        v2.scenesPanel?.show()
                        v2.registerSceneDeleteUndo(scene, index: index, store: store)
                    }
                }
            }
        }
    }

    private func pendingWakeBox() -> PendingWakeBox {
        pendingWakeBoxes = pendingWakeBoxes.filter { $0.value.owner != nil }
        let key = ObjectIdentifier(self)
        if let box = pendingWakeBoxes[key] { return box }
        let box = PendingWakeBox(owner: self)
        pendingWakeBoxes[key] = box
        return box
    }

    var activePendingWakePlan: PendingWakePlan? {
        let now = CACurrentMediaTime()
        let box = pendingWakeBox()
        if let p = box.plan, p.expiresAt < now { box.plan = nil }
        return box.plan
    }

    func clearPendingWakePlan() {
        pendingWakeBox().plan = nil
    }

    /// Parks eligible workspace windows (strictly skipping Private/Incognito and Concealed windows), persists their
    /// URLs, browsers, profiles, positions, zooms, stacks, splits, and zones, and cleanly closes the parked windows.
    /// Zero background timers or idle work remain once parked.
    func parkScene(
        named name: String,
        icon: String = "sparkles",
        id: String = UUID().uuidString,
        store: SceneStore = .shared,
        urlsByID: [CGWindowID: URL]? = nil,
        closeWindows: Bool = true,
        confirm: Bool = true,
        completion: ((CanvasScene?) -> Void)? = nil
    ) {
        let (eligible, skipped) = parkableTiles(from: ordered, isConcealed: { self.isConcealed($0) })
        guard !eligible.isEmpty else {
            showToast("No eligible windows to park.")
            completion?(nil)
            return
        }

        let finalize: ([CGWindowID: URL]) -> Void = { [weak self] resolvedURLs in
            guard let self else {
                completion?(nil)
                return
            }
            let fps = self.currentFingerprints()
            let at = self.centres()
            let pileIndex: [CGWindowID: Int] = self.piles.enumerated().reduce(into: [:]) { acc, entry in
                for wid in entry.element { acc[wid] = entry.offset }
            }
            var splitMeta: [CGWindowID: (group: Int, side: Int, ratio: Double)] = [:]
            for (si, sp) in self.splits.enumerated() {
                splitMeta[sp.left] = (si, 0, Double(sp.ratio.rawValue))
                splitMeta[sp.right] = (si, 1, Double(sp.ratio.rawValue))
            }

            let savedTiles: [SceneTile] = eligible.compactMap { t in
                guard let fp = fps[t.id] else { return nil }
                let pos = at[t.id] ?? t.layer.position
                let sz = self.split(of: t)?.was(t.id) ?? self.sizeKept(t)  // not the half's
                let sm = splitMeta[t.id]
                let resolvedURL =
                    resolvedURLs[t.id]?.absoluteString
                    ?? fp.domain.map { "https://\($0)" }
                return SceneTile(
                    fingerprint: fp,
                    x: Double(pos.x), y: Double(pos.y),
                    zoom: Double(self.ownZoom(t)),
                    width: Double(sz.width), height: Double(sz.height),
                    colour: self.tileColours[String(t.id)],
                    customName: self.tileNames[String(t.id)],
                    pinnedLive: self.pinnedLive.contains(t.id),
                    stackGroup: pileIndex[t.id],
                    url: resolvedURL,
                    splitGroup: sm?.group,
                    splitSide: sm?.side,
                    splitRatio: sm?.ratio,
                    zoneID: self.zoneID(for: t))
            }
            let view = self.viewToSave
            let scene = CanvasScene(
                id: id, name: name, icon: icon, updatedAt: Date().timeIntervalSince1970,
                camera: SavedCamera(
                    scale: Double(view.scale), offsetX: Double(view.offset.x), offsetY: Double(view.offset.y)),
                tiles: savedTiles,
                parked: true,
                skippedPrivateOrHidden: skipped,
                zones: self.canvasZones.isEmpty ? nil : self.canvasZones)

            let commitParked = { [weak self] in
                guard let self else { return }
                store.upsert(scene)
                haptic(.snap)
                self.showToast(
                    "Parked \"\(name)\" (\(savedTiles.count) window\(savedTiles.count == 1 ? "" : "s"))",
                    action: "Wake"
                ) { [weak self] in
                    self?.wakeScene(scene)
                }
                log("scenes: parked one (\(savedTiles.count) tiles, \(skipped) skipped)")
                completion?(scene)
            }

            if closeWindows {
                let closable = eligible.filter { $0.pid != nil }
                if !closable.isEmpty {
                    if confirm && Settings.shared.bool(.confirmCloseMultiTab) {
                        // Persist parked scene only after close confirmation succeeds (never if the user cancels).
                        self.requestClose(closable, onConfirm: commitParked)
                        return
                    }
                    commitParked()
                    for (i, t) in closable.enumerated() {
                        let delay = Tokens.stagger(i, closable.count, Tokens.staggerArrange)
                        if delay <= 0.001 || calm {
                            self.closeWindow(t)
                        } else {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak t] in
                                if let self, let t, !t.closing { self.closeWindow(t) }
                            }
                        }
                    }
                    return
                }
            }
            commitParked()
        }

        if let urlsByID {
            finalize(urlsByID)
            return
        }

        // Gather any instant bridge URLs synchronously, then read remaining AX address fields off-main.
        var knownURLs: [CGWindowID: URL] = [:]
        var needAX: [(id: CGWindowID, pid: pid_t, ax: AXUIElement?)] = []
        for t in eligible {
            if BrowserRegistry.shared.isBridgeConnected {
                let title = t.tabTitle ?? t.window?.title ?? ""
                if let activeURLStr = BrowserRegistry.shared.bridgeTabs(
                    forWindowID: t.id, title: title, bundleID: t.app?.bundleIdentifier
                ).first(where: \.active)?.url,
                    let u = pageLink(activeURLStr)
                {
                    knownURLs[t.id] = u
                    continue
                }
            }
            if let pid = t.pid {
                needAX.append((t.id, pid, t.ax))
            }
        }
        guard !needAX.isEmpty else {
            finalize(knownURLs)
            return
        }
        axQueue.async {
            var resolved = knownURLs
            for item in needAX {
                if let w = axWindow(item.id, pid: item.pid, known: item.ax),
                    let u = pageLink(axString(w, kAXDocumentAttribute))
                        ?? pageLink(addressField(w).flatMap { axString($0, kAXValueAttribute) })
                {
                    resolved[item.id] = u
                }
            }
            DispatchQueue.main.async {
                finalize(resolved)
            }
        }
    }

    /// Wakes a Parked Workspace: reopens saved URLs in their original browsers/profiles and records expected
    /// geometry/splits/stacks/zones so arriving windows land cleanly back in place. Zero timers when parked.
    @discardableResult func wakeScene(
        _ scene: CanvasScene,
        openHandler: ((URL, String?, String?) -> Void)? = nil
    ) -> Int {
        guard !scene.tiles.isEmpty else {
            showToast("No saved windows in \"\(scene.name)\".")
            return 0
        }
        let now = CACurrentMediaTime()
        pendingWakeBox().plan = PendingWakePlan(
            sceneID: scene.id,
            sceneName: scene.name,
            remaining: scene.tiles,
            createdAt: now,
            expiresAt: now + 30.0)

        var opened = 0
        for st in scene.tiles {
            guard let urlStr = st.url ?? st.fingerprint.domain.map({ "https://\($0)" }),
                let url = pageLink(urlStr),
                let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
            else { continue }
            let bundle = st.fingerprint.bundleID ?? preferredBrowserForURL()
            let profile = st.fingerprint.profile
            // Seed graveyard so even if a browser arrives via stage restore, its exact spot & metadata are ready.
            graveyard.append(
                (
                    title: st.fingerprint.titleTokens.joined(separator: " "),
                    bundleID: bundle,
                    centre: CGPoint(x: st.x, y: st.y),
                    zoom: CGFloat(max(0.1, min(2.0, st.zoom))),
                    size: CGSize(width: st.width, height: st.height),
                    customName: st.customName,
                    colour: st.colour
                ))
            graveyard.removeFirst(max(0, graveyard.count - 50))
            opened += 1
            if let openHandler {
                openHandler(url, bundle, profile)
            } else {
                wakeSceneURL(url, bundleID: bundle, profile: profile)
            }
        }

        if opened > 0 {
            pollFast = max(pollFast, now + 15)
            haptic(.snap)
            showToast("Waking \"\(scene.name)\" (\(opened) window\(opened == 1 ? "" : "s"))")
            NSAccessibility.post(
                element: self, notification: .announcementRequested,
                userInfo: [
                    .announcement: "Waking \(scene.name), \(opened) windows",
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
            log("scenes: waking one (\(opened) urls)")
        } else {
            pendingWakeBox().plan = nil
            showToast("No saved web addresses to wake in \"\(scene.name)\".")
        }
        return opened
    }

    /// Integration hook called when a newly arrived tile is adopted: places it back at its parked workspace
    /// position, zoom, metadata, stack, and split cleanly.
    @discardableResult func applyPendingWakeIfNeeded(for tile: Tile, urlHint: String? = nil) -> Bool {
        let now = CACurrentMediaTime()
        let box = pendingWakeBox()
        guard var plan = box.plan else { return false }
        if plan.expiresAt < now || plan.remaining.isEmpty {
            box.plan = nil
            return false
        }
        let title = tile.tabTitle ?? tile.window?.title ?? ""
        let dom = urlHint.flatMap(normalizedDomain(from:)) ?? normalizedDomain(from: title)
        guard
            let idx = matchWakingTileIndex(
                bundleID: tile.app?.bundleIdentifier, domain: dom, title: title, in: plan)
        else { return false }

        let st = plan.remaining.remove(at: idx)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.layer.position = CGPoint(x: st.x, y: st.y)
        CATransaction.commit()
        let z = CGFloat(max(0.1, min(2.0, st.zoom)))
        setSize(tile, size: CGSize(width: st.width, height: st.height), zoom: z, centre: CGPoint(x: st.x, y: st.y))
        if let colour = st.colour {
            tileColours[String(tile.id)] = colour
            paintColour(tile)
        }
        if let customName = st.customName, !customName.isEmpty {
            tileNames[String(tile.id)] = customName
            name(tile)
        }
        if let stackGroup = st.stackGroup {
            var members = plan.arrivedStackIDs[stackGroup, default: []]
            if !members.contains(tile.id) { members.append(tile.id) }
            plan.arrivedStackIDs[stackGroup] = members
            if members.count >= 2 {
                let mSet = Set(members)
                piles.removeAll { !Set($0).isDisjoint(with: mSet) }
                piles.append(members)
                settlePiles(Tokens.arrange)
            }
        }
        if let splitGroup = st.splitGroup {
            var entry = plan.arrivedSplitIDs[splitGroup] ?? (left: nil, right: nil, ratio: st.splitRatio ?? 0.5)
            if st.splitSide == 1 {
                entry.right = tile.id
            } else {
                entry.left = tile.id
            }
            plan.arrivedSplitIDs[splitGroup] = entry
            if let lID = entry.left, let rID = entry.right, lID != rID,
                let lt = tiles[lID], let rt = tiles[rID],
                split(of: lt) == nil, split(of: rt) == nil
            {
                let mid = CGPoint(
                    x: (lt.layer.position.x + rt.layer.position.x) / 2,
                    y: (lt.layer.position.y + rt.layer.position.y) / 2)
                let ratio = SplitRatio(rawValue: CGFloat(entry.ratio)) ?? .even
                _ = makeSplit(lt, rt, ratio, mid: mid)
            }
        }
        box.plan = plan.remaining.isEmpty ? nil : plan
        layoutZones()
        savePlaces()
        layoutMap()
        return true
    }

    private func wakeSceneURL(_ url: URL, bundleID: String, profile: String?) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSWorkspace.shared.open(url)
            return
        }
        let openInApp = {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg)
        }
        // Safari's openProfile opens a blank Start Page window before the URL; keep Safari URL wakes direct.
        guard bundleID != "com.apple.Safari",
            let rawProfile = profile?.trimmingCharacters(in: .whitespacesAndNewlines), !rawProfile.isEmpty
        else {
            openInApp()
            return
        }
        let adapter = BrowserRegistry.shared.anyAdapter(for: bundleID) ?? ChromiumAdapter()
        let switchProfile: (pid_t) -> Bool = { pid in
            if adapter.openProfile(rawProfile, incognito: false, pid: pid, bundleID: bundleID) {
                return true
            }
            let match = adapter.profiles(pid: pid).first {
                $0.name.caseInsensitiveCompare(rawProfile) == .orderedSame
            }
            if let match {
                return AXUIElementPerformAction(match.item, kAXPressAction as CFString) == .success
            }
            return false
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            let pid = running.processIdentifier
            let wakeQ = DispatchQueue(label: "chukki.scene.wake.\(bundleID)")
            wakeQ.async {
                let switched = switchProfile(pid)
                let delay = switched ? 0.25 : 0
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { openInApp() }
            }
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { app, _ in
            guard let pid = app?.processIdentifier else {
                DispatchQueue.main.async { openInApp() }
                return
            }
            let wakeQ = DispatchQueue(label: "chukki.scene.wake.\(bundleID)")
            func tryMenu(_ attempt: Int) {
                wakeQ.asyncAfter(deadline: .now() + 0.25) {
                    if switchProfile(pid) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { openInApp() }
                    } else if attempt < 20 {
                        tryMenu(attempt + 1)
                    } else {
                        DispatchQueue.main.async { openInApp() }
                    }
                }
            }
            tryMenu(0)
        }
    }

    func openScenes(_ store: SceneStore = .shared) {
        if modal?.kind == .scenes { return closeModal() }
        let sp = ScenesPanel(self, store: store)
        sp.wasApp = familyFront ? NSWorkspace.shared.frontmostApplication : nil
        openModal(.scenes, sp.panel, top: 0.22)
        scenesPanel = sp
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(sp.field)
        log("scenes: open (\(store.scenes.count) saved)")
    }
}
