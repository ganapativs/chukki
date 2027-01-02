// PageWatch: watch any explicitly armed tile for changes or completion ("until still").
// Reuses the existing 64-band frame digest (zero extra captures, zero idle work when unarmed).
import AppKit

enum PageWatchMode: String, Codable, CaseIterable {
    case anyChange
    case untilStill
}

enum PageWatchEvent: Equatable {
    case none
    case changed
    case settled
}

struct PageWatchEntry: Equatable {
    let tileID: CGWindowID
    let mode: PageWatchMode
    let armedAt: Double
    var baseline: [UInt64]
    var lastDigest: [UInt64]
    var sawChange: Bool
    var lastChangeAt: Double
    var minDivergentBands: Int
    var stillDuration: Double
}

/// Pure, timer-free state machine driving Watch for Changes.
struct PageWatchEngine {
    static let bandCount = 64
    static let defaultMinDivergentBands = 2
    static let defaultStillDuration = 2.0

    private(set) var entries: [CGWindowID: PageWatchEntry] = [:]

    var isEmpty: Bool { entries.isEmpty }
    var armedCount: Int { entries.count }

    func entry(for tileID: CGWindowID) -> PageWatchEntry? { entries[tileID] }

    /// Normalizes a 64-band digest or 256-part (64x4) row digest into exactly 64 UInt64 band hashes.
    static func foldTo64Bands(_ digest: [UInt64]) -> [UInt64] {
        guard !digest.isEmpty else { return [] }
        if digest.count == bandCount { return digest }
        var out = [UInt64](repeating: 0, count: bandCount)
        if digest.count == bandCount * 4 {
            for b in 0..<bandCount {
                let i = b * 4
                var h = digest[i]
                h ^= digest[i + 1] &* 0x9e37_79b9_7f4a_7c15
                h ^= digest[i + 2] &* 0xbf58_476d_1ce4_e5b9
                h ^= digest[i + 3] &* 0x94d0_49bb_1331_11eb
                out[b] = h
            }
            return out
        }
        for (idx, val) in digest.enumerated() {
            let slot = (idx * bandCount) / max(1, digest.count)
            out[min(bandCount - 1, slot)] ^= val &* (UInt64(idx &+ 1) &* 0x9e37_79b9_7f4a_7c15)
        }
        return out
    }

    static func divergentBandCount(_ a: [UInt64], _ b: [UInt64]) -> Int {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var diff = 0
        for i in 0..<a.count where a[i] != b[i] { diff += 1 }
        return diff
    }

    /// Lightweight 64-band FNV/WyMix digest computed directly from an already-captured IOSurface.
    /// Called ONLY on explicitly armed tiles when the caller does not pass Tile's precomputed digest.
    static func computeDigest64(from surface: IOSurface) -> [UInt64]? {
        let w = surface.width
        let h = surface.height
        let bpr = surface.bytesPerRow
        guard w > 0, h > 0, bpr >= w * 4,
            surface.bytesPerElement == 4 || surface.pixelFormat == 0x4247_5241,
            let base = surface.lockedPixels()
        else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        var out = [UInt64](repeating: 0, count: bandCount)
        let strideBytes = max(4, (w * 4) / 32)
        for band in 0..<bandCount {
            let y = min(h - 1, (band * 2 + 1) * h / (bandCount * 2))
            let row = base + y * bpr
            var acc: UInt64 = 0xcbf2_9ce4_8422_2325
            var x = 0
            while x + 3 < w * 4 {
                let word =
                    UInt64(row[x]) | (UInt64(row[x + 1]) << 8) | (UInt64(row[x + 2]) << 16)
                    | (UInt64(row[x + 3]) << 24)
                acc = (acc ^ word) &* 0x100_0000_01b3
                x += strideBytes
            }
            out[band] = acc
        }
        return out
    }

    mutating func arm(
        tileID: CGWindowID, mode: PageWatchMode, baseline: [UInt64], at now: Double,
        minDivergentBands: Int = defaultMinDivergentBands, stillDuration: Double = defaultStillDuration
    ) {
        let folded = Self.foldTo64Bands(baseline)
        entries[tileID] = PageWatchEntry(
            tileID: tileID, mode: mode, armedAt: now, baseline: folded, lastDigest: folded, sawChange: false,
            lastChangeAt: now, minDivergentBands: max(1, minDivergentBands), stillDuration: max(0.1, stillDuration))
    }

    mutating func disarm(tileID: CGWindowID) {
        entries.removeValue(forKey: tileID)
    }

