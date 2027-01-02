// CanvasView tiles: add, names, rename, close, arrange, places.
import AppKit
import ScreenCaptureKit

extension CanvasView {
    /// Tracks last rejected IOSurface (id, seed) during `t.sizing != nil` so unchanged frames skip `IOSurfaceLock`.
    private static var lastProbedSurface: [CGWindowID: (id: IOSurfaceID, seed: UInt32)] = [:]

    struct StripCaptureVisibility: Equatable {
        let shot: Bool
        let rec: Bool
        let badge: Bool
    }
    /// Decides when the tile header strip shows inline screenshot/record shortcuts and the live recording badge.
    /// Keeps Overview strips uncluttered unless a tile is actively recording, and ensures `recBadge` never overlaps
    /// left-side chrome (`keyCap`, `stateMark`, icon) on narrow tiles.
    static func stripCaptureVisibility(
        focusedMode: Bool,
        recordingThisTile: Bool,
        concealed: Bool,
        waking: Bool,
        placeholder: Bool,
        stripWidth: CGFloat,
        half: Bool,
        leftUsed: CGFloat = 0,
        badgeWidth: CGFloat = 56
    ) -> StripCaptureVisibility {
        guard !concealed, !waking, !placeholder else {
            return StripCaptureVisibility(shot: false, rec: false, badge: false)
        }
        if recordingThisTile {
            let showClose = stripWidth >= 60
            let showMore = stripWidth >= 180
            let showFocus = stripWidth >= 220 && !half
            let showHide = stripWidth >= (half ? 220 : 260)
            let baseW: CGFloat =
                (showClose ? 30 : 8) + (showMore ? 22 : 0) + (showFocus ? 22 : 0) + (showHide ? 22 : 0)
            let badgeFits = leftUsed > 0 ? stripWidth >= leftUsed + baseW + badgeWidth + 12 : stripWidth >= 110
            return StripCaptureVisibility(
                shot: focusedMode && stripWidth >= (half ? 290 : 340),
                rec: false,
                badge: badgeFits)
        }
        let show = focusedMode && stripWidth >= (half ? 250 : 290)
        return StripCaptureVisibility(shot: show, rec: show, badge: false)
    }

    /// Pure progressive strip LOD decision shared across resting layout, hover/focus reveal, and tests.
    /// 4-Tier Ring-First Chrome: at cramped/micro rest, active accent ring ONLY (zero resting dark floating slabs).
    /// Hover reveals a smart-placed compact pill (`above` if clear, else inset top-left inside the tile).
    static func shouldShowStrip(
        width W: CGFloat, height H: CGFloat, aboveClearance: CGFloat,
        hovered: Bool, focused: Bool, closing: Bool, draggedHidden: Bool
    ) -> (show: Bool, floatingPill: Bool) {
        if closing || draggedHidden { return (false, false) }
        let cramped = W < 110 || H < 64 || aboveClearance < 30
        if hovered { return (true, cramped) }
        _ = focused
        return (!cramped, false)
    }

    private func cachedRightGap(for t: Tile, scale s: CGFloat, moving: Bool) -> CGFloat {
        let entry = stripGapEntry(for: self)
        if !moving {
            let worldGap = computeRightNeighborWorldGap(for: t)
            if entry.right.count > tiles.count + 16 {
                entry.right = entry.right.filter { tiles[$0.key] != nil }
            }
            entry.right[t.id] = worldGap
            return worldGap.isFinite ? worldGap * s : .infinity
        }
        let cached = entry.right[t.id] ?? .infinity
        return cached.isFinite ? cached * s : .infinity
    }

    private func computeRightNeighborWorldGap(for t: Tile) -> CGFloat {
        let f = t.layer.frame
        var best: CGFloat = .infinity
        for u in tiles.values where u !== t && u.window != nil && !u.closing {
            if u.layer.isHidden || u.layer.opacity < 0.05 || isHiddenCard(u) { continue }
            if fan != nil, !fanned(u.id) { continue }
            let o = u.layer.frame
            guard min(f.maxY + 32, o.maxY + 32) - max(f.minY, o.minY) > 4 else { continue }
            if o.minX >= f.maxX - 6 {
                best = min(best, max(0, o.minX - f.maxX))
            }
        }
        return best
    }

    private func cachedNeighborGap(for t: Tile, above: Bool, scale s: CGFloat, moving: Bool) -> CGFloat {
        let entry = stripGapEntry(for: self)
        if !moving {
            let worldGap = computeNeighborWorldGap(for: t, above: above)
            if above {
                if entry.above.count > tiles.count + 16 {
                    entry.above = entry.above.filter { tiles[$0.key] != nil }
                    entry.pillStyleKey = entry.pillStyleKey.filter { tiles[$0.key] != nil }
                }
                entry.above[t.id] = worldGap
            } else {
                if entry.below.count > tiles.count + 16 {
                    entry.below = entry.below.filter { tiles[$0.key] != nil }
                }
                entry.below[t.id] = worldGap
            }
            return worldGap.isFinite ? worldGap * s : .infinity
        }
        let cached = (above ? entry.above[t.id] : entry.below[t.id]) ?? .infinity
        return cached.isFinite ? cached * s : .infinity
    }

    private func computeNeighborWorldGap(for t: Tile, above: Bool) -> CGFloat {
        let f = above ? t.layer.frame : block(t)
        let myPile = pile(t)
        var best: CGFloat = .infinity
        for u in tiles.values where u !== t && u.window != nil && !u.closing {
            if u.layer.isHidden || u.layer.opacity < 0.05 || isHiddenCard(u) { continue }
            if let myPile, myPile.contains(where: { $0 === u }) { continue }
            if fan != nil, !fanned(u.id) { continue }
            let o = u.layer.frame
            guard min(f.maxX, o.maxX) - max(f.minX, o.minX) > 4 else { continue }
            if above {
                if o.minY >= f.maxY - 6 {
                    best = min(best, max(0, o.minY - f.maxY))
                }
            } else {
                if o.maxY <= f.minY + 6 {
                    best = min(best, max(0, f.minY - o.maxY))
                }
            }
        }
        return best
    }

    func stripAboveClearance(for t: Tile, scale s: CGFloat) -> CGFloat {
        let gap = computeNeighborWorldGap(for: t, above: true)
        return gap.isFinite ? gap * s : .infinity
    }

    func stripBelowClearance(for t: Tile, scale s: CGFloat) -> CGFloat {
        let gap = computeNeighborWorldGap(for: t, above: false)
        return gap.isFinite ? gap * s : .infinity
    }

    /// Pure horizontal truncation limit for a tile label sharing the top strip lane with a centered Command Pill or
    /// top-center grabber: clamps the label's right edge `gap` pt (12 pt) before the chrome's left edge so tile names
    /// cleanly truncate with `…` instead of touching or running behind the bar.
    static func labelMaxWidthBeforeTopChrome(
        stripViewRect: CGRect, labelStartViewX: CGFloat, chromeFrames: [CGRect], gap: CGFloat = 12
    ) -> CGFloat? {
        var cap: CGFloat?
        for chrome in chromeFrames where !chrome.isEmpty {
            let sharesTopLane = stripViewRect.maxY > chrome.minY - 10 && stripViewRect.minY < chrome.maxY + 6
            guard sharesTopLane, labelStartViewX < chrome.minX else { continue }
            let limit = max(0, chrome.minX - gap - labelStartViewX)
            cap = cap.map { min($0, limit) } ?? limit
        }
        return cap
    }

    /// Active visible top-center chrome frames (revealed Command Pill / Zen Pill and/or top-center grabber) that
    /// tile labels in the top strip lane must truncate cleanly before.
    private func activeTopCenterChromeFrames() -> [CGRect] {
        guard HotSettings.shared.toolbarPlace != "Left", !immersed, splitPair == nil else { return [] }
        var frames: [CGRect] = []
        if let bar = zenMode ? zenPill : toolbar, !bar.isHidden, barsNear || bar.alphaValue > 0.05 {
            frames.append(bar.frame)
        }
        if let g = focusGrabber, !g.isHidden, g.interactive || g.alphaValue > 0.05 {
            // Clamp against the visible 48 pt pill inside the 96 pt hit zone so truncation leaves clean breathing room.
            let pillW = FocusGrabberView.pillSize.width
            let pillRect = CGRect(
                x: (g.frame.midX - pillW / 2).rounded(), y: g.frame.minY, width: pillW, height: g.frame.height)
            frames.append(pillRect)
        }
        return frames
    }

