// WorkingScope: Retained Working View (Decision F), Zone selection & hover state (Decision G),
// PickBar control pool (Pillar 1 #6), and Micro hover tag swap tracking. Stored in a per-CanvasView
// weak-key map so CanvasView.swift remains untouched.
import AppKit

/// Persistent subset or Zone working frame activated by Fill Screen (`fillScreen` on a subset, or `fillZone`).
struct WorkingScope: Equatable {
    enum Kind: Equatable {
        case selection(Set<CGWindowID>)
        case zone(String)
    }

    var kind: Kind
    var camera: Camera
    var worldRect: CGRect
    var label: String
}

/// Reusable single-capsule PickBar pool eliminating per-tile NSGlassEffectView & Press allocations during marquee select.
final class PickBarPool {
    var panel: NSView?
    var content: NSView?
    var label: NSTextField?
    var leftDivider: NSBox?
    var rightDivider: NSBox?
    var buttons: [Press] = []
    var doneButton: Press?
    var themeKey = ""
    var lastSig = ""
    var iconCache: [String: NSImage] = [:]
}

final class WorkingScopeHost {
    var activeWorkingScope: WorkingScope?
    var scopeChip: NSView?
    var scopeChipBtn: Press?
    var scopeChipText = ""
    var scopeChipThemeKey = ""

    var selectedZoneID: String?
    var hoveredZoneID: String?
    var zoneActionBar: NSView?
    var zoneActionBarSig = ""

    var lastFloatingPillTileID: CGWindowID?
    var lastFloatingPillLeftAt: Double = 0

    let pickPool = PickBarPool()
}

private let workingScopeHosts = NSMapTable<CanvasView, WorkingScopeHost>.weakToStrongObjects()

func workingScopeHost(for canvas: CanvasView) -> WorkingScopeHost {
    if let h = workingScopeHosts.object(forKey: canvas) { return h }
    let h = WorkingScopeHost()
    workingScopeHosts.setObject(h, forKey: canvas)
    return h
}

extension CanvasView {
    /// Active Retained Working View scope (subset Fill Screen or Zone Fill Screen).
    var activeWorkingScope: WorkingScope? {
        get { workingScopeHost(for: self).activeWorkingScope }
        set {
            let host = workingScopeHost(for: self)
            guard host.activeWorkingScope != newValue else { return }
            host.activeWorkingScope = newValue
            layoutWorkingScopeChip()
        }
    }

    var workingScopeChipView: NSView? { workingScopeHost(for: self).scopeChip }
    var zoneActionBarView: NSView? { workingScopeHost(for: self).zoneActionBar }

    var hoveredZoneID: String? {
        get { workingScopeHost(for: self).hoveredZoneID }
        set { workingScopeHost(for: self).hoveredZoneID = newValue }
    }

    /// Currently selected Zone (mutually exclusive with `chosen` / PickBar so bottom bars never stack).
    var selectedZoneID: String? {
        get { workingScopeHost(for: self).selectedZoneID }
        set {
            let host = workingScopeHost(for: self)
            let valid = newValue.flatMap { zoneStore.zone(id: $0) != nil ? $0 : nil }
            guard host.selectedZoneID != valid else { return }
            host.selectedZoneID = valid
            if valid != nil, !chosen.isEmpty {
                choose([])
            }
            layoutZoneActionBar()
            layoutZones()
            layoutWorkingScopeChip()
            layoutPlay()
        }
    }

    /// Live member tile IDs for `scope`.
    func scopeMemberIDs(for scope: WorkingScope) -> Set<CGWindowID> {
        switch scope.kind {
        case .selection(let ids):
            return Set(ids.filter { tiles[$0].map { $0.window != nil && !$0.closing } ?? false })
        case .zone(let zoneID):
            guard zoneStore.zone(id: zoneID) != nil else { return [] }
            return Set(tilesInZone(zoneID).filter { $0.window != nil && !$0.closing }.map(\.id))
        }
    }

    /// True when `id` belongs to the active Working Scope.
    func workingScopeContains(_ id: CGWindowID) -> Bool {
        guard let scope = activeWorkingScope else { return false }
        return scopeMemberIDs(for: scope).contains(id)
    }

