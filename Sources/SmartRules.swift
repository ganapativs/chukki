// Domain-Auto-Stacking & Smart Rules: zero-friction built-in toggles (Auto-stack Media/Music, Auto-stack by Domain,
// Auto-color by Profile) plus customizable JSON rules evaluated deterministically through a pure planner.
import AppKit

enum RuleMatchKind: String, Codable, CaseIterable {
    case domain = "Domain"
    case app = "App"
    case profile = "Profile"
    case titleContains = "Title"
}

enum RuleAction: Codable, Equatable {
    case stackGroup(String)
    case colour(String)
    case pinLive

    var summary: String {
        switch self {
        case .stackGroup(let g): "Stack \"\(g)\""
        case .colour(let c): "Colour \(c)"
        case .pinLive: "Keep Live"
        }
    }
}

struct SmartRule: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var enabled: Bool
    var matchKind: RuleMatchKind
    var pattern: String
    var action: RuleAction
}

struct SmartRulePlan: Equatable {
    var stackGroups: [[CGWindowID]]
    var colours: [CGWindowID: String]
    var pins: [CGWindowID]
    var isEmpty: Bool { stackGroups.isEmpty && colours.isEmpty && pins.isEmpty }
}

final class SmartRulesStore: ObservableObject {
    static let shared = SmartRulesStore()
    private static let ioQueue = DispatchQueue(label: "chukki.rules.io", qos: .utility)
    static let defaultURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chukki/rules.json")
    }()
    let url: URL
    @Published private(set) var rules: [SmartRule] = []

    init(url: URL = SmartRulesStore.defaultURL) {
        self.url = url
        load()
    }

    private var backupURL: URL { url.appendingPathExtension("bak") }

    func load() {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                rules = try JSONDecoder().decode([SmartRule].self, from: data)
                return
            } catch {
                log("rules: failed to load primary (\(error.localizedDescription))")
            }
        }
        guard fm.fileExists(atPath: backupURL.path) else { return }
        do {
            let data = try Data(contentsOf: backupURL)
            rules = try JSONDecoder().decode([SmartRule].self, from: data)
            log("rules: recovered from backup")
        } catch {
            log("rules: failed to load backup (\(error.localizedDescription))")
        }
    }

    func save() {
        let snapshot = rules
        let target = url
        let backup = backupURL
        Self.ioQueue.async {
            do {
                let fm = FileManager.default
                try fm.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(snapshot)
                if fm.fileExists(atPath: target.path),
                    let existing = try? Data(contentsOf: target),
                    (try? JSONDecoder().decode([SmartRule].self, from: existing)) != nil
                {
                    try? fm.removeItem(at: backup)
                    try? fm.copyItem(at: target, to: backup)
                }
                try data.write(to: target, options: .atomic)
            } catch {
                log("rules: failed to save (\(error.localizedDescription))")
            }
        }
    }

    /// Drains any pending asynchronous rule writes synchronously so quit never loses recent edits.
    func flush() {
        Self.ioQueue.sync {}
    }

    func add(_ rule: SmartRule) {
        rules.append(rule)
        save()
    }

    func toggle(id: String) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].enabled.toggle()
        save()
    }

    func remove(id: String) {
        rules.removeAll { $0.id == id }
        save()
    }
}

private let mediaDomains: Set<String> = [
    "music.youtube.com", "open.spotify.com", "music.apple.com", "soundcloud.com", "tidal.com",
]
private let mediaAppNames: [String] = ["youtube music", "spotify", "apple music", "soundcloud", "tidal"]
private let profilePalette = ["Blue", "Green", "Purple", "Orange", "Mint", "Pink", "Yellow", "Red"]