    /// Evaluates one frame digest for `tileID`. O(1) no-op if unarmed.
    /// Automatically disarms and returns `.changed` or `.settled` upon firing.
    mutating func evaluate(tileID: CGWindowID, digest: [UInt64], at now: Double) -> PageWatchEvent {
        guard var entry = entries[tileID] else { return .none }
        let folded = Self.foldTo64Bands(digest)
        guard !folded.isEmpty else { return .none }
        if entry.baseline.isEmpty {
            entry.baseline = folded
            entry.lastDigest = folded
            entry.lastChangeAt = now
            entries[tileID] = entry
            return .none
        }
        switch entry.mode {
        case .anyChange:
            if Self.divergentBandCount(entry.baseline, folded) >= entry.minDivergentBands {
                entries.removeValue(forKey: tileID)
                return .changed
            }
            entry.lastDigest = folded
            entries[tileID] = entry
            return .none
        case .untilStill:
            let diff = Self.divergentBandCount(entry.lastDigest, folded)
            if diff >= entry.minDivergentBands {
                entry.sawChange = true
                entry.lastChangeAt = now
                entry.lastDigest = folded
                entries[tileID] = entry
                return .none
            }
            if entry.sawChange, now - entry.lastChangeAt >= entry.stillDuration {
                entries.removeValue(forKey: tileID)
                return .settled
            }
            return .none
        }
    }

    /// Checks armed `.untilStill` entries that already observed motion and have now been quiet >= `stillDuration`.
    /// O(1) empty return when no watches are armed.
    mutating func tick(at now: Double) -> [(tileID: CGWindowID, mode: PageWatchMode, event: PageWatchEvent)] {
        guard !entries.isEmpty else { return [] }
        var fired: [(CGWindowID, PageWatchMode, PageWatchEvent)] = []
        for (id, entry) in entries {
            guard entry.mode == .untilStill, entry.sawChange, now - entry.lastChangeAt >= entry.stillDuration else {
                continue
            }
            fired.append((id, entry.mode, .settled))
        }
        for (id, _, _) in fired { entries.removeValue(forKey: id) }
        return fired
    }

    /// Pure visibility gate so armed watch badges never float over Focus Mode, Split Focus, Page Full,
    /// hidden stack cards, concealed/closed tiles, or blocking overlays.
    static func shouldShowBadge(
        camScale: CGFloat,
        tileViewRect: CGRect,
        canvasBounds: CGRect,
        badgeSize: CGSize = CGSize(width: 88, height: 22),
        solidMode: Bool,
        focusActive: Bool,
        splitActive: Bool,
        pageFullActive: Bool,
        tileHidden: Bool,
        hiddenInStack: Bool,
        fanHidesTile: Bool,
        concealed: Bool,
        closing: Bool,
        overlayBlocks: Bool,
        nearFocusedTile: Bool
    ) -> Bool {
        guard !solidMode, !focusActive, !splitActive, !pageFullActive,
            !tileHidden, !hiddenInStack, !fanHidesTile, !concealed, !closing,
            !overlayBlocks, !nearFocusedTile,
            camScale < 0.90, tileViewRect.width >= 120, tileViewRect.height >= 80,
            tileViewRect.intersects(canvasBounds)
        else { return false }
        let origin = CGPoint(
            x: (tileViewRect.maxX - badgeSize.width - 10).rounded(),
            y: (tileViewRect.maxY - badgeSize.height - 10).rounded())
        return CGRect(origin: origin, size: badgeSize).intersects(canvasBounds)
    }
}

/// Subtle armed indicator badge rendered using Tokens info blue + eye symbol.
/// Strictly static while armed (no spinning/pulsing idle frames).
final class PageWatchBadge: NSView {
    let tileID: CGWindowID
    var onTap: (() -> Void)?