    /// Prunes closed tiles or deleted zones from `activeWorkingScope` and refreshes dynamic Zone names.
    func pruneWorkingScope() {
        let host = workingScopeHost(for: self)
        guard var scope = host.activeWorkingScope else { return }
        switch scope.kind {
        case .selection(let ids):
            let live = Set(ids.filter { tiles[$0].map { $0.window != nil && !$0.closing } ?? false })
            if live.count < 2 {
                clearWorkingScope(animated: true)
                return
            }
            let leaderCount = live.compactMap { tiles[$0] }.filter { !isUnder($0) }.count
            let displayCount = leaderCount > 0 ? leaderCount : live.count
            let newLabel = "\(displayCount) \(displayCount == 1 ? "window" : "windows")"
            if live != ids || scope.label != newLabel {
                scope.kind = .selection(live)
                scope.label = newLabel
                host.activeWorkingScope = scope
                layoutWorkingScopeChip()
            }
        case .zone(let zoneID):
            guard let zone = zoneStore.zone(id: zoneID) else {
                clearWorkingScope(animated: true)
                return
            }
            let live = tilesInZone(zoneID).filter { $0.window != nil && !$0.closing }
            if live.isEmpty {
                clearWorkingScope(animated: true)
                return
            }
            if scope.label != zone.name {
                scope.label = zone.name
                host.activeWorkingScope = scope
                layoutWorkingScopeChip()
            }
        }
    }

    /// Returns `activeWorkingScope.camera` adapted to the current viewport bounds.
    func adaptedWorkingScopeCamera() -> Camera? {
        pruneWorkingScope()
        guard let scope = activeWorkingScope else { return nil }
        return adaptCamera(scope.camera)
    }

    /// Clears `activeWorkingScope` and dismisses its breadcrumb chip.
    func clearWorkingScope(animated: Bool = true) {
        let host = workingScopeHost(for: self)
        guard host.activeWorkingScope != nil || host.scopeChip != nil else { return }
        host.activeWorkingScope = nil
        dismissWorkingScopeChip(animated: animated)
    }

    /// Steps cleanly out of `activeWorkingScope` to the full canvas (`All Windows`).
    func exitWorkingScopeToAllWindows() {
        guard free(.view) else { return }
        clearWorkingScope(animated: true)
        lookout = nil
        haptic(.change)
        if let target = allView() ?? allWindows() {
            glide(to: target)
        }
    }

    /// Releases `activeWorkingScope` naturally when the user pinches/zooms out past 0.80x scope scale
    /// or pans more than 65% of the viewport away from the scope's world rectangle.
    func checkWorkingScopeRelease(for nextCam: Camera) {
        guard let scope = activeWorkingScope, !bounds.isEmpty else { return }
        if nextCam.scale < scope.camera.scale * 0.80 {
            clearWorkingScope(animated: true)
            return
        }
        let viewRect = nextCam.toView(scope.worldRect)
        let dx = max(0, max(bounds.minX - viewRect.maxX, viewRect.minX - bounds.maxX))
        let dy = max(0, max(bounds.minY - viewRect.maxY, viewRect.minY - bounds.maxY))
        if dx > bounds.width * 0.65 || dy > bounds.height * 0.65 {
            clearWorkingScope(animated: true)
        }
    }

    /// Returns true if `p` lies over the Working Scope breadcrumb chip or the curated Zone Action Bar.
    func hitWorkingScopeOrZoneBar(at p: CGPoint) -> Bool {
        let host = workingScopeHost(for: self)
        for v in [host.scopeChip, host.zoneActionBar] {
            if let v, !v.isHidden, v.alphaValue > 0.01, v.frame.contains(p) { return true }
        }
        return false
    }

    private func dismissWorkingScopeChip(animated: Bool) {
        let host = workingScopeHost(for: self)
        guard let chip = host.scopeChip else { return }
        host.scopeChip = nil
        host.scopeChipBtn = nil
        host.scopeChipText = ""
        if animated, !calm {
            sink(chip, Tokens.time(0.12), to: 0)
        } else {
            chip.removeFromSuperview()
        }
    }

