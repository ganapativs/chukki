import AppKit

/// The layout lock. The toolbar's lock: a click locks all 5 parts (Pan, Zoom, Window Positions, Window Sizes,
/// Arrange and Stack), again unlocks them; its arrow lists each part independently. Even with Pan and/or Zoom
/// locked at a chosen scale, explicit focus jumps (four-finger tap, clicking a tile/strip, Switcher, number keys)
/// still zoom into the window and return cleanly to the locked overview scale when exiting.
struct Lock: OptionSet {
    let rawValue: Int
    static let pan = Lock(rawValue: 1), positions = Lock(rawValue: 2), sizes = Lock(rawValue: 4),
        arrange = Lock(rawValue: 8), zoom = Lock(rawValue: 16)
    static let view: Lock = [.pan, .zoom]
    static let all: Lock = [.pan, .zoom, .positions, .sizes, .arrange]
    static let parts: [Lock] = [.pan, .zoom, .positions, .sizes, .arrange]
}

// One canvas per app: its lock and the press it holds live here, beside the extension that uses them.
#if HOOKS
    // The test copy starts unlocked and keeps nothing: the user's lock must not fail a test run, nor a test
    // leave the user's app locked.
    private var lockNow = Lock()
#else
    private var lockNow = Lock(rawValue: UserDefaults.standard.integer(forKey: "lock"))
#endif
private var lockSaid: CFTimeInterval = 0
private weak var lockToast: NSView?  // "Arrange and stack are locked": gone once they are not
private var lockGive: (tile: Tile?, from: CGPoint, at: CGPoint)?
private var lockHome: Camera?

extension CanvasView {
    var lock: Lock { lockNow }
    var lockButton: Press? { toolButtons.count > 4 ? toolButtons[4] : nil }

    /// Locked: says so and returns false. A change the lock holds asks here first.
    func free(_ part: Lock) -> Bool {
        guard !lock.isDisjoint(with: part) else { return true }
        lockedTry(lock.intersection(part))
        return false
    }
    func setLock(_ l: Lock) {
        let was = lockNow
        // Capture the locked canvas scale & framing when Pan or Zoom first locks so exiting a focused tile returns
        // straight back to this exact view. When locked while in Focus/Split, use the overview camera.
        if !l.isDisjoint(with: .view), was.isDisjoint(with: .view) || lockHome == nil {
            if full != nil || splitPair != nil {
                lockHome = lookout ?? (splitPair == nil ? nil : splitState.from) ?? allWindows() ?? cam
            } else {
                lockHome = fly?.to ?? steering?.to ?? cam
            }
        }
        if l.isDisjoint(with: .view) { lockHome = nil }
        lockNow = l
        if let t = lockToast, t === toast { hideToast() }
        haptic(.change)
        #if !HOOKS
            UserDefaults.standard.set(l.rawValue, forKey: "lock")
        #endif
        let names = Lock.parts.filter { l.contains($0) }.map { Copy.LockText.name($0) }.joined(separator: ", ")
        log("lock: \(names.isEmpty ? "nothing" : names)")
        paintLock()
        syncZenStatus()
        if was.isEmpty, !l.isEmpty, !UserDefaults.standard.bool(forKey: "lockTold") {
            UserDefaults.standard.set(true, forKey: "lockTold")
            showToast(Copy.LockText.firstTime)
        }  // help, once
    }
    func toggleLock() { setLock(lock.isEmpty ? .all : []) }

