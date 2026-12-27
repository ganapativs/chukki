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
}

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
    var matched: [(SceneTile, Tile)] = []
    for c in candidates {
        let lt = live[c.li]
        guard !usedSaved.contains(c.si), !usedLive.contains(lt.id) else { continue }
        usedSaved.insert(c.si)
        usedLive.insert(lt.id)
        matched.append((saved[c.si], lt))
    }
    return matched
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
            return SceneTile(
                fingerprint: st.fingerprint, x: st.x, y: st.y, zoom: clampedZoom, width: st.width,
                height: st.height, colour: st.colour, customName: st.customName, pinnedLive: st.pinnedLive,
                stackGroup: st.stackGroup)
        }
        return CanvasScene(
            id: scene.id, name: scene.name, icon: scene.icon, updatedAt: safeUpdated,
            camera: SavedCamera(scale: camScale, offsetX: camX, offsetY: camY), tiles: safeTiles)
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
}

/// Renders a miniature procedural preview of a saved Scene's actual tile geometry and colours.
final class SceneMiniMapView: NSView {
    let scene: CanvasScene
    let ink: NSColor
    let selected: Bool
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
        layer!.borderWidth = Tokens.hairline
        layer!.borderColor = (selected ? NSColor.white.withAlphaComponent(0.28) : ink.withAlphaComponent(0.12)).cgColor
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
            let fill: NSColor
            if selected {
                fill = NSColor.white.withAlphaComponent(st.pinnedLive ? 0.96 : 0.72)
            } else if let cname = st.colour, let c = tileColourPalette(cname) {
                fill = c.withAlphaComponent(0.88)
            } else {
                fill = ink.withAlphaComponent(st.pinnedLive ? 0.65 : 0.36)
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

/// Spotlight-style glass gallery modal for saving, previewing, updating, and restoring Scenes (`⌃⌥J`).
final class ScenesPanel: NSObject, NSTextFieldDelegate {
    static let iconChoices = [
        "sparkles", "chevron.left.forwardslash.chevron.right", "book", "music.note", "briefcase",
    ]
    unowned let v: CanvasView
    let store: SceneStore
    let panel: NSView, field = NSTextField(), rows: SwitcherRows, empty: NSView, hintBar: NSTextField
    private let iconThumb = CALayer()
    private var iconButtons: [Press] = []
    private var selectedIcon = "sparkles"
    private(set) var pick = 0
    private var rowHeight: CGFloat = 58

    init(_ v: CanvasView, store: SceneStore = .shared) {
        self.v = v
        self.store = store
        let n = CGFloat(min(max(store.scenes.count, 3), 5))
        let H = 104 + 58 * n
        let (p, content) = glass(NSSize(width: 640, height: H), radius: Tokens.Radius.switcher)
        let ink = v.ink
        panel = p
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
            "Name your layout above and press Save.", Tokens.caption,
            ink.withAlphaComponent(Tokens.inkSecondary), align: .center)
        emptySub.frame = NSRect(x: 0, y: (58 * n) / 2 - 30, width: 560, height: 15)
        emptyWrap.addSubview(emptyIcon)
        emptyWrap.addSubview(emptyTitle)
        emptyWrap.addSubview(emptySub)
        empty = emptyWrap
        hintBar = textLabel(
            "\u{21A9} Restore   \u{2318}\u{232B} Delete   \u{238B} Dismiss",
            Tokens.caption, ink.withAlphaComponent(Tokens.inkTertiary))
        hintBar.alignment = .center
        super.init()
        rows.onStep = { [weak self] d in self?.move(d) }

        let icon = NSImageView(frame: NSRect(x: 18, y: H - 42, width: 20, height: 20))
        icon.image = Copy.icon("scenes")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        icon.imageScaling = .scaleNone
        icon.imageAlignment = .alignCenter
        icon.contentTintColor = Tokens.accent
        content.addSubview(icon)

        configureCenteredInput(
            field, font: Tokens.font(Tokens.switcherField), textColor: ink.withAlphaComponent(Tokens.inkPrimary),
            placeholder: "Save current layout as a Scene\u{2026}",
            placeholderColor: ink.withAlphaComponent(Tokens.inkTertiary), tracking: Tokens.switcherField.tracking)
        field.delegate = self
        field.frame = NSRect(x: 44, y: H - 54, width: 326, height: 44)
        content.addSubview(field)

        // Unified continuous capsule tray holding 5 circular SF Symbol icon choices with a sliding accent thumb.
        let iconTray = NSView(frame: NSRect(x: 388, y: H - 46, width: 144, height: 28))
        iconTray.wantsLayer = true
        iconTray.layer!.cornerRadius = 14
        iconTray.layer!.cornerCurve = .continuous
        iconTray.layer!.backgroundColor = ink.withAlphaComponent(0.07).cgColor
        iconTray.layer!.borderWidth = Tokens.hairline
        iconTray.layer!.borderColor = ink.withAlphaComponent(0.12).cgColor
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
        let saveBtn = Press(title: "Save") { [weak self] in self?.createFromField() }
        saveBtn.frame = NSRect(x: 544, y: H - 46, width: 78, height: 28)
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
        content.addSubview(saveBtn)

        let across = NSBox(frame: NSRect(x: 0, y: H - 64, width: 640, height: 1))
        across.boxType = .separator
        content.addSubview(across)

        let bottomLine = NSBox(frame: NSRect(x: 0, y: 28, width: 640, height: 1))
        bottomLine.boxType = .separator
        content.addSubview(bottomLine)

        hintBar.frame = NSRect(x: 16, y: 7, width: 608, height: 16)
        content.addSubview(rows)
        content.addSubview(empty)
        content.addSubview(hintBar)
        show()
    }

    private func paintIconChips(animated: Bool = true) {
        let ink = v.ink
        let idx = ScenesPanel.iconChoices.firstIndex(of: selectedIcon) ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || calm)
        CATransaction.setAnimationDuration(0.16)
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

    private func createFromField() {
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "Scene \(store.scenes.count + 1)" : name
        v.saveScene(named: finalName, icon: selectedIcon, store: store)
        field.stringValue = ""
        pick = 0
        show()
    }

    func move(_ d: Int) {
        guard !store.scenes.isEmpty else { return }
        let was = pick
        pick = min(max(pick + d, 0), store.scenes.count - 1)
        show()
        if pick != was { haptic(.pass) }
    }

    func show() {
        rows.subviews.forEach { $0.removeFromSuperview() }
        let list = store.scenes
        empty.isHidden = !list.isEmpty
        guard !list.isEmpty else { return }
        pick = min(max(pick, 0), list.count - 1)
        let fit = max(1, Int(rows.bounds.height / rowHeight))
        let start = max(0, min(pick - fit / 2, list.count - fit))
        let liveTiles = Array(v.tiles.values)
        let fps = v.currentFingerprints()
        let ink = v.ink

        let onAccent = NSColor(cgColor: Tokens.onAccent(v)) ?? .white
        for (i, scene) in list.enumerated().dropFirst(start).prefix(fit) {
            let on = i == pick
            let fg = on ? onAccent : ink
            let matchedCount = matchSceneTiles(scene.tiles, to: liveTiles, fingerprints: fps).count
            let stackCount = Set(scene.tiles.compactMap(\.stackGroup)).count
            let pinCount = scene.tiles.filter(\.pinnedLive).count
            let metaParts = [
                "\(matchedCount) of \(scene.tiles.count) open",
                stackCount > 0 ? "\(stackCount) stack\(stackCount == 1 ? "" : "s")" : "",
                pinCount > 0 ? "\(pinCount) live" : "",
            ].filter { !$0.isEmpty }

            let row = SwitcherRow(
                frame: NSRect(
                    x: 0, y: rows.bounds.height - CGFloat(i - start + 1) * rowHeight, width: 616, height: rowHeight - 4)
            )
            row.wantsLayer = true
            row.layer!.cornerRadius = 10
            row.layer!.cornerCurve = .continuous
            row.layer!.backgroundColor = on ? Tokens.accentFill(v) : ink.withAlphaComponent(0.03).cgColor
            row.ink = fg
            row.picked = on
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

            let title = textLabel(scene.name, (14, .semibold, -0.1), fg.withAlphaComponent(on ? 1 : Tokens.inkPrimary))
            title.frame = NSRect(x: 112, y: 25, width: 320, height: 19)
            row.addSubview(title)

            let sub = textLabel(
                metaParts.joined(separator: " \u{00B7} "), Tokens.caption,
                fg.withAlphaComponent(on ? 0.85 : Tokens.inkSecondary))
            sub.frame = NSRect(x: 90, y: 8, width: 360, height: 15)
            row.addSubview(sub)

            let updateBtn = Press(title: "Update") { [weak self] in
                guard let self else { return }
                self.v.saveScene(named: scene.name, icon: scene.icon, id: scene.id, store: self.store)
                self.show()
            }
            updateBtn.frame = NSRect(x: 492, y: 15, width: 62, height: 24)
            updateBtn.isBordered = false
            updateBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            updateBtn.contentTintColor = on ? fg : ink.withAlphaComponent(Tokens.inkPrimary)
            updateBtn.attributedTitle = NSAttributedString(
                string: "Update",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: on ? fg : ink.withAlphaComponent(Tokens.inkPrimary),
                ])
            updateBtn.press = true
            updateBtn.hoverInk = fg
            updateBtn.wantsLayer = true
            updateBtn.ground = on ? NSColor.white.withAlphaComponent(0.18) : ink.withAlphaComponent(0.08)
            row.addSubview(updateBtn)

            let delBtn = Press(title: "") { [weak self] in
                guard let self else { return }
                self.v.deleteScene(id: scene.id, store: self.store)
                self.show()
            }
            delBtn.frame = NSRect(x: 568, y: 15, width: 24, height: 24)
            delBtn.isBordered = false
            delBtn.imagePosition = .imageOnly
            delBtn.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete Scene")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            delBtn.contentTintColor = fg.withAlphaComponent(on ? 0.92 : Tokens.inkSecondary)
            delBtn.press = true
            delBtn.hoverInk = on ? .white : .systemRed
            delBtn.wantsLayer = true
            row.addSubview(delBtn)

            rows.addSubview(row)
        }
    }