    /// Quiet 26 pt bottom-center glass breadcrumb chip ("4 windows · All ↗" / "Zone 1 · All ↗").
    /// Automatically yields whenever PickBar, Zone Action Bar, Focus, Split, Fan, Zen, or Page Full is active
    /// so it never collides with any other bar.
    func layoutWorkingScopeChip() {
        defer {
            layoutToastAndCoach()
            playBar?.place()
        }
        let host = workingScopeHost(for: self)
        guard let scope = host.activeWorkingScope,
            !immersed, full == nil, splitPair == nil, fan == nil, page == nil, !zenMode,
            pickBar == nil, host.zoneActionBar == nil, !bounds.isEmpty
        else {
            dismissWorkingScopeChip(animated: true)
            return
        }
        let text = "\(scope.label) \u{00B7} All \u{2197}"
        let th = Settings.shared.theme
        let themeKey = "\(th.name)-\(th.light)-\(solidMaterials)-\(highContrast)"
        let font = Tokens.font((11.5, .medium, 0))
        let textW = (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let chipW = max(96, textW + 24)
        let chipH: CGFloat = 26
        let left: CGFloat =
            Settings.shared.string(.toolbarPlace) == "Left" ? (toolbar?.frame.maxX ?? Shelf.edge) : Shelf.edge
        let right = bounds.maxX - Shelf.edge - rightDockClearance() - (playBar == nil ? 0 : PlayBar.least + Shelf.gap)
        let cx = max(min(((bounds.width - chipW) / 2).rounded(), right - 8 - chipW), left + 8)
        let cy: CGFloat = 16

        if let chip = host.scopeChip, let btn = host.scopeChipBtn, host.scopeChipThemeKey == themeKey {
            if host.scopeChipText != text {
                host.scopeChipText = text
                btn.title = text
                btn.setAccessibilityLabel("Working view: \(scope.label). Click to show all windows.")
            }
            chip.frame = NSRect(x: cx, y: cy, width: chipW, height: chipH)
            btn.frame = NSRect(x: 0, y: 0, width: chipW, height: chipH)
            if #available(macOS 26.0, *), let g = chip as? NSGlassEffectView {
                g.contentView?.frame = chip.bounds
            } else {
                chip.subviews.first?.frame = chip.bounds
            }
            return
        }

        host.scopeChip?.removeFromSuperview()
        let (panel, content) = glass(NSSize(width: chipW, height: chipH), radius: chipH / 2)
        let btn = Press(title: text) { [weak self] in
            self?.exitWorkingScopeToAllWindows()
        }
        btn.frame = NSRect(x: 0, y: 0, width: chipW, height: chipH)
        btn.isBordered = false
        btn.font = font
        btn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        btn.hoverInk = ink
        btn.press = true
        btn.wantsLayer = true
        btn.toolTip = "Show all windows"
        btn.setAccessibilityLabel("Working view: \(scope.label). Click to show all windows.")
        content.addSubview(btn)

        panel.frame = NSRect(x: cx, y: cy, width: chipW, height: chipH)
        panel.autoresizingMask = [.minXMargin, .maxXMargin]
        panel.layer?.zPosition = 6
        panel.setAccessibilityElement(false)
        addSubview(panel)
        if !calm {
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup {
                $0.duration = Tokens.time(0.14)
                $0.timingFunction = Tokens.uiEaseOut
                panel.animator().alphaValue = 1
            }
        }
        host.scopeChip = panel
        host.scopeChipBtn = btn
        host.scopeChipText = text
        host.scopeChipThemeKey = themeKey
    }

    /// Returns whether entering a floating hover pill on `tileID` should skip entrance animation
    /// (instant-swap when sweeping directly from another floating hover pill within 350 ms).
    func shouldInstantSwapFloatingPill(for tileID: CGWindowID, now: Double = CACurrentMediaTime()) -> Bool {
        let host = workingScopeHost(for: self)
        let instant =
            host.lastFloatingPillTileID != nil
            && host.lastFloatingPillTileID != tileID
            && (now - host.lastFloatingPillLeftAt) <= 0.35
        host.lastFloatingPillTileID = tileID
        return instant
    }

    func noteFloatingPillLeft(tileID: CGWindowID, now: Double = CACurrentMediaTime()) {
        let host = workingScopeHost(for: self)
        host.lastFloatingPillTileID = tileID
        host.lastFloatingPillLeftAt = now
    }
}