    private let dot = CALayer()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "Watching")

    init(tileID: CGWindowID) {
        self.tileID = tileID
        super.init(frame: NSRect(x: 0, y: 0, width: 88, height: 22))
        wantsLayer = true
        layer!.cornerRadius = 11
        layer!.cornerCurve = .continuous
        layer!.borderWidth = Tokens.hairline
        layer!.zPosition = 6

        dot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
        dot.cornerRadius = 3
        dot.position = CGPoint(x: 10, y: 11)
        dot.actions = Chrome.still("backgroundColor")
        layer!.addSublayer(dot)

        icon.imageScaling = .scaleProportionallyDown
        icon.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        icon.image = NSImage(systemSymbolName: "eye.fill", accessibilityDescription: "Watching")
        icon.frame = NSRect(x: 18, y: 4, width: 13, height: 14)
        addSubview(icon)

        label.font = Tokens.font((10.5, .semibold, 0))
        label.frame = NSRect(x: 33, y: 4, width: 50, height: 14)
        addSubview(label)

        restyle(Settings.shared.theme)
        toolTip = "Watching for changes \u{00B7} Click to stop"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Watching for changes. Click to stop.")
    }
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        haptic(.change)
        onTap?()
    }

    func restyle(_ theme: Theme) {
        let light = theme.light
        let ink = theme.ink
        let info = Tokens.tileColour(named: "Blue") ?? Tokens.accent
        layer?.backgroundColor = Tokens.hudFill(light: light, alphaLight: 0.92, alphaDark: 0.88).cgColor
        layer?.borderColor = info.withAlphaComponent(highContrast ? 0.9 : 0.45).cgColor
        layer?.borderWidth = highContrast ? 1.0 : Tokens.hairline
        dot.backgroundColor = info.cgColor
        icon.contentTintColor = info
        label.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
    }
}

private let pageWatchDigestQueue = DispatchQueue(label: "app.chukki.pagewatch.digest", qos: .utility)

private final class PageWatchHost {
    var engine = PageWatchEngine()
    var badges: [CGWindowID: PageWatchBadge] = [:]
    var pendingSettleWork: [CGWindowID: DispatchWorkItem] = [:]
    var lastDigestAt: [CGWindowID: Double] = [:]
    var inFlightDigest: Set<CGWindowID> = []
}

private let watchHosts = NSMapTable<CanvasView, PageWatchHost>.weakToStrongObjects()

private func watchHost(for canvas: CanvasView) -> PageWatchHost {
    if let h = watchHosts.object(forKey: canvas) { return h }
    let h = PageWatchHost()
    watchHosts.setObject(h, forKey: canvas)
    return h
}

extension CanvasView {
    /// Arms or disarms Watch for Changes on `tile`. Reuses the existing 64-band frame digest.
    func togglePageWatch(for tile: Tile, mode: PageWatchMode = .untilStill) {
        let host = watchHost(for: self)
        if host.engine.entry(for: tile.id) != nil {
            clearPageWatch(for: tile.id)
            showToast("Stopped watching")
            return
        }
        guard tiles[tile.id] === tile, !tile.closing, !isConcealed(tile), tile.paused != .concealed else { return }
        // Arm immediately with an empty baseline; compute the initial IOSurface digest off-main so main never locks IOSurface.
        let now = CACurrentMediaTime()
        host.engine.arm(tileID: tile.id, mode: mode, baseline: [], at: now)
        if let surface = tile.layer.contents as? IOSurface {
            scheduleOffMainPageWatchDigest(for: tile, surface: surface, at: now)
        }
        haptic(.change)
        updateStateMark(tile, animate: true)
        syncPageWatchBadges()
        let desc = mode == .anyChange ? "Watching for changes" : "Watching until page finishes updating"
        showToast("\(desc) in \"\(title(tile, profile: false))\"")
    }

    func clearPageWatch(for tileID: CGWindowID) {
        let host = watchHost(for: self)
        host.pendingSettleWork.removeValue(forKey: tileID)?.cancel()
        host.lastDigestAt.removeValue(forKey: tileID)
        host.inFlightDigest.remove(tileID)
        host.engine.disarm(tileID: tileID)
        if let tile = tiles[tileID] { updateStateMark(tile) }
        if let badge = host.badges.removeValue(forKey: tileID) {
            guard !calm else {
                badge.removeFromSuperview()
                return
            }
            NSAnimationContext.runAnimationGroup({
                $0.duration = Tokens.time(0.12)
                $0.timingFunction = easeOut
                badge.animator().alphaValue = 0
            }) {
                badge.removeFromSuperview()
            }
        }
    }

    func isWatchingPage(_ tileID: CGWindowID) -> Bool {
        watchHost(for: self).engine.entry(for: tileID) != nil
    }

    func pageWatchMode(for tileID: CGWindowID) -> PageWatchMode? {
        watchHost(for: self).engine.entry(for: tileID)?.mode
    }

    var armedPageWatchCount: Int {
        watchHost(for: self).engine.armedCount
    }