    private func applySelected() {
        guard store.scenes.indices.contains(pick) else { return }
        let scene = store.scenes[pick]
        let v = self.v
        v.closeModal()
        v.applyScene(scene)
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        if sel == #selector(NSResponder.deleteToBeginningOfLine(_:)), mods.contains(.command) {
            guard field.stringValue.isEmpty else { return false }
            if store.scenes.indices.contains(pick) {
                v.deleteScene(id: store.scenes[pick].id, store: store)
                show()
            }
            return true
        }
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)):
            if !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                createFromField()
            } else {
                withExtendedLifetime(self) { applySelected() }
            }
        case #selector(NSResponder.cancelOperation(_:)):
            v.closeModal()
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
        let savedTiles: [SceneTile] = ordered.compactMap { t in
            guard let fp = fps[t.id] else { return nil }
            let pos = at[t.id] ?? t.layer.position
            let sz = sizeKept(t)
            return SceneTile(
                fingerprint: fp,
                x: Double(pos.x), y: Double(pos.y),
                zoom: Double(ownZoom(t)),
                width: Double(sz.width), height: Double(sz.height),
                colour: tileColours[String(t.id)],
                customName: tileNames[String(t.id)],
                pinnedLive: pinnedLive.contains(t.id),
                stackGroup: pileIndex[t.id])
        }
        let view = viewToSave
        let scene = CanvasScene(
            id: id, name: name, icon: icon, updatedAt: Date().timeIntervalSince1970,
            camera: SavedCamera(
                scale: Double(view.scale), offsetX: Double(view.offset.x), offsetY: Double(view.offset.y)),
            tiles: savedTiles)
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
        setSplits(splits)  // a split the scene takes apart gets its own scales back before the scene sets them
        UserDefaults.standard.set(tileColours, forKey: "colours")
        UserDefaults.standard.set(tileNames, forKey: "names")
        morph(targets)
        settlePiles(Tokens.arrange)
        registerSceneUndo(
            "Scene: \(scene.name)", pos: beforePos, zoom: beforeZoom, piles: beforePiles, splits: beforeSplits,
            colours: beforeColours,
            names: beforeNames, pins: beforePins, cam: beforeCam)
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
        cam snapCam: Camera
    ) {
        undoStep(actionName) {
            $0.registerUndo(withTarget: self) { v in
                let curPos = v.centres()
                let curZoom = v.zooms()
                let curPiles = v.piles
                let curSplits = v.splits
                let curColours = v.tileColours
                let curNames = v.tileNames
                let curPins = v.pinnedLive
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
                v.glide(to: v.adaptCamera(snapCam))
                v.savePlaces()
                v.layoutMap()
                v.registerSceneUndo(
                    actionName, pos: curPos, zoom: curZoom, piles: curPiles, splits: curSplits, colours: curColours,
                    names: curNames, pins: curPins, cam: curCam)
            }
        }
    }

    func deleteScene(id: String, store: SceneStore = .shared) {
        store.delete(id: id)
        haptic(.press)
    }

    func openScenes(_ store: SceneStore = .shared) {
        if modal?.kind == .scenes { return closeModal() }
        let sp = ScenesPanel(self, store: store)
        openModal(.scenes, sp.panel, top: 0.22)
        scenesPanel = sp
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(sp.field)
        log("scenes: open (\(store.scenes.count) saved)")
    }
}