/// Deterministic rule planner: pure function taking current tile fingerprints and returning stack groups,
/// colour assignments, and Always-Live pin additions respecting `liveCap` (`liveWanted - 1`).
func planSmartRules(
    tiles: [Tile],
    fingerprints: [CGWindowID: TileFingerprint],
    existingColours: [CGWindowID: String],
    existingPins: [CGWindowID],
    liveCap: Int,
    rules: [SmartRule],
    autoStackMedia: Bool,
    autoStackDomain: Bool,
    autoColorProfile: Bool
) -> SmartRulePlan {
    var groups: [String: [CGWindowID]] = [:]
    var groupOrder: [String] = []
    var colours: [CGWindowID: String] = [:]
    var pins: [CGWindowID] = []
    var pinSet = Set(existingPins)

    func appendToGroup(_ key: String, id: CGWindowID) {
        if groups[key] == nil { groupOrder.append(key) }
        if groups[key]?.contains(id) != true { groups[key, default: []].append(id) }
    }

    // Deterministic FNV-1a profile -> palette mapping so adding/removing profiles never shifts existing colours.
    func profileColour(_ profile: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in profile.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return profilePalette[Int(hash % UInt64(profilePalette.count))]
    }
    var profileColourMap: [String: String] = [:]
    for t in tiles {
        if let prof = fingerprints[t.id]?.profile, !prof.isEmpty, profileColourMap[prof] == nil {
            profileColourMap[prof] = profileColour(prof)
        }
    }

    for t in tiles {
        guard let fp = fingerprints[t.id] else { continue }
        let dom = fp.domain?.lowercased() ?? ""
        let app = fp.appName?.lowercased() ?? ""
        let prof = fp.profile ?? ""
        let titleLow = (t.tabTitle ?? t.window?.title ?? "").lowercased()

        if autoStackMedia {
            let isMedia =
                mediaDomains.contains(dom) || mediaAppNames.contains { app.contains($0) || titleLow.contains($0) }
            if isMedia { appendToGroup("__builtin_media__", id: t.id) }
        }
        if autoStackDomain, !dom.isEmpty {
            appendToGroup("__builtin_domain__:\(dom)", id: t.id)
        }
        if autoColorProfile, !prof.isEmpty, existingColours[t.id] == nil, let assigned = profileColourMap[prof] {
            colours[t.id] = assigned
        }
        for rule in rules where rule.enabled {
            let needle = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            let hit: Bool
            switch rule.matchKind {
            case .domain: hit = !dom.isEmpty && (dom == needle || dom.hasSuffix("." + needle))
            case .app: hit = !app.isEmpty && app.contains(needle)
            case .profile: hit = !prof.isEmpty && prof.lowercased().contains(needle)
            case .titleContains: hit = titleLow.contains(needle)
            }
            guard hit else { continue }
            switch rule.action {
            case .stackGroup(let g):
                let gKey = "custom:\(g.lowercased())"
                appendToGroup(gKey, id: t.id)
            case .colour(let c):
                if existingColours[t.id] != c { colours[t.id] = c }
            case .pinLive:
                if !pinSet.contains(t.id), pinSet.count < liveCap {
                    pinSet.insert(t.id)
                    pins.append(t.id)
                }
            }
        }
    }

    let stacks = groupOrder.compactMap { key -> [CGWindowID]? in
        guard let ids = groups[key], ids.count >= 2 else { return nil }
        return ids
    }
    return SmartRulePlan(stackGroups: stacks, colours: colours, pins: pins)
}

extension CanvasView {
    var anySmartRuleEnabled: Bool {
        Settings.shared.bool(.autoStackMedia) || Settings.shared.bool(.autoStackDomain)
            || Settings.shared.bool(.autoColorProfile) || SmartRulesStore.shared.rules.contains(where: \.enabled)
    }

