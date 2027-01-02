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
    var viewportSize: CGSize = .zero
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
            var next = newValue
            if var s = next, s.viewportSize == .zero, !bounds.isEmpty {
                s.viewportSize = bounds.size
                next = s
            }
            guard host.activeWorkingScope != next else { return }
            host.activeWorkingScope = next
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
            // Count visible (non-buried-stack) windows so both halves of a Split pair count as 2, matching PickBar
            // and the Zone count badge.
            let visibleCount = live.compactMap { tiles[$0] }.filter { !isHiddenCard($0) }.count
            let displayCount = visibleCount > 0 ? visibleCount : live.count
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

    /// Computes the camera that frames `scope.worldRect` in the current viewport, preserving a Fill scope's
    /// 1.0 target scale instead of clamping it down to `allView`'s overview cap.
    func fittedScopeCamera(for scope: WorkingScope) -> Camera {
        let fit = allView(scope.worldRect)
        guard scope.camera.scale >= 0.99 else { return adaptCamera(fit) }
        let clear = clearRoom(Tokens.fillGap)
        let fillScale = min(
            1, clear.width / max(scope.worldRect.width, 1), clear.height / max(scope.worldRect.height, 1))
        var c = cam
        c.scale = max(fit.scale, fillScale)
        c.look(at: CGPoint(x: scope.worldRect.midX, y: scope.worldRect.midY), in: bounds.size)
        c.offset.y += clear.midY - bounds.height / 2
        c.pin(scope.worldRect)
        return adaptCamera(c)
    }

    /// Returns `activeWorkingScope.camera` adapted to the current viewport bounds (re-fitting `worldRect` on display resize).
    func adaptedWorkingScopeCamera() -> Camera? {
        pruneWorkingScope()
        guard let scope = activeWorkingScope else { return nil }
        if scope.viewportSize != .zero, !bounds.isEmpty,
            abs(scope.viewportSize.width - bounds.width) > 2 || abs(scope.viewportSize.height - bounds.height) > 2
        {
            return fittedScopeCamera(for: scope)
        }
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
            if let l = chip.layer {
                let s = CABasicAnimation(keyPath: "transform")
                s.fromValue = NSValue(caTransform3D: l.transform)
                var to = CATransform3DMakeTranslation(0, -3, 0)
                to = CATransform3DScale(to, 0.97, 0.97, 1)
                s.toValue = NSValue(caTransform3D: to)
                s.duration = Tokens.time(0.12)
                s.timingFunction = Tokens.uiEaseOut
                l.add(s, forKey: "scopeOut")
            }
            sink(chip, Tokens.time(0.12), to: 0)
        } else {
            chip.removeFromSuperview()
        }
    }

    /// Single source of truth for hiding ALL Overview-only chrome (`map`, `clockView`, `workingScopeChipView`,
    /// `zoneActionBarView`, `pickBar`, `filterLensBar`) across Focus, Near-Full, Fullscreen, Split, PageFull,
    /// Zen (exempt when `includeZen == false` so the Filter Lens bar stays usable in Zen), and any single-tile zoom
    /// whose visible intersection covers a major share of the viewport.
    func isFocusedOrSingleTileView(camera c: Camera? = nil, includeZen: Bool = true) -> Bool {
        if immersed || full != nil || splitPair != nil || page != nil || (includeZen && zenMode) || centred != nil
            || inside != nil
        {
            return true
        }
        let camNow = c ?? fly?.to ?? cam
        for t in tiles.values where !t.closing && !isHiddenCard(t) {
            if camNow.near(tileView(t)) { return true }
            let r = camNow.toView(t.layer.frame)
            if !bounds.isEmpty, r.width >= bounds.width * 0.72, r.height >= bounds.height * 0.72 {
                let vis = r.intersection(bounds)
                if !vis.isNull, vis.width >= bounds.width * 0.50, vis.height >= bounds.height * 0.50 {
                    return true
                }
            }
        }
        return false
    }

    /// Quiet 26 pt bottom-center glass breadcrumb chip ("4 windows · All ↗" / "Zone 1 · All ↗").
    /// Automatically yields whenever PickBar, Zone Action Bar, Focus, Near-Full, Split, Fan, Zen, or Page Full is
    /// active so zero canvas indicators ever float over page content or collide with another bar.
    func layoutWorkingScopeChip() {
        defer {
            layoutToastAndCoach()
            playBar?.place()
        }
        let host = workingScopeHost(for: self)
        let singleFocused = fan != nil || isFocusedOrSingleTileView()
        guard let scope = host.activeWorkingScope,
            !singleFocused, pickBar == nil, host.zoneActionBar == nil, !bounds.isEmpty
        else {
            dismissWorkingScopeChip(animated: !singleFocused)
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
        panel.wantsLayer = true
        panel.layer?.zPosition = 6
        panel.layer?.borderWidth = highContrast ? 1 : Tokens.hairline
        panel.layer?.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.16).cgColor
        panel.layer?.cornerRadius = chipH / 2
        panel.layer?.cornerCurve = .continuous
        panel.setAccessibilityElement(false)
        addSubview(panel)
        if !calm {
            panel.alphaValue = 0
            if let l = panel.layer {
                let s = CABasicAnimation(keyPath: "transform")
                var from = CATransform3DMakeTranslation(0, -4, 0)
                from = CATransform3DScale(from, 0.97, 0.97, 1)
                s.fromValue = NSValue(caTransform3D: from)
                s.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                s.duration = Tokens.time(0.14)
                s.timingFunction = Tokens.uiEaseOut
                l.add(s, forKey: "scopeIn")
            }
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