    /// Refreshes label truncation on visible tiles when top-center bar/grabber visibility or position changes.
    func relayoutVisibleTileLabels() {
        guard !tiles.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in tiles.values where t.window != nil && !t.closing && !isHiddenCard(t) && !t.layer.isHidden {
            layoutLabel(t)
        }
        CATransaction.commit()
    }

    /// The strip above a tile (TileChrome.swift): a constant 28 points on the screen at any zoom, one layer
    /// group moved and scaled whole. `moving` is true on every frame the view moves. Redrawing the text at each
    /// change of the name's width cost ticks of 15 to 23 ms, so mid-motion the clip (the label's superlayer)
    /// cuts the name; the exact width comes at rest.
    func layoutLabel(_ t: Tile, moving: Bool = false) {
        if t.card != .zero { return layoutCard(t) }  // a window you moved out (MoveOut.swift)
        let f = t.layer.frame
        let s = cam.scale
        // the strip's width/height on the screen. Bounds, not frame: a lifted tile's 1.5% must not redraw its name
        let W = t.layer.bounds.width * s
        let H = t.layer.bounds.height * s
        let half = split(of: t) != nil
        let aboveClear = cachedNeighborGap(for: t, above: true, scale: s, moving: moving)
        let suppressForQuickPeek = quickPeekOverlay?.tileID == t.id
        let lod = Self.shouldShowStrip(
            width: W, height: H, aboveClearance: aboveClear,
            hovered: hovered === t && !suppressForQuickPeek, focused: focus === t,
            closing: t.closing, draggedHidden: drag?.hid.contains(t.id) == true || suppressForQuickPeek)
        let show: Float = lod.show ? 1 : 0
        // Mid-motion fast path: when the strip is invisible, hide it and skip all 8 child sublayer writes.
        if moving, show == 0 {
            if t.strip.opacity != 0 {
                t.strip.opacity = 0
                if drag == nil, !t.closing {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = 1
                    a.duration = Tokens.calmFade
                    a.timingFunction = easeOut
                    t.strip.add(a, forKey: "lod")
                }
            }
            t.stripDirty = true
            hasDirtyStrips = true
            return
        }
        t.stripDirty = false
        // At rest: rebuild the left group if the priority state icon, browser icon, or profile mark changed.
        let wantState = shouldShowStateMark(t, stripWidth: W)
        let wantIcon = shouldShowBrowserIcon(t, stripWidth: W)
        let wantMono = shouldShowMono(t, stripWidth: W)
        if !moving,
            t.stripIconsDirty
                || t.stateMark.isHidden != !wantState || (wantState && t.stateMark.position.x < 0)
                || t.browserMark.isHidden != !wantIcon
                || t.mono.isHidden != !wantMono
        {
            layoutStrip(t)
            return
        }
        // Mid-motion: hide left icons as soon as the strip narrows past their thresholds (zero text layout) so
        // `t.closer` never slides over them during zoom-out; `stripIconsDirty` triggers exact relayout at rest.
        if moving {
            if !wantState, !t.stateMark.isHidden {
                t.stateMark.removeAnimation(forKey: "blend")
                t.stateMark.isHidden = true
                t.stripIconsDirty = true
            }
            if !wantIcon, !t.browserMark.isHidden {
                t.browserMark.removeAnimation(forKey: "blend")
                t.browserMark.isHidden = true
                t.stripIconsDirty = true
            }
            if !wantMono, !t.mono.isHidden {
                t.mono.removeAnimation(forKey: "blend")
                t.mono.isHidden = true
                t.stripIconsDirty = true
            }
        }
        // Smart-placed hover pill: place above when >= 30 pt clearance exists, else inset +4 pt inside tile top
        // edge so hover pills NEVER overlap an upper tile or Zone header. Elevate zPosition while hovered so a
        // hovered strip/pill can NEVER render behind any sibling or upper tile's layer or focus ring.
        let insetPill = lod.floatingPill && aboveClear < 30
        let wantStripZ: CGFloat = hovered === t ? 5 : 0
        if t.strip.zPosition != wantStripZ { t.strip.zPosition = wantStripZ }
        let pillH: CGFloat = lod.floatingPill ? (W < 110 ? 22 : 24) : CanvasView.header
        let stripX = insetPill ? (f.minX + 4 / s) : f.minX
        let stripY = insetPill ? (f.maxY - (pillH + 4) / s) : f.maxY
        t.strip.position = CGPoint(x: stripX, y: stripY)
        t.strip.setAffineTransform(CGAffineTransform(scaleX: 1 / s, y: 1 / s))
        // Its colour's edge (2 points on the screen) or the theme's hairline (1). While moving, set only
        // when 10% off; exact at rest (updateLOD's pass). A border width is a redraw.
        if t.layer.borderColor != nil, !moving || abs(t.layer.borderWidth * s / t.edgeWidth - 1) > 0.1 {
            t.layer.borderWidth = t.edgeWidth / s
        }
        let showClose = W >= 140
        let showMore = W >= 180
        let showFocus = W >= 220 && !half
        let showHide = W >= (half ? 220 : 260)
        let showBack = showFocus && (centred === t || fills(t)) && splitPair == nil
        let recordingThis = activeVideoRecorder?.tileID == t.id
        let fullBadgeW = max(56, t.recBadgeText.bounds.width > 0 ? t.recBadgeText.bounds.width + 21 : 56)
        let capVis = Self.stripCaptureVisibility(
            focusedMode: hidesFocusChrome(t),
            recordingThisTile: recordingThis,
            concealed: isConcealed(t),
            waking: isWaking(t),
            placeholder: t.id == 0,
            stripWidth: W,
            half: half,
            leftUsed: t.label.position.x,
            badgeWidth: fullBadgeW)
        let baseActionsW: CGFloat =
            (showClose ? 30 : 8) + (showMore ? 22 : 0) + (showFocus ? 22 : 0) + (showHide ? 22 : 0)
            + (showBack ? 22 : 0)
        let compactDot =
            recordingThis && !capVis.badge && !isConcealed(t) && !isWaking(t) && t.id != 0
            && W >= t.label.position.x + baseActionsW + 18 + 8
        let showRecBadge = capVis.badge || compactDot
        let badgeW: CGFloat = capVis.badge ? fullBadgeW : 18
        let capGap: CGFloat = (showRecBadge || capVis.rec || capVis.shot) ? 4 : 0
        let capW: CGFloat =
            capGap
            + (showRecBadge ? badgeW : (capVis.rec ? 22 : 0))
            + (capVis.shot ? 22 : 0)
        let actionsShown = hovered === t
        let reclaimHiddenActions = !actionsShown && (W < 110 || lod.floatingPill)
        let reservedBaseActionsW: CGFloat = reclaimHiddenActions ? 4 : baseActionsW
        let reservedCapW: CGFloat =
            reclaimHiddenActions ? (showRecBadge ? (capGap + badgeW) : 0) : capW
        let reservedActionsW = reservedBaseActionsW + reservedCapW
        let hasStackBadge =
            t.badge != nil && fan == nil && !half && page?.id != t.id
            && (pile(t).map { $0.first === t && $0.count > 1 } ?? false)
        let bw = t.badge?.bounds.width ?? 0
        let rightEdge = W - reservedActionsW - 4
        let showBadge = hasStackBadge && W >= 140 && bw > 0 && rightEdge - bw >= t.label.position.x + 4
        if let badge = t.badge, hasStackBadge { badge.blend(hidden: !showBadge) }
        let b: CGFloat = showBadge ? bw + 6 : 0
        let room = reservedActionsW + b  // a pile's badge sits left of the actions (Stacks.swift)
        let stripViewX = cam.offset.x + stripX * s
        let stripViewY = cam.offset.y + stripY * s
        let stripViewRect = CGRect(x: stripViewX, y: stripViewY, width: W, height: pillH)
        let topChromeFrames = activeTopCenterChromeFrames()
        let topChromeCap =
            topChromeFrames.isEmpty
            ? nil
            : Self.labelMaxWidthBeforeTopChrome(
                stripViewRect: stripViewRect, labelStartViewX: stripViewX + t.label.position.x,
                chromeFrames: topChromeFrames)
        let badgeChromeReserve: CGFloat = showBadge ? bw + 8 : 0
        let labelTopChromeCap = topChromeCap.map { max(0, $0 - badgeChromeReserve) }
        let baseAvailW = max(W - t.label.position.x - room - 4, 0)
        let availW = labelTopChromeCap.map { min(baseAvailW, $0) } ?? baseAvailW
        // Hide title on micro (< 60 pt) pills and narrow frameless strips so bare ellipsis stubs never render;
        // colliding/cramped floating pills (>= 60 pt) carry a legible title tightly clamped clear of neighbors.
        let showLabel =
            lod.floatingPill
            ? (W >= 60 && t.titleW > 0)
            : availW >= (W < 140 ? 52 : 44)
        let actionsRoom: CGFloat = (actionsShown && showClose) || showRecBadge ? reservedActionsW : 0
        let badgeRoom: CGFloat = showBadge ? b : 0
        let pillW: CGFloat
        if lod.floatingPill {
            let rightClear = cachedRightGap(for: t, scale: s, moving: moving)
            let rawNeighborCap = rightClear.isFinite ? max(W, W + max(0, rightClear - 6)) : .infinity
            let neighborCap = insetPill && rawNeighborCap.isFinite ? max(30, rawNeighborCap - 4) : rawNeighborCap
            let maxExpandTitleW = max(availW, 110)
            let wantLabelW = showLabel ? min(t.titleW, min(180, maxExpandTitleW)) : 0
            if !showLabel {
                let compactBase = max(t.label.position.x + badgeRoom + (actionsRoom > 0 ? 0 : 2), 30)
                pillW = min(compactBase + actionsRoom, neighborCap)
            } else {
                let contentRight = t.label.position.x + wantLabelW + badgeRoom + actionsRoom
                // Cap floating pill expansion so hovering a cramped tile never spills across adjacent tiles/splits.
                let maxPillW = min(
                    neighborCap,
                    max(W + 64, min(t.label.position.x + 120 + badgeRoom + actionsRoom + 8, 220)))
                pillW = min(max(t.label.position.x + 8, contentRight + 8), maxPillW)
            }
        } else {
            pillW = W
        }
        let stripW = lod.floatingPill ? pillW : W
        let stripRightEdge = stripW - reservedActionsW - 4
        let rawLabelMaxW = max(stripRightEdge - b - t.label.position.x, 0)
        let labelMaxW = labelTopChromeCap.map { min(rawLabelMaxW, $0) } ?? rawLabelMaxW
        let w =
            showLabel
            ? (lod.floatingPill ? min(t.titleW, labelMaxW) : min(availW, t.titleW))
            : 0
        t.label.isHidden = !showLabel
        let have = t.label.bounds.width
        // Mid-motion the clip cuts the text and no text draws; the exact width and its ellipsis come at
        // rest (also expanding whenever `have` sits 1-4 pt short of the full title width).
        if !moving, showLabel, abs(have - w) > 4 || have > w || (have < t.titleW && w >= t.titleW) {
            t.label.bounds.size.width = w
        }
        let clipRight = t.label.position.x + (showLabel ? (moving ? w : t.label.bounds.width) : 0)
        t.label.superlayer?.bounds.size = CGSize(
            // a bounds change on the clip draws nothing; at rest it holds the whole label, clamped clear of actions
            width: min(clipRight, max(t.label.position.x, stripRightEdge - b)),
            height: CanvasView.header)
        let wasFloating = t.strip.backgroundColor != nil
        if lod.floatingPill {
            let light = Settings.shared.theme.light
            let styleKey = PillStyle(name: Settings.shared.theme.name, light: light, highContrast: highContrast)
            let pillOriginY = ((CanvasView.header - pillH) / 2).rounded()
            if abs(t.strip.bounds.width - pillW) > 0.5 || t.strip.bounds.height != pillH
                || t.strip.bounds.origin.y != pillOriginY
            {
                t.strip.bounds = CGRect(x: 0, y: pillOriginY, width: pillW, height: pillH)
            }
            let entry = stripGapEntry(for: self)
            if t.strip.backgroundColor == nil || entry.pillStyleKey[t.id] != styleKey {
                entry.pillStyleKey[t.id] = styleKey
                t.strip.cornerRadius = 8
                t.strip.cornerCurve = .continuous
                t.strip.backgroundColor = Tokens.hudFill(light: light).cgColor
                t.strip.borderWidth = highContrast ? 1 : Tokens.hairline
                t.strip.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.16).cgColor
            }
            // Micro/Compact hover tag entrance delight: pure in-place 110 ms fade when inset inside the tile top edge
            // (zero downward drop from above), else subtle upward lift (0 ms instant-swap across adjacent tiles).
            if !wasFloating, !moving, !calm, !shouldInstantSwapFloatingPill(for: t.id) {
                let op = CABasicAnimation(keyPath: "opacity")
                op.fromValue = 0
                op.toValue = 1
                op.duration = Tokens.time(0.11)
                op.timingFunction = Tokens.uiEaseOut
                t.strip.add(op, forKey: "pillInOp")
                if !insetPill {
                    let dy = CABasicAnimation(keyPath: "transform.translation.y")
                    dy.fromValue = -4.0
                    dy.toValue = 0.0
                    dy.duration = Tokens.time(0.11)
                    dy.timingFunction = Tokens.uiEaseOut
                    t.strip.add(dy, forKey: "pillInY")
                }
            }
        } else if t.strip.backgroundColor != nil || t.strip.borderWidth != 0 {
            stripGapEntry(for: self).pillStyleKey.removeValue(forKey: t.id)
            t.strip.backgroundColor = nil
            t.strip.borderWidth = 0
            t.strip.bounds = .zero
        }
        // always there, also at full size: it carries the jump key and the close mark. Not while it closes
        // (Loader.swift)
        if t.strip.opacity != show {
            t.strip.opacity = show
            if moving, drag == nil, !t.closing {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 1 - show
                a.duration = Tokens.calmFade
                a.timingFunction = easeOut
                t.strip.add(a, forKey: "lod")
            }  // Strips below minW fade over 120 ms; a drag (Guides) and a close keep their own fades.
        }
        var rx = lod.floatingPill ? (stripW - 22) : (stripW - 24)
        t.closer.position.x = rx
        if showMore {
            rx -= 22
            t.moreMark.position.x = rx
        }
        if showFocus {
            rx -= 22
            t.focusMark.position.x = rx
        }
        if showHide {
            rx -= 22
            t.hideMark.position.x = rx
        }
        if showBack {
            rx -= 22
            t.backMark.position.x = rx
        }
        if showRecBadge || capVis.rec || capVis.shot {
            var cx = stripW - reservedBaseActionsW - 4
            if showRecBadge {
                cx -= badgeW
                t.recBadge.bounds.size.width = badgeW
                t.recBadgeText.isHidden = compactDot
                t.recDot.frame = CGRect(x: compactDot ? 6 : 7, y: 6, width: 6, height: 6)
                t.recBadge.position.x = cx
            } else if capVis.rec {
                cx -= 18
                t.recMark.position.x = cx
            }
            if capVis.shot {
                cx -= (showRecBadge || capVis.rec ? 4 : 0) + 18
                t.shotMark.position.x = cx
            }
        }
        t.closer.blend(hidden: !showClose)
        t.moreMark.blend(hidden: !showMore)
        t.focusMark.blend(hidden: !showFocus)
        t.hideMark.blend(hidden: !showHide)
        t.backMark.blend(hidden: !showBack)
        t.shotMark.blend(hidden: !capVis.shot)
        t.recMark.blend(hidden: !capVis.rec)
        t.recBadge.blend(hidden: !showRecBadge)
        if !moving, isWaking(t) { fitWakeLine(t) }
        // Dock the stack count capsule cleanly right after the visible title text (clamped clear of actions and top chrome).
        if showBadge, let badge = t.badge {
            let badgeMaxRight =
                topChromeCap.map { min(stripRightEdge, t.label.position.x + $0) } ?? stripRightEdge
            if badgeMaxRight - bw < t.label.position.x + 4 {
                badge.blend(hidden: true)
            } else {
                let titleEnd = t.label.position.x + (showLabel ? min(w, t.titleW) + 8 : 4)
                let bx = max(t.label.position.x + 4, min(titleEnd, badgeMaxRight - bw))
                badge.position.x = bx + bw / 2
            }
        }
        if let o = t.opener {
            let v = cam.toView(f)
            let below = cachedNeighborGap(for: t, above: false, scale: s, moving: moving)
            o.position = CGPoint(
                x: (block(t).midX - stripX) * s, y: openerY(v, o.bounds.width, belowClearance: below) - stripViewY)
        }  // the middle of the page's bottom edge (Stacks.swift)
    }
    /// The tile's own name: yours, else page title, then profile, as the switcher has it (a cut takes the end,
    /// and the title is what tells windows apart).
    func baseName(_ t: Tile) -> String { tileNames[String(t.id)] ?? title(t) }
    /// The page's title: the live one from Chrome's notification, else the window list's; then the profile when
    /// the strip has no letter for it. A hidden window's is not shown anywhere (Conceal.swift).
    func title(_ t: Tile, profile: Bool = true) -> String {
        isConcealed(t) ? Copy.Strip.hiddenTitle : pageTitle(t, profile: profile)
    }
    /// A window's own title without its browser's marks: until the tab's is read, a private Safari window said "Private" twice.
    static func cleaned(_ title: String?, of bundleID: String?) -> String {
        BrowserRegistry.shared.cleanTitle(title ?? "", bundleID: bundleID)
    }
    func pageTitle(_ t: Tile, profile: Bool = true) -> String {
        let privLabel =
            t.incognito ? BrowserRegistry.shared.privateLabel(for: t.app?.bundleIdentifier) : ""
        return [
            t.tabTitle ?? Self.cleaned(t.window?.title, of: t.app?.bundleIdentifier),
            t.incognito ? privLabel : profile ? t.profile ?? t.appName ?? "" : "",
        ].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
    /// The strip's text: a note (a wait, a paused look) wins. A stack's count is its badge's (VoiceOver reads
    /// it, CanvasView+Map.swift).
    func name(_ t: Tile) {
        let m = letter(t) ?? ""
        // Custom name replaces the page title directly: no redundant second pill.
        let s = t.note ?? tileNames[String(t.id)] ?? title(t, profile: m.isEmpty)
        if t.label.string as? String != s {
            t.label.string = s
            let w = (s as NSString).size(withAttributes: [.font: Tokens.font(Tokens.nameStrip)]).width.rounded(.up) + 2
            if w != t.titleW {
                t.titleW = w
                t.label.bounds.size.width = 0
                layoutLabel(t)
            }
        }
        paintCap(t)
        let key = t.number >= 1 && t.number <= 9 ? "\(t.number)" : ""
        if t.keyText.string as? String ?? "" != key || t.monoText.string as? String ?? "" != m {
            t.keyText.string = key
            t.monoText.string = m
            layoutStrip(t)
        }
    }
    /// The letter of t's profile when the canvas holds windows of 2 or more profiles, else nil (with one
    /// profile the strip stays as it was). ponytail: profiles are counted from the windows on the canvas, not
    /// from Chrome's menu (a call to Chrome); a second profile with no window here needs no letter.
    func letter(_ t: Tile) -> String? {
        // Web apps show only their own app icon; normal multi-profile browser windows keep their monogram beside the browser icon.
        guard !t.incognito, !t.isWeb, let p = t.profile, !p.isEmpty else { return nil }
        return monogram(p)
    }
    /// Single source of truth for browser-icon visibility inside the strip header.
    /// Reserves the 22 pt slot on Frame 0 for launch placeholders whose saved bundleID is known so async icon arrival shifts 0 pt.
    func shouldShowBrowserIcon(_ t: Tile, stripWidth W: CGFloat) -> Bool {
        W >= 200 && (t.appIcon != nil || (t.expect != 0 && launchMeta[String(t.expect)]?.bundleID != nil))
    }
    /// Single source of truth for profile-mark visibility so narrow strips never oscillate between layoutStrip and layoutLabel.
    func shouldShowMono(_ t: Tile, stripWidth W: CGFloat) -> Bool {
        W >= 280 && !(t.monoText.string as? String ?? "").isEmpty
    }
    func rename(_ t: Tile) {
        // in focus its strip is off the screen
        if fills(t) { focusWindow(t) } else if !(fly?.to ?? cam).near(tileView(t)) { glide(to: tileView(t)) }
        if fly == nil && steering == nil {
            namingSoon = false
            if modal == nil, tiles[t.id] === t, cam.near(tileView(t)) { openName(t) }
            return
        }
        namingSoon = true  // the landing does not give the keyboard to Chrome
        // the field sits on the name strip, so the first click's flight lands first. Not if you went
        // elsewhere meanwhile
        enqueueOnLanded { [weak self] in
            guard let self else { return }
            self.namingSoon = false
            if self.modal == nil, self.tiles[t.id] === t, self.cam.near(self.tileView(t)) { self.openName(t) }
        }
    }
    private func openName(_ t: Tile) {
        if inside != nil { leaveTile(why: "renameFocus") }
        endRename(commit: true)
        // In the strip, clear of the focus ring (3.5 points out of the tile):
        let s = t.want ?? t.size
        let w = s.width * t.zoom
        let h = s.height * t.zoom
        // the frame it is getting: out of focus the layer keeps the old one until the new size's first
        // picture (sized)
        let m = t.layer.position
        let v = cam.toView(CGRect(x: m.x - w / 2, y: m.y - h / 2, width: w, height: h))
        let x = t.label.position.x
        let half = split(of: t) != nil
        let W = v.width
        let showClose = W >= 60
        let showMore = W >= 180
        let showFocus = W >= 220 && !half
        let showHide = W >= (half ? 220 : 260)
        let showBack = showFocus && (centred === t || fills(t)) && splitPair == nil
        let capVis = Self.stripCaptureVisibility(
            focusedMode: hidesFocusChrome(t),
            recordingThisTile: activeVideoRecorder?.tileID == t.id,
            concealed: isConcealed(t),
            waking: isWaking(t),
            placeholder: t.id == 0,
            stripWidth: W,
            half: half,
            leftUsed: x,
            badgeWidth: max(56, t.recBadge.bounds.width))
        let baseActionsW: CGFloat =
            (showClose ? 30 : 8) + (showMore ? 22 : 0) + (showFocus ? 22 : 0) + (showHide ? 22 : 0)
            + (showBack ? 22 : 0)
        let badgeVisible = !t.recBadge.isHidden && t.recBadge.opacity > 0.05
        let capW: CGFloat =
            (badgeVisible || capVis.rec || capVis.shot ? 4 : 0)
            + (badgeVisible ? t.recBadge.bounds.width : (capVis.rec ? 22 : 0))
            + (capVis.shot ? 22 : 0)
        let stackW: CGFloat = (t.badge.map { !$0.isHidden ? $0.bounds.width + 6 : 0 }) ?? 0
        let liveActionsW = max(Chrome.actions, baseActionsW + capW + stackW + 8)
        let minX = max(8, v.minX + max(x - 4, 4))
        let maxW = max(60, bounds.width - minX - 8)
        let fieldW = min(max(v.width - x - liveActionsW, 120), 420, maxW)
        let fieldY = min(max(8, v.maxY + 6.5), max(8, bounds.height - 19 - 8))
        let f = NSTextField(frame: NSRect(x: minX.rounded(), y: fieldY.rounded(), width: fieldW.rounded(), height: 19))
        f.bezelStyle = .roundedBezel
        f.controlSize = .small
        f.focusRingType = .none
        f.stringValue = tileNames[String(t.id)] ?? (isConcealed(t) ? "" : t.tabTitle ?? t.window?.title ?? "")
        f.placeholderString = Copy.Strip.renamePlaceholder
        f.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        f.tag = Int(t.id)
        f.target = self
        f.action = #selector(renamed(_:))
        f.delegate = self
        f.setAccessibilityLabel(Copy.Strip.renameLabel)
        f.alphaValue = 0
        addSubview(f)
        renaming = f
        // the field lets light through: the title showed behind your letters
        t.label.opacity = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.hoverIn
            $0.timingFunction = easeOut
            f.animator().alphaValue = 1
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(f)
        log(
            "rename: window \(t.id), field open at \(Int(f.frame.minX)),\(Int(f.frame.minY)) \(bounds.contains(f.frame) ? "in sight" : "OUT of sight")"
        )
    }
    @objc func renamed(_ f: NSTextField) { endRename(commit: true) }  // return
    func endRename(commit: Bool, restoreFocus: Bool = true) {
        guard let f = renaming else { return }
        renaming = nil  // first: taking the field away ends its editing, which can call this again
        var n = f.stringValue.trimmingCharacters(in: .whitespaces)
        let was = tileNames[String(f.tag)]
        // the title it opened with, not edited: no name
        if was == nil, let t = tiles[CGWindowID(f.tag)], n == (t.tabTitle ?? t.window?.title ?? "") { n = "" }
        if commit {
            tileNames[String(f.tag)] = n.isEmpty ? nil : n
            UserDefaults.standard.set(tileNames, forKey: "names")
        }
        if modal == nil, newWindowPopover == nil {
            window?.makeFirstResponder(self)
            if restoreFocus { restoreFocusAnchorIfNeeded(reactivate: true) }
        }
        f.isEnabled = false
        sink(f, Tokens.hoverIn, to: 0)
        if let t = tiles[CGWindowID(f.tag)] {
            t.label.opacity = 1
            if tileNames[String(f.tag)] != was { layoutStrip(t, animated: true) }
            name(t)
        }  // The title slides, the pill fades in
        log(
            "rename: window \(f.tag), field closed, \(!commit ? "name as it was" : n.isEmpty ? "the page's title again" : "your name kept")"
        )
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {  // escape
        guard sel == #selector(NSResponder.cancelOperation(_:)), c === renaming else { return false }
        endRename(commit: false)
        return true
    }
    /// The workbench's windows in the order of their jump keys: oldest window first (O(1) cached).
    var ordered: [Tile] {
        if let c = orderedCache { return c }
        let c = tiles.values.filter { $0.window != nil }.sorted { $0.id < $1.id }
        orderedCache = c
        return c
    }
    func renumber() {
        for (i, t) in ordered.enumerated() where t.number != i + 1 {
            t.number = i + 1
            name(t)
        }
    }
    /// The tile whose name strip is at this point of the view (zero-allocation reverse z-order scan).
    func headerTile(at p: CGPoint) -> Tile? {
        let s = max(cam.scale, 0.001)
        let wp = cam.toWorld(p)
        for t in zOrdered.reversed()
        where t.window != nil && t.layer.opacity > 0 && !t.layer.isHidden
            && t.strip.opacity > 0 && !t.strip.isHidden && (fan == nil || fanned(t.id))
        {
            let f = t.layer.frame
            let stripOriginX = t.strip.position.x
            let stripOriginY = t.strip.position.y
            let stripWorldW = t.strip.bounds.width > 0 ? t.strip.bounds.width / s : f.width
            let stripWorldH = (t.strip.bounds.height > 0 ? t.strip.bounds.height : CanvasView.header) / s
            if wp.x >= stripOriginX && wp.x <= stripOriginX + stripWorldW
                && wp.y >= stripOriginY && wp.y <= stripOriginY + stripWorldH
            {
                return t
            }
        }
        let h = CanvasView.header / s
        if !loaders.isEmpty {
            for t in loaders.reversed()
            where t.expect != 0 && t.card == .zero && t.layer.opacity > 0 && !t.layer.isHidden
                && t.strip.opacity > 0 && !t.strip.isHidden && !savedLoaderHidden.contains(ObjectIdentifier(t))
            {
                let f = t.layer.frame
                if wp.x >= f.minX && wp.x <= f.maxX && wp.y >= f.maxY && wp.y <= f.maxY + h { return t }
            }
        }
        return nil
    }
    /// Back-to-front tile order cached across pointer moves and hit tests; rebuilt only on z-order or tile mutations.
    var zOrdered: [Tile] {
        if let c = zOrderCache { return c }
        let by = Dictionary(uniqueKeysWithValues: tiles.values.map { (ObjectIdentifier($0.layer), $0) })
        let c = (world.sublayers ?? []).compactMap { by[ObjectIdentifier($0)] }
        zOrderCache = c
        return c
    }
    /// The visible tiles from back to front, as they lie in the world.
    var stacked: [Tile] {
        zOrdered.filter { $0.layer.opacity > 0 && !$0.layer.isHidden }
    }
    /// Those your pointer can be on: behind an open stack you see none of the others.
    var reachable: [Tile] { fan == nil ? stacked : stacked.filter { fanned($0.id) } }
    /// Closes the tile's Chrome window with the window's own close button. Chrome's File > Re-open closed
    /// brings it back at its spot. The tile goes at once; if the window is still there 1.5 s later, it comes
    /// back (closeLook, Loader.swift).
    func closeWindow(_ t: Tile) {
        guard let pid = t.pid else { return }
        if page?.id == t.id {
            return pagesOut(quick: true) {
                if $0 {
                    self.pageEnd(t)
                    self.closeWindow(t)
                } else {
                    self.showToast(Copy.Toast.pageStays)
                }
            }
        }  // Chrome's close button does nothing while the page is in full screen: out first
        haptic(.change)
        closeLook(t, pressed: false)
        let known = t.ax
        let id = t.id
        // finding the window is a question to Chrome: it waits here, not on the main thread (log rows:
        // slow: 5 to 17 ms)
        axQueue.async {
            // from Chrome's press, not from your click: with 40 windows the last press came 3 s after
            // it, and its tile was back by then
            defer { DispatchQueue.main.async { self.closeCheck(t) } }
            guard let ax = axWindow(id, pid: pid, known: known) else {
                return log("close: window \(id) not found by Accessibility")
            }
            log("close: window \(id), Chrome's close button")
            var b: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXCloseButtonAttribute as CFString, &b) == .success,
                let button = asAXElement(b)
            {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
        }
        pollFast = max(pollFast, CACurrentMediaTime() + 3)  // the tile goes within 0.3 s, not at the next 2 s look
    }
    func savePlaces() {
        // quitting: the windows take their old sizes back (Quit.swift), not yours on the canvas. finding
        // 11: before the first look with places no window is adopted yet; a save then wipes every saved
        // spot (also a quit in the first 3 s)
        guard seeded, !Tile.quitting else { return }
        let at = centres()  // the cards of an open stack: at its pile's place
        var now = Dictionary(
            uniqueKeysWithValues: tiles.values.filter { $0.window != nil }.map {
                (
                    String($0.id),
                    [
                        Double(at[$0.id]?.x ?? 0), Double(at[$0.id]?.y ?? 0), $0.used, Double(ownZoom($0)),
                        Double(sizeKept($0).width), Double(sizeKept($0).height),
                    ]
                )
            })  // centre, last use, your scale, the window's size
        var titles = Dictionary(
            uniqueKeysWithValues: tiles.values.filter { $0.window != nil && !$0.incognito }.map {
                (String($0.id), pageTitle($0))
                // the page title: the launch placeholders and the match of a reopened window (Stage
                // refresh) compare with it; your name is in tileNames. Never an incognito page's
                // title on disk
            })
        var meta = Dictionary(
            uniqueKeysWithValues: tiles.values.filter { $0.window != nil }.map { t in
                let rawTitle = t.incognito ? "" : (t.tabTitle ?? t.window?.title ?? "")
                let dom =
                    t.incognito
                    ? nil : (normalizedDomain(from: rawTitle) ?? t.appName.flatMap(normalizedDomain(from:)))
                let toks = t.incognito ? nil : titleTokens(from: rawTitle)
                return (
                    String(t.id),
                    LaunchMeta(
                        bundleID: t.app?.bundleIdentifier,
                        profile: t.incognito ? nil : t.profile,
                        incognito: t.incognito,
                        number: t.number,
                        domain: dom,
                        titleTokens: toks?.isEmpty == true ? nil : toks,
                        appName: t.appName)
                )
            })
        // A window of the last run that is not back yet keeps its saved place, name and colour until it is
        // seen or 60 s after launch. Otherwise a look before Chrome's windows were listed saved "no tiles"
        // and every window got a new spot each launch. The launch placeholder gives up at 8 s, but macOS
        // can bring a window back later.
        for k in launchWaiting().union((Array(movedOut.keys) + comingBack.keys).map(String.init)) where now[k] == nil {
            now[k] = savedPlaces[k]
            titles[k] = tileTitles[k]
            meta[k] = launchMeta[k]
        }
        if now != savedPlaces {
            savedPlaces = now
            UserDefaults.standard.set(now, forKey: "places")
        }
        if !titles.isEmpty, titles != tileTitles {
            tileTitles = titles
            UserDefaults.standard.set(titles, forKey: "titles")
        }
        if meta != launchMeta {
            launchMeta = meta
            saveLaunchMeta(meta)
        }
        if !now.isEmpty, tileNames.keys.contains(where: { now[$0] == nil }) {
            tileNames = tileNames.filter { now[$0.key] != nil }
            UserDefaults.standard.set(tileNames, forKey: "names")
        }
        if !now.isEmpty, tileColours.keys.contains(where: { now[$0] == nil }) {
            tileColours = tileColours.filter { now[$0.key] != nil }
            UserDefaults.standard.set(tileColours, forKey: "colours")
        }
        if !now.isEmpty, concealed.contains(where: { now[$0] == nil }) {
            concealed.formIntersection(now.keys)
        }
    }
    /// The last run's windows that may still come back (launchIDs): empty, and forgotten, from 60 s after launch.
    /// A window of the last run came back under a new number: its saved place, name, colour and title go with it.
    func rekey(_ old: String, to new: String) {
        launchIDs.remove(old)
        launchIDs.insert(new)
        if let p = savedPlaces.removeValue(forKey: old) { savedPlaces[new] = p }
        if let v = tileNames.removeValue(forKey: old) {
            tileNames[new] = v
            UserDefaults.standard.set(tileNames, forKey: "names")
        }
        if let v = tileColours.removeValue(forKey: old) {
            tileColours[new] = v
            UserDefaults.standard.set(tileColours, forKey: "colours")
        }
        if concealed.remove(old) != nil { concealed.insert(new) }
        if let v = tileTitles.removeValue(forKey: old) { tileTitles[new] = v }
        if let v = launchMeta.removeValue(forKey: old) {
            launchMeta[new] = v
            saveLaunchMeta(launchMeta)
        }
        guard let o = CGWindowID(old), let n = CGWindowID(new), piles.contains(where: { $0.contains(o) }) else {
            return
        }
        let id = { $0 == o ? n : $0 }
        piles = piles.map { $0.map(id) }
        splits = splits.map { p in
            var p = p
            (p.left, p.right) = (id(p.left), id(p.right))
            return p
        }
    }
    func launchWaiting() -> Set<String> {
        if !launchIDs.isEmpty, Date().timeIntervalSince(savedAt) > 60, !screenLocked(), !lidAway, !lidClosed() {
            launchIDs = []
            log("launch: 60 s, the windows of the last run that did not come back are forgotten")
        }
        return launchIDs
    }
    /// Single source of truth for the overview camera persisted to `UserDefaults` and `layout.json`: never leaks
    /// transient Split Focus, Fanned Stack, or Focus Mode (`full != nil` or `cam.scale > nearReach`) views.
    var viewToSave: Camera {
        if splitPair != nil { return splitState.from }
        if let f = fan { return f.from }
        if full != nil || cam.scale > nearReach { return lookout ?? allWindows() ?? cam }
        return cam
    }
    func saveView() {
        guard !tiles.isEmpty else { return }
        let c = viewToSave
        UserDefaults.standard.set([Double(c.scale), Double(c.offset.x), Double(c.offset.y)], forKey: "view")
    }
    /// The view you left, if a start can take it and it shows one of these windows. Else the start showed an empty part of
    /// the canvas for 5 s.
    func savedView(showing frames: [CGRect]) -> Camera? {
        guard let v = UserDefaults.standard.array(forKey: "view") as? [Double], v.count == 3, v[0] >= 0.06,
            v[0] <= Double(nearReach)
        else { return nil }
        var c = cam
        c.scale = CGFloat(v[0])
        c.offset = CGPoint(x: v[1], y: v[2])
        return hasVisibleTile(frames: frames.map(c.toView), view: bounds) ? c : nil
    }
    /// A start, before the windows are there: their marks as the windows will lie, so nothing moves when they come.
    /// Excludes hidden under-cards (d > 3) and respects user camera input once the user pans or zooms.
    func launchView() {
        let frames = loaders.filter { !$0.layer.isHidden && !savedLoaderHidden.contains(ObjectIdentifier($0)) }
            .map(\.layer.frame)
        guard !seeded, !userTouchedCamera, tiles.isEmpty, let first = frames.first else { return }
        let target = savedView(showing: frames) ?? allView(frames.reduce(first) { $0.union($1) })
        launchCameraLocked = true
        if target != cam || stripScale != target.scale {
            cam = target
            apply()
        }
    }
    func restoreView() {  // the first look at the workbench: the view you left, or all windows
        guard !tiles.isEmpty else { return }
        if let c = savedView(showing: tiles.values.map(\.layer.frame)) {
            cam = c
            apply()
        } else {
            fitAll()
        }
    }

    /// Chrome's menus reach past the window (menuReach): its picture grows to take them in, while the window
    /// and the tile stay where they are. nil means the window alone again. The next tick changes the stream
    /// (t.part); its grown pictures are shown by the spill layer (show).
    func setReach(_ t: Tile, _ g: CGRect?) {
        t.reach = g
        reachAt = CACurrentMediaTime()
        // Without this, going to a submenu and selecting it made the tile flicker: it showed its picture
        // from before the menu once the spill went (a still page sends no picture after the stream changes
        // back). Now the tile takes the window's part of every grown picture (show), so it is never older
        // than the spill.
        if g == nil, spillOf === t {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak t] in
                if let self, let t, t.reach == nil, self.spillOf === t { self.hideSpill() }
            }
            // The spill goes with the first picture of the window alone (show); this covers a still
            // page that sends none.
        }
        if let g {
            log("menu: the picture of window \(t.id) grows to \(g) to show Chrome's menus past the window's edge")
            // Apply stage-rect expansion immediately when the stream is already live so overflowing menus skip the
            // next display-link tick + stepStreams wait.
            let target = t.wanted.fps > 0 && t.wanted.res > 0 ? t.wanted : t.lod
            if !Tile.held, !t.rests, t.hasActiveStream, fly == nil, target.fps > 0, target.res > 0,
                t.setLOD(target, priority: true)
            {
                return
            }
        }
        streamsCheckDue = true
        wake()
    }
    func hideSpill() {
        spill.isHidden = true
        spill.contents = nil
        spillOf = nil
        fadeBars()
    }
    /// A new picture of t. Of the window alone: on the tile. Grown (setReach): the tile shows the window's part
    /// of it, and the spill layer shows the whole, over the canvas and the tiles around, at the grown part's
    /// place. A grown one that comes late, after the menus closed: on the tile only.
    func show(_ t: Tile, _ surface: Any, sampleBuffer: CMSampleBuffer? = nil) {
        guard t.paused != .concealed else { return }  // one that was on its way when you hid the window (Conceal.swift)
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        // Hold the optimistic target-size snapshot crisp until Chrome starts sending the resized layout.
        if t.morphHold != nil, t.sizing == nil {
            t.morphHold?.last = surface
            return
        }
        // a new window size (takeSize): the old size's pictures wait, the first real reflowed picture comes with
        // the new frame (rejecting Chrome's pre-reflow gutter frame on expand and cropped-desktop frame on shrink).
        if var w = t.sizing, let s = surface as? IOSurface {
            guard pictureFits(s.width, s.height, t.px) else {
                t.sizing?.last = surface
                return
            }
            let surfID = IOSurfaceGetID(s)
            let surfSeed = IOSurfaceGetSeed(s)
            if let prev = Self.lastProbedSurface[t.id], prev.id == surfID, prev.seed == surfSeed {
                t.sizing?.last = surface
                return
            }
            let probe = t.takeReflowProbe()
            // A half you look at is the old layout already, cut to fit. The browser's first picture is at least as good, and
            // on a page that stands still no second one comes: the old one stayed for 0.55 s.
            let part = t.morphHold?.part ?? (split(of: t) != nil)
            let expanding = !part && (t.size.width > w.oldSize.width * 1.25 || t.size.height > w.oldSize.height * 1.25)
            let shrinking =
                !part && (t.size.width < w.oldSize.width * 0.80 || t.size.height < w.oldSize.height * 0.80)
            if expanding && (probe?.isGutter ?? SurfaceProbe.isGutterFrame(s, oldSize: w.oldSize, newSize: t.size))
                || shrinking && probe?.old == true
            {
                Self.lastProbedSurface[t.id] = (surfID, surfSeed)
                t.sizing?.last = surface
                return
            }
            if shrinking, probe?.old == nil {
                let sig = probe?.signature ?? SurfaceProbe.surfaceSignature(s)
                if let first = w.firstSig {
                    if SurfaceProbe.signatureDelta(first, sig) <= 12 {
                        Self.lastProbedSurface[t.id] = (surfID, surfSeed)
                        t.sizing?.last = surface
                        return
                    }
                } else {
                    Self.lastProbedSurface[t.id] = (surfID, surfSeed)
                    w.firstSig = sig
                    w.last = surface
                    t.sizing = w
                    return
                }
            }
            Self.lastProbedSurface.removeValue(forKey: t.id)
            t.morphHold = nil
            sized(t)  // the caller's commit (showPictures): frame and picture on the same frame of your screen
        }
        // the seam moves: it waits for the other half's (joinHalves)
        if splitState.join != nil, t.room != nil, let s = surface as? IOSurface, let whole = pictureWhole(surface, t) {
            let scale = whole.size.height / max(t.layer.bounds.height, 1)
            splitState.join?.take(
                t.id, .init(surface: s, buffer: sampleBuffer, width: whole.size.width / max(scale, 0.01)))
            return
        }
        // the new one takes its place in the same commit
        if t.heldPicture != nil { t.heldPicture = t.lidded ? surface as? IOSurface : nil }
        guard let s = surface as? IOSurface, let g = t.grown(s.width, s.height) else {
            let s = surface as? IOSurface
            let cut = s.flatMap(Tile.marked)
            let rect = s.flatMap { s in cut.map { Tile.unit($0, s) } } ?? whole
            if let m = mini, m.tile === t {
                let r = miniPart(t)
                m.picture.contents = surface
                m.picture.contentsRect = CGRect(
                    x: rect.minX + r.minX * rect.width, y: rect.minY + (1 - r.maxY) * rect.height,
                    width: r.width * rect.width, height: r.height * rect.height)
            }  // MiniPlayer.swift: compose partKey with video crop so popups never bleed in
            let half =
                splitPair != nil && inSplit(t)
                ? pictureWhole(surface, t).map { halfPart($0, into: t.layer.bounds.size) } : nil
            let displayRect = half?.rect ?? rect
            if let s, half == nil || !isSplitGliding(t) && t.room == nil,
                direct(
                    t, s, crop: cut.map { $0.integral } ?? CGRect(x: 0, y: 0, width: s.width, height: s.height),
                    rect: displayRect, sampleBuffer: sampleBuffer)
            {
            } else {
                if let half { t.layer.contentsScale = half.scale }
                t.setDisplayedContents(
                    surface, sampleBuffer: sampleBuffer, rect: displayRect, center: half?.center ?? Tile.unitRect)
            }
            // the window alone again: the spill goes in the same frame as the tile's new picture comes,
            // so nothing flickers
            if spillOf === t { hideSpill() }
            return
        }
        guard let r = place(t) else { return }
        // The unit space of a layer on macOS has y from the bottom, while the stage's goes down. g is r
        // grown by 8 points or more on every side (less only at the stage's edge), so a grow to the side
        // crops the same either way; a grow down or up needs the y checked in a do=shot of the tile after
        // the menu closes.
        let rect = CGRect(
            x: (r.minX - g.minX) / g.width, y: (g.maxY - r.maxY) / g.height, width: r.width / g.width,
            height: r.height / g.height)
        let px = CGFloat(s.width) / g.width
        if !direct(
            t, s,
            crop: CGRect(
                x: ((r.minX - g.minX) * px).rounded(), y: ((r.minY - g.minY) * px).rounded(),
                width: (r.width * px).rounded(), height: (r.height * px).rounded()),
            rect: rect, sampleBuffer: sampleBuffer)
        {
            t.setDisplayedContents(surface, sampleBuffer: sampleBuffer, rect: rect)
        }
        // A grown picture after the menus closed: tile and spill show the same one. `reach` is set only for
        // the tile the pointer is in (inside's didSet clears it).
        guard t.reach != nil || spillOf === t else { return }
        // Geometry.swift: the stage's y goes down, the world's up
        spill.frame = spillFrame(tile: t.layer.frame, place: r, grown: g)
        spill.contents = surface
        if spill.isHidden {
            spill.isHidden = false
            spillOf = t
            fadeBars()
            log("menu: grown picture shown \(Int((CACurrentMediaTime() - reachAt) * 1000)) ms after the menu was seen")
        }  // a menu past the tile can lie where the toolbar or the map is
    }

    /// Shared unit-space `contentsRect` for a captured tile surface, honoring both grown stage captures (`t.grown`)
    /// and status-bubble crops (`Tile.marked`) so `show(_:_:)` and modal Switcher previews stay pixel-identical.
    func surfaceContentsRect(for t: Tile, surface: Any) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let s = surface as? IOSurface else { return whole }
        if let g = t.grown(s.width, s.height), let r = place(t) {
            return CGRect(
                x: (r.minX - g.minX) / g.width, y: (g.maxY - r.maxY) / g.height, width: r.width / g.width,
                height: r.height / g.height)
        }
        return Tile.marked(s).map { Tile.unit($0, s) } ?? whole
    }

    @discardableResult
    func add(id: CGWindowID, window: SCWindow, size: CGSize, centre c: CGPoint, appearing: Bool = true) -> Tile {
        addTile(id: id, window: window, size: size, zoom: 1, centre: c, appearing: appearing)
    }

    @discardableResult
    func addTile(
        id: CGWindowID, window: SCWindow?, size: CGSize, zoom: CGFloat, centre c: CGPoint, appearing: Bool = true
    ) -> Tile {
        // The centre: the asked spot, the saved place, the old spot or beside the focus (refresh;
        // savePlaces keeps them).
        let clampedZoom = min(max(zoom, scales.lowerBound), scales.upperBound)
        let t = Tile(
            id: id, window: window, size: size, origin: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2))
        t.zoom = clampedZoom
        if clampedZoom != 1 {
            let shown = t.shown2
            t.layer.bounds = CGRect(origin: .zero, size: shown)
            t.layer.position = CGPoint(x: c.x.rounded(), y: c.y.rounded())
            t.layer.cornerRadius = Chrome.radius * clampedZoom
        }
        tiles[id] = t
        // the theme's ink (Backgrounds.swift paintInk)
        t.label.foregroundColor = ink.withAlphaComponent(Tokens.onCanvas(Tokens.inkSecondary)).cgColor
        halo(t.label, Settings.shared.theme)
        dress(t)  // TileChrome.swift: shadow, tile, strip into the world
        layoutLabel(t)
        // tile.appear (Loader.swift). Not when it takes over a placeholder: that one already came in
        if appearing { appear(t) }
        firstTileRing(t)  // delight 1, once ever
        stayConcealed(t)  // hidden before it left, or in the last run: covered before its first picture (Conceal.swift)
        pruneWorkingScope()
        if selectedZoneID != nil { layoutZoneActionBar() }
        return t
    }

    var allTiles: CGRect? { tiles.values.map(\.layer.frame).reduce(nil as CGRect?) { $0?.union($1) ?? $1 } }

    /// The maximum number of windows that can be pinned Always Live: strictly `liveWanted - 1` so the last live
    /// display slot can never be exhausted when working on any other window.
    var maxPinnedLive: Int { max(0, liveWanted - 1) }

    func isPinnedLive(_ t: Tile) -> Bool { pinnedLive.contains(t.id) }

    func canPinLive(_ t: Tile) -> Bool {
        guard !isPinnedLive(t), maxPinnedLive > 0 else { return false }
        let livePinned = pinnedLive.filter { tiles[$0] != nil }.count
        return livePinned < maxPinnedLive
    }

    func togglePinLive(_ t: Tile) {
        if isPinnedLive(t) {
            unpinLive(t.id)
            haptic(.press)
            return
        }
        pinnedLive.removeAll { tiles[$0] == nil }
        guard pinnedLive.count < maxPinnedLive else {
            haptic(.limit)
            return
        }
        pinnedLive.append(t.id)
        haptic(.change)
        setPinBadge(t, true)
        rebalancePinnedSlots()
        if t.paused == .shared { wakeUp(t) }
        pausedLooks()
        log("live: pinned window \(t.id) (\(pinnedLive.count)/\(maxPinnedLive))")
    }

    func unpinLive(_ id: CGWindowID) {
        guard let i = pinnedLive.firstIndex(of: id) else { return }
        pinnedLive.remove(at: i)
        if let t = tiles[id] { setPinBadge(t, false) }
        pausedLooks()
        log("live: unpinned window \(id) (\(pinnedLive.count)/\(maxPinnedLive))")
    }

    /// Trims excess Always-Live pins cleanly (FIFO) when the user lowers Live Windows in Settings or closes tiles.
    func trimPinnedLive() {
        pinnedLive.removeAll { tiles[$0] == nil }
        let cap = maxPinnedLive
        while pinnedLive.count > cap {
            let removed = pinnedLive.removeFirst()
            if let t = tiles[removed] { setPinBadge(t, false) }
        }
        rebalancePinnedSlots()
        pausedLooks()
    }

    /// Deduplicated tiles holding reserved live stage slots: active Live Cutout sources first (newest-first),
    /// then Always-Live pinned tiles. Always capped at `places.count - 1` so `focus` keeps at least 1 live slot.
    func protectedLiveTileIDs() -> [CGWindowID] {
        var seen = Set<CGWindowID>()
        var out: [CGWindowID] = []
        for id in activeCutoutSourceIDs() + pinnedLive {
            guard seen.insert(id).inserted, let t = tiles[id], !t.closing else { continue }
            out.append(id)
        }
        if !places.isEmpty {
            let cap = max(0, places.count - 1)
            if out.count > cap { out = Array(out.prefix(cap)) }
        }
        return out
    }

    /// Ensures every protected live tile (Live Cutout sources + Always-Live pins) owns a distinct dedicated
    /// stage slot and moves colliding unprotected tiles onto the remaining slot(s).
    func rebalancePinnedSlots() {
        guard !places.isEmpty else { return }
        let count = places.count
        let protected = protectedLiveTileIDs()
        let protectedSet = Set(protected)
        var reserved: Set<Int> = []
        for id in protected {
            guard let t = tiles[id] else { continue }
            var s = t.slot % count
            if reserved.contains(s), let open = (0..<count).first(where: { !reserved.contains($0) }) {
                if t === inside { releaseInsidePreservingSeenAt(why: "off the stage") }
                s = open
                t.slot = s
                if t.staged, page?.id != t.id {
                    t.staged = false
                    stageIt(t)
                }
            }
            reserved.insert(s)
        }
        guard reserved.count < count else { return }
        let unpinnedSlots = (0..<count).filter { !reserved.contains($0) }
        for t in tiles.values where !protectedSet.contains(t.id) && reserved.contains(t.slot % count) {
            let counts = unpinnedSlots.map { slot in
                (slot, tiles.values.filter { $0 !== t && $0.slot % count == slot }.count)
            }
            if let best = counts.min(by: { $0.1 < $1.1 })?.0 {
                if t === inside { releaseInsidePreservingSeenAt(why: "off the stage") }
                t.slot = best
                if t.staged, page?.id != t.id {
                    t.staged = false
                    stageIt(t)
                }
            }
        }
    }

    private func setPinBadge(_ t: Tile, _ on: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateStateMark(t, animate: on)
        layoutLabel(t)
        CATransaction.commit()
    }

    /// Chooses the least crowded slot, skipping slots reserved by Always-Live pinned windows and active Live Cutouts
    /// whenever unprotected slots exist.
    func freeSlot(not t: Tile? = nil) -> Int {
        guard !places.isEmpty else { return 0 }
        let count = places.count
        let protected = protectedLiveTileIDs()
        let reserved = Set(
            protected.compactMap { id -> Int? in
                guard let pt = tiles[id], pt !== t else { return nil }
                return pt.slot % count
            })
        if !reserved.isEmpty, reserved.count < count, t.map({ !protected.contains($0.id) }) ?? true {
            var counts = Array(repeating: 0, count: count)
            for u in tiles.values where u !== t { counts[u.slot % count] += 1 }
            return (0..<count).filter { !reserved.contains($0) }.min { counts[$0] < counts[$1] } ?? 0
        }
        return fewest(tiles.values.filter { $0 !== t }.map(\.slot), places: count)
    }

}