    /// Evaluates one frame for `tile` if armed. O(1) instant return when no watches are armed.
    /// When `digest` is nil (live frame delivery), throttles to <= 4 Hz and reads `IOSurface` off-main so
    /// main-thread `CATransaction` never stalls on `IOSurfaceLock`.
    func evaluatePageWatchFrame(tile: Tile, digest: [UInt64]? = nil, at now: Double = CACurrentMediaTime()) {
        let host = watchHost(for: self)
        guard !host.engine.isEmpty, host.engine.entry(for: tile.id) != nil else { return }
        if tiles[tile.id] == nil || tile.closing || isConcealed(tile) || tile.paused == .concealed {
            clearPageWatch(for: tile.id)
            return
        }
        let resolved: [UInt64]
        if let digest {
            resolved = digest
        } else if let surface = tile.layer.contents as? IOSurface {
            let lastAt = host.lastDigestAt[tile.id] ?? -1
            guard now - lastAt >= 0.25, !host.inFlightDigest.contains(tile.id) else { return }
            scheduleOffMainPageWatchDigest(for: tile, surface: surface, at: now)
            return
        } else {
            return
        }
        let mode = host.engine.entry(for: tile.id)?.mode ?? .untilStill
        let event = host.engine.evaluate(tileID: tile.id, digest: resolved, at: now)
        if event != .none {
            firePageWatchAlert(tileID: tile.id, mode: mode, event: event)
            return
        }
        // Schedule one-shot cancellable settle check strictly when an armed `.untilStill` tile saw motion (no idle timer).
        if let entry = host.engine.entry(for: tile.id), entry.mode == .untilStill, entry.sawChange {
            host.pendingSettleWork.removeValue(forKey: tile.id)?.cancel()
            let wait = max(0.05, entry.stillDuration - (now - entry.lastChangeAt))
            let id = tile.id
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                watchHost(for: self).pendingSettleWork.removeValue(forKey: id)
                self.handlePageWatchTick()
            }
            host.pendingSettleWork[tile.id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        }
    }

    private func scheduleOffMainPageWatchDigest(for tile: Tile, surface: IOSurface, at now: Double) {
        let host = watchHost(for: self)
        let tileID = tile.id
        host.lastDigestAt[tileID] = now
        host.inFlightDigest.insert(tileID)
        pageWatchDigestQueue.async { [weak self] in
            let computed = PageWatchEngine.computeDigest64(from: surface)
            DispatchQueue.main.async {
                guard let self else { return }
                let h = watchHost(for: self)
                h.inFlightDigest.remove(tileID)
                guard let computed, let t = self.tiles[tileID], h.engine.entry(for: tileID) != nil else { return }
                self.evaluatePageWatchFrame(tile: t, digest: computed, at: CACurrentMediaTime())
            }
        }
    }

    /// Fires any armed `.untilStill` watches whose quiet window elapsed. O(1) instant return when unarmed.
    func handlePageWatchTick(at now: Double = CACurrentMediaTime()) {
        let host = watchHost(for: self)
        guard !host.engine.isEmpty else { return }
        // Auto-clear watches on closed or concealed tiles.
        for id in Array(host.engine.entries.keys) {
            if let t = tiles[id], !t.closing, !isConcealed(t), t.paused != .concealed { continue }
            clearPageWatch(for: id)
        }
        let fired = host.engine.tick(at: now)
        for item in fired {
            firePageWatchAlert(tileID: item.tileID, mode: item.mode, event: item.event)
        }
    }