    @discardableResult func applySmartRules(
        store: SmartRulesStore = .shared, interactive: Bool = false
    ) -> SmartRulePlan {
        let empty = SmartRulePlan(stackGroups: [], colours: [:], pins: [])
        guard drag == nil, page == nil, fan == nil, full == nil, splitPair == nil else {
            if interactive {
                if page != nil {
                    showToast(Copy.Toast.pageStays)
                } else if splitPair != nil {
                    showToast("Exit Split to apply smart rules.")
                } else if full != nil {
                    showToast("Exit Focus mode to apply smart rules.")
                } else if fan != nil {
                    showToast("Close the spread stack to apply smart rules.")
                } else if drag != nil {
                    showToast("Finish dragging before applying smart rules.")
                }
            }
            return empty
        }
        if lock.contains(.arrange) {
            if interactive { lockedTry(.arrange) }
            return empty
        }
        let s = Settings.shared
        let liveTiles = ordered.filter { $0.staged }
        let existingColours: [CGWindowID: String] = liveTiles.reduce(into: [:]) { acc, t in
            if let c = tileColours[String(t.id)] { acc[t.id] = c }
        }
        let plan = planSmartRules(
            tiles: liveTiles,
            fingerprints: currentFingerprints(),
            existingColours: existingColours,
            existingPins: pinnedLive,
            liveCap: max(0, liveWanted - 1),
            rules: store.rules,
            autoStackMedia: s.bool(.autoStackMedia),
            autoStackDomain: s.bool(.autoStackDomain),
            autoColorProfile: s.bool(.autoColorProfile))
        guard !plan.isEmpty else {
            if interactive { showToast("No smart rule changes to apply") }
            return plan
        }
        let beforePos = centres()
        let beforeZoom = zooms()
        let beforePiles = piles
        let beforeSplits = splits
        let beforeColours = tileColours
        let beforePins = pinnedLive
        var nextColours = tileColours
        for (id, cname) in plan.colours {
            nextColours[String(id)] = cname
        }
        var nextPins = pinnedLive
        for id in plan.pins where !nextPins.contains(id) {
            nextPins.append(id)
        }
        var nextPiles = piles
        if !plan.stackGroups.isEmpty {
            var claimed: Set<CGWindowID> = []
            for group in plan.stackGroups {
                let unique = group.filter { claimed.insert($0).inserted }
                guard unique.count > 1 else { continue }
                let gSet = Set(unique)
                nextPiles = nextPiles.map { $0.filter { !gSet.contains($0) } }.filter { $0.count > 1 }
                nextPiles.append(unique)
            }
        }
        let changedColours = nextColours != beforeColours
        let changedPins = nextPins != beforePins
        let changedPiles = Set(nextPiles.map(Set.init)) != Set(beforePiles.map(Set.init))
        guard changedColours || changedPins || changedPiles else {
            if interactive { showToast("No smart rule changes to apply") }
            return plan
        }
        if changedColours {
            tileColours = nextColours
            UserDefaults.standard.set(tileColours, forKey: "colours")
            for (id, _) in plan.colours {
                if let t = tiles[id] { paintColour(t) }
            }
        }
        if changedPins {
            pinnedLive = nextPins
            rebalancePinnedSlots()
            for id in plan.pins {
                if let t = tiles[id] {
                    name(t)
                    updateStateMark(t)
                }
            }
        }
        if changedPiles {
            piles = nextPiles
            setSplits(splits)
            settlePiles()
        }
        registerSmartUndo(
            "Smart Rules", pos: beforePos, zoom: beforeZoom, piles: beforePiles, splits: beforeSplits,
            colours: beforeColours,
            pins: beforePins)
        savePlaces()
        layoutMap()
        if interactive {
            let summary = [
                plan.stackGroups.isEmpty ? "" : "\(plan.stackGroups.count) stack(s)",
                plan.colours.isEmpty ? "" : "\(plan.colours.count) colour(s)",
                plan.pins.isEmpty ? "" : "\(plan.pins.count) live pin(s)",
            ].filter { !$0.isEmpty }.joined(separator: ", ")
            haptic(.snap)
            showToast("Applied smart rules: \(summary)")
        }
        log(
            "rules: applied \(plan.stackGroups.count) stack(s), \(plan.colours.count) colour(s), \(plan.pins.count) pin(s)"
        )
        return plan
    }

    private func registerSmartUndo(
        _ actionName: String,
        pos: [CGWindowID: CGPoint],
        zoom: [CGWindowID: CGFloat],
        piles snapPiles: [[CGWindowID]],
        splits snapSplits: [SplitPair],
        colours snapColours: [String: String],
        pins snapPins: [CGWindowID]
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
                let curPins = v.pinnedLive
                v.piles = snapPiles
                v.setSplits(snapSplits)
                v.tileColours = snapColours
                UserDefaults.standard.set(v.tileColours, forKey: "colours")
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
                v.settlePiles()
                v.savePlaces()
                v.layoutMap()
                v.registerSmartUndo(
                    actionName, pos: curPos, zoom: curZoom, piles: curPiles, splits: curSplits, colours: curColours,
                    pins: curPins)
            }
        }
    }
}