/// Weak-keyed side table caching neighbor world-space gaps so zooming recomputes strip/opener clearance in O(1).
private struct PillStyle: Equatable {
    let name: String
    let light: Bool
    let highContrast: Bool
}
private final class StripGapEntry {
    weak var owner: CanvasView?
    var above: [CGWindowID: CGFloat] = [:]
    var below: [CGWindowID: CGFloat] = [:]
    var right: [CGWindowID: CGFloat] = [:]
    var pillStyleKey: [CGWindowID: PillStyle] = [:]
    init(owner: CanvasView) { self.owner = owner }
}
private var stripGapCache: [ObjectIdentifier: StripGapEntry] = [:]
private func stripGapEntry(for view: CanvasView) -> StripGapEntry {
    let key = ObjectIdentifier(view)
    if let hit = stripGapCache[key], hit.owner === view { return hit }
    stripGapCache = stripGapCache.filter { $0.value.owner != nil }
    let entry = StripGapEntry(owner: view)
    stripGapCache[key] = entry
    return entry
}

/// A profile's letter: the first letter of the part in parentheses when there is one ("Alex (Team)" gives T), else
/// of the name. Upper case; nil for no letter.
func monogram(_ profile: String) -> String? {
    let inner = profile.firstIndex(of: "(").map { profile[profile.index(after: $0)...] }
    return (inner?.first { $0.isLetter || $0.isNumber } ?? profile.first { $0.isLetter || $0.isNumber }).map {
        String($0).uppercased()
    }
}