    private func firePageWatchAlert(tileID: CGWindowID, mode: PageWatchMode, event: PageWatchEvent) {
        clearPageWatch(for: tileID)
        guard let tile = tiles[tileID], !tile.closing else { return }
        let name = title(tile, profile: false)
        let message = event == .settled ? "\"\(name)\" finished updating" : "\"\(name)\" changed"
        haptic(.land)
        showToast(message, action: "Jump \u{21A9}") { [weak self, weak tile] in
            guard let self, let tile, self.tiles[tile.id] === tile else { return }
            self.jump(to: tile)
            self.pulseAccentRing(on: tile)
        }
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// One-shot 320 ms uiEaseOut outward accent ring pulse when jumping from an alert (skipped in `calm`).
    private func pulseAccentRing(on tile: Tile) {
        guard !calm else { return }
        let ringLayer = CALayer()
        ringLayer.frame = tile.layer.bounds
        ringLayer.cornerRadius = Chrome.radius
        ringLayer.cornerCurve = .continuous
        ringLayer.borderWidth = 3.0 / max(0.25, cam.scale)
        ringLayer.borderColor = (Tokens.tileColour(named: "Blue") ?? Tokens.accent).cgColor
        ringLayer.opacity = 0
        ringLayer.zPosition = 5
        tile.layer.addSublayer(ringLayer)
        let dur = Tokens.time(0.32)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = dur
        fade.timingFunction = Tokens.uiEaseOut
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 1.0
        pulse.toValue = 1.015
        pulse.duration = dur
        pulse.timingFunction = Tokens.uiEaseOut
        CATransaction.begin()
        CATransaction.setCompletionBlock { ringLayer.removeFromSuperlayer() }
        ringLayer.add(fade, forKey: "watchPulse")
        ringLayer.add(pulse, forKey: "watchScale")
        CATransaction.commit()
    }

    /// Places or hides static armed Page Watch indicator strictly in the strip band ABOVE the tile (never inside the
    /// tile occluding webpage content), hiding cleanly when cramped against an upper tile or while strip hover actions
    /// occupy the right edge (`t.stateMark` always carries the strip eye cue).
    func syncPageWatchBadges() {
        let host = watchHost(for: self)
        let focusActive = full != nil || immersed
        let splitActive = splitPair != nil
        let pageFullActive = page != nil
        let solidMode = bg.isHidden
        let overlayBlocks = wipeCompareOverlay != nil || isCutoutCropActive

        func stripIndicatorFrame(for t: Tile, tileRect r: CGRect, badgeSize: CGSize) -> (show: Bool, origin: NSPoint) {
            let aboveClear = stripAboveClearance(for: t, scale: cam.scale)
            let roomAbove = aboveClear >= badgeSize.height + 6 && hovered !== t
            let baseShow = PageWatchEngine.shouldShowBadge(
                camScale: cam.scale,
                tileViewRect: r,
                canvasBounds: bounds,
                badgeSize: badgeSize,
                solidMode: solidMode,
                focusActive: focusActive,
                splitActive: splitActive,
                pageFullActive: pageFullActive,
                tileHidden: t.layer.isHidden,
                hiddenInStack: isHiddenCard(t),
                fanHidesTile: fan != nil && !fanned(t.id),
                concealed: false,
                closing: false,
                overlayBlocks: overlayBlocks,
                nearFocusedTile: cam.near(tileView(t)))
            let origin = NSPoint(
                x: (r.maxX - badgeSize.width).rounded(),
                y: (r.maxY + 4).rounded())
            return (baseShow && roomAbove, origin)
        }

        for (id, badge) in Array(host.badges) {
            guard host.engine.entry(for: id) != nil, let t = tiles[id], !t.closing, !isConcealed(t),
                t.paused != .concealed
            else {
                badge.removeFromSuperview()
                host.badges.removeValue(forKey: id)
                continue
            }
            let r = cam.toView(t.layer.frame)
            let placed = stripIndicatorFrame(for: t, tileRect: r, badgeSize: badge.frame.size)
            badge.isHidden = !placed.show
            if placed.show { badge.setFrameOrigin(placed.origin) }
        }
        for id in host.engine.entries.keys where host.badges[id] == nil {
            guard let t = tiles[id], !t.closing, !isConcealed(t), t.paused != .concealed else {
                clearPageWatch(for: id)
                continue
            }
            let badge = PageWatchBadge(tileID: id)
            badge.onTap = { [weak self] in
                self?.clearPageWatch(for: id)
                self?.showToast("Stopped watching")
            }
            addSubview(badge)
            host.badges[id] = badge
            let r = cam.toView(t.layer.frame)
            let placed = stripIndicatorFrame(for: t, tileRect: r, badgeSize: badge.frame.size)
            badge.isHidden = !placed.show
            badge.setFrameOrigin(placed.origin)
            if placed.show, !calm, let l = badge.layer {
                let pop = Tokens.spring("transform.scale", Tokens.badgePop)
                pop.fromValue = 0.92
                pop.toValue = 1.0
                l.add(pop, forKey: "pop")
            }
        }
    }

    func restylePageWatchBadges(_ theme: Theme) {
        for badge in watchHost(for: self).badges.values { badge.restyle(theme) }
    }

    func pageWatchBadge(for tileID: CGWindowID) -> PageWatchBadge? {
        watchHost(for: self).badges[tileID]
    }

    func hitPageWatchBadge(at p: NSPoint) -> Bool {
        guard !bg.isHidden, !immersed, full == nil, splitPair == nil, page == nil,
            wipeCompareOverlay == nil, !isCutoutCropActive
        else { return false }
        let badges = watchHost(for: self).badges
        guard !badges.isEmpty else { return false }
        for badge in badges.values where !badge.isHidden && badge.alphaValue > 0.01 && badge.frame.contains(p) {
            return true
        }
        return false
    }
}