    /// The look of the lock: open and in the ink, or closed on the accent's fill, as the key cap of the window
    /// with the keyboard (the accent itself as a symbol on light glass is 1.3 to 3.5:1). Its tooltip, VoiceOver
    /// and the Arrange menu's check say the same.
    func paintLock() {
        guard let b = lockButton else { return }
        let on = !lock.isEmpty
        let name = on ? Copy.Tip.unlock : Copy.Tip.lock
        b.image = NSImage(systemSymbolName: on ? "lock.fill" : "lock.open", accessibilityDescription: name)
        b.ground = on ? NSColor(cgColor: Tokens.accentFill(b)) : nil
        b.contentTintColor = on ? NSColor(cgColor: Tokens.onAccent(b)) : Settings.shared.theme.ink(Tokens.inkPrimary)
        b.toolTip = Copy.tip(name, "lock")
        b.setAccessibilityLabel(name)
        b.setAccessibilityValue(on ? Copy.LockText.menu + " on" : nil)
        NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.representedObject as? String == "lock"
        }?.state = on ? .on : .off
    }
    /// The lock's arrow and a right-click on it: the parts, each with its check, growing up from the toolbar
    /// like the Arrange menu.
    func lockMenu() {
        guard let bar = toolbar, let b = lockButton else { return }
        let m = lockItems()
        log("menu: open, \(m.items.count) lines")
        popFromBar(m, x: bar.frame.minX + b.frame.minX, bar: bar)
    }
    func lockItems() -> NSMenu {
        let m = NSMenu(title: Copy.LockText.menu)
        for p in Lock.parts {
            let i = m.addItem(withTitle: Copy.LockText.name(p), action: #selector(lockPart(_:)), keyEquivalent: "")
            i.target = self
            i.tag = p.rawValue
            i.state = lock.contains(p) ? .on : .off
            i.image = Copy.icon(
                p == .pan
                    ? "lock.pan"
                    : p == .zoom
                        ? "lock.zoom"
                        : p == .positions ? "lock.positions" : p == .sizes ? "lock.sizes" : "lock.arrange")
        }
        m.addItem(.separator())
        let all = m.addItem(
            withTitle: lock.isEmpty ? Copy.LockText.lockAll : Copy.LockText.unlockAll, action: #selector(lockToggle),
            keyEquivalent: "")
        all.target = self
        all.image = Copy.icon(lock.isEmpty ? "lock" : "unlock")
        return m
    }
    @objc func lockToggle() { toggleLock() }
    @objc func lockPart(_ i: NSMenuItem) { setLock(lock.symmetricDifference(Lock(rawValue: i.tag))) }
    /// The arrow beside the lock, after it on the toolbar.
    func addLockChevron(_ bar: NSView, at x: CGFloat) {
        let c = Press(frame: NSRect(x: x, y: 3, width: 16, height: 28))
        c.image = NSImage(
            systemSymbolName: Settings.shared.string(.toolbarPlace) == "Left" ? "chevron.up" : "chevron.down",
            accessibilityDescription: Copy.LockText.menu)
        c.imagePosition = .imageOnly
        c.isBordered = false
        c.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        c.act = { [weak self] in self?.lockMenu() }
        c.target = c
        c.action = #selector(Press.fire)
        c.press = true
        c.hoverInk = ink
        c.setAccessibilityLabel(Copy.LockText.menu)
        c.toolTip = Copy.LockText.menu
        bar.addSubview(c)
        lockButton?.right = { [weak self] _ in self?.lockMenu() }
        paintLock()
    }

    /// Something the lock holds was tried: the lock grows and settles (240 ms), and a toast names the part and
    /// offers Unlock, at most once in 2 s.
    func lockedTry(_ part: Lock) {
        log("lock: \(Copy.LockText.name(part)) held")
        haptic(.limit)
        if let l = lockButton?.layer, !calm, l.animation(forKey: "pulse") == nil {
            let a = CAKeyframeAnimation(keyPath: "transform")
            a.values = [CATransform3DIdentity, scaled(l, 1.18), CATransform3DIdentity].map {
                NSValue(caTransform3D: $0)
            }
            a.keyTimes = [0, 0.35, 1]
            a.duration = 0.24
            a.timingFunctions = [easeOut, easeOut]
            l.add(a, forKey: "pulse")
        }
        let now = CACurrentMediaTime()
        guard now - lockSaid > 2 else { return }
        lockSaid = now
        showToast(Copy.LockText.held(part), action: Copy.LockText.unlock) { [weak self] in self?.setLock([]) }
        lockToast = toast
    }

    /// Pan or Zoom locked: the locked overview camera you return to after exiting a focused window.
    var viewHome: Camera? {
        guard !lock.isDisjoint(with: .view) else { return nil }
        if lockHome == nil { lockHome = cam }
        return lockHome.map { adaptCamera($0) }
    }
    /// The window lies in the locked view (some of it shows there). No pan lock: every window does.
    func inLockedView(_ t: Tile) -> Bool {
        guard lock.contains(.pan), let h = viewHome else { return true }
        return CGRect(
            origin: h.toWorld(.zero), size: CGSize(width: bounds.width / h.scale, height: bounds.height / h.scale)
        ).intersects(t.layer.frame)
    }
    /// glide: explicit jumps/focus flights are always allowed even when manual pan/zoom is locked; manual
    /// scroll/pinch/zoom-step checks enforce `.pan` and `.zoom` directly at their input handlers.
    func viewHeld(_ c: Camera) -> Bool { false }

    /// mouseDragged, before a drag moves anything: a locked part keeps the press. The window you drag by its
    /// name gives a little (a rubber band, at most about 33 points) and springs back when you let go; a corner,
    /// a side and empty canvas do not move. true: the press is the lock's.
    func lockedDrag(_ p: CGPoint) -> Bool {
        if let g = lockGive {
            give(g, p)
            return true
        }
        let part: Lock = resizing != nil ? .sizes : dragTile != nil ? .positions : .pan
        guard lock.contains(part) else { return false }
        let t = part == .positions ? dragTile : nil
        resizing = nil
        dragged = true
        lockGive = (t, t?.layer.position ?? .zero, p)
        lockedTry(part)
        return true
    }
    private func give(_ g: (tile: Tile?, from: CGPoint, at: CGPoint), _ p: CGPoint) {
        guard let t = g.tile, tiles[t.id] === t else { return }
        // view points in, world points out
        let band = { (d: CGFloat) in d * 60 * 0.55 / (60 + 0.55 * abs(d)) / self.cam.scale }
        setSize(t, centre: CGPoint(x: g.from.x + band(p.x - g.at.x), y: g.from.y + band(p.y - g.at.y)), moving: true)
    }
    /// mouseUp: the lock's press ends. The window goes back on snap.release's spring. true: nothing more for
    /// this press.
    func lockedUp() -> Bool {
        guard let g = lockGive else { return false }
        lockGive = nil
        dragTile = nil
        if let t = g.tile, tiles[t.id] === t {
            let off = CGPoint(x: t.layer.position.x - g.from.x, y: t.layer.position.y - g.from.y)
            setSize(t, centre: g.from)
            springMove(t, by: off, Tokens.snapRelease)
        }
        settled = false
        updateLOD()
        return true
    }
}
