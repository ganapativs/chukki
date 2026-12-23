// End-to-end test (--e2e) with real Chrome windows and real events.
import AppKit
import ScreenCaptureKit

#if HOOKS  // the build you run holds none of this (build.sh checks for "E2E VOID")

    extension CanvasView {
        /// The real window of a tile, by window number. nil = Accessibility cannot see it yet.
        func axOf(_ t: Tile) -> AXUIElement? {
            guard let pid = t.pid else { return nil }
            t.ax = axWindow(t.id, pid: pid, known: t.ax)
            return t.ax
        }
    }

    // MARK: end-to-end test of the workbench with real Chrome windows and real mouse and key events; every check reads the result back from the system (the test page writes its paints, clicks, moves and keys into its window title)
    // It opens and closes only its own windows and takes the screen for about 2 minutes.
    final class E2E {
        let v: CanvasView, d: AppDelegate
        var pass = 0, fail = 0, mine: [Tile] = [], aborted = false, startMax: CGWindowID = 0
        let top = mainTop()
        init(_ v: CanvasView, _ d: AppDelegate) {
            self.v = v
            self.d = d
        }

        func ui<T>(_ f: () -> T) -> T {
            Thread.isMainThread
                ? f()
                : DispatchQueue.main.sync {
                    let t0 = CACurrentMediaTime()
                    defer { slow("the test's own question", t0) }
                    return f()
                }
        }
        func pause(_ s: Double) { usleep(UInt32(s * 1e6)) }
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { pass += 1 } else { fail += 1 }
            log("E2E \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " | " + detail)")
        }
        func wait(_ secs: Double, _ cond: () -> Bool) -> Bool {
            let end = CACurrentMediaTime() + secs
            while CACurrentMediaTime() < end {
                if ui(cond) { return true }
                pause(0.1)
            }
            return ui(cond)
        }
        var chromePid: pid_t? {
            NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first?.processIdentifier
        }
        var chromeFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == chromeID }
        var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }
        var canvasShown: Bool {
            ui {  // the canvas window is on this Space at full size, not a Stage Manager thumbnail
                guard let f = liveFrame(CGWindowID(self.v.window!.windowNumber)) else { return false }
                return self.v.window!.isOnActiveSpace && f.width > self.v.window!.frame.width - 2
            }
        }
        func chromeWindows() -> Set<CGWindowID> {  // every normal Chrome window, on any Space
            guard let pid = chromePid else { return [] }
            let std = ui {
                Set(axMap(pid).filter { axString($0.value, kAXSubroleAttribute) == "AXStandardWindow" }.keys)
            }  // Stage Manager thumbnails are small in the window list, Accessibility still knows them
            return std.union(
                ((CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]]) ?? []).filter {
                    ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
                        && (wsFrame($0)?.height ?? 0) > 300
                }.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        }

        func mouse(
            _ type: CGEventType, _ p: CGPoint, clicks: Int64 = 1, flags: CGEventFlags = [],
            button: CGMouseButton = .left
        ) {
            guard mayPoint(p),
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
            else { return }
            e.setIntegerValueField(.mouseEventClickState, value: clicks)
            e.flags = flags
            e.post(tap: .cghidEventTap)
            pause(0.03)
        }
        func click(_ p: CGPoint, count: Int = 1) {
            mouse(.mouseMoved, p)
            pause(0.1)
            for c in 1...count {
                mouse(.leftMouseDown, p, clicks: Int64(c))
                mouse(.leftMouseUp, p, clicks: Int64(c))
            }
        }
        func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
            guard mayType() else { return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
                pause(0.05)
            }
        }
        func fitMine() {
            ui {  // the view shows the test's own tiles only
                let r = self.mine.filter { self.v.tiles[$0.id] === $0 }.map(\.layer.frame).reduce(CGRect.null) {
                    $0.union($1)
                }
                if !r.isNull {
                    self.v.cam.show(r, in: self.v.bounds.size)
                    self.v.apply()
                }
            }
        }
        func world(_ t: Tile) -> CGPoint { ui { CGPoint(x: t.layer.frame.midX, y: t.layer.frame.midY) } }
        func focusedID() -> CGWindowID? { ui { self.chromePid.flatMap(chromeFocused) } }
        // Safety: the test sends input only to the hidden display, or to a point where the canvas is the
        // top window, and keys only while the canvas or one of the test's windows has them.
        func stop(_ why: String) {
            if !aborted {
                aborted = true
                log("E2E ABORT, no more input: \(why)")
            }
        }
        func canvasOnTop(_ p: CGPoint) -> Bool {
            (topWindow(at: p)?[kCGWindowOwnerPID as String] as? pid_t) == getpid()
        }
        func width(_ t: Tile) -> Int {
            ui {
                Tile.lock.lock()
                defer { Tile.lock.unlock() }
                return t.got
            }
        }
        /// The picture of tile `t` must be full size `secs` after `move`. Checked twice: before the app's
        /// repair can act (1 s), and after.
        func sharp(_ label: String, _ t: Tile, _ move: @escaping () -> Void) {
            let full = Int(CanvasView.workSize.width * 2)
            let r0 = ui { Tile.repairs }
            ui(move)
            pause(0.9)
            let early = width(t)
            pause(1.8)
            let late = width(t)
            let repairs = ui { Tile.repairs } - r0
            check(
                "\(label): the tile is sharp 0.9 s later, with no repair", early == full,
                "picture \(early) px wide, full size is \(full)")
            check(
                "\(label): the tile is sharp 2.7 s later", late == full,
                "picture \(late) px wide | repairs by a new stream: \(repairs)")
        }
        func mayPoint(_ p: CGPoint) -> Bool {
            guard !aborted else { return false }
            // on the hidden display: only while the pointer is inside a window the test opened
            if ui({ self.v.stageBounds.contains(p) }) {
                if ui({ self.v.inside.map { t in self.mine.contains { $0 === t } } ?? false }) { return true }
                stop("the pointer is on the hidden display but not in a test window")
                return false
            }
            if canvasOnTop(p) {
                let foreign = ui { () -> Tile? in
                    guard let win = self.v.window else { return nil }
                    let vp = self.v.convert(
                        win.convertPoint(fromScreen: NSPoint(x: p.x, y: self.top - p.y)), from: nil)
                    return self.v.tile(at: vp).flatMap { t in self.mine.contains { $0 === t } ? nil : t }
                }
                if foreign == nil { return true }
                stop("the tile at \(Int(p.x)),\(Int(p.y)) is window \(foreign!.id), not a test window")
                return false
            }
            stop(
                "the top window at \(Int(p.x)),\(Int(p.y)) belongs to \(topWindow(at: p)?[kCGWindowOwnerName as String] as? String ?? "nobody"), not to the canvas"
            )
            return false
        }
        func mayType() -> Bool {
            guard !aborted else { return false }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { return true }
            let id = focusedID() ?? 0
            if chromeFront, ui({ self.mine.contains { $0.id == id } && self.v.window?.isOnActiveSpace == true }) {
                return true
            }
            stop(
                "keys would go to \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") window \(id), canvas on this Space \(ui { self.v.window?.isOnActiveSpace == true })"
            )
            return false
        }
        func title(_ t: Tile) -> String { ui { self.v.axOf(t).flatMap { axString($0, kAXTitleAttribute) } ?? "" } }
        // "full rate": paints counted in 0.5 s, 50 of 60 on a 120 Hz stage, 25 of 30 on a 60 Hz one
        var full: Int { stageHz * 50 / 120 }
        func num(_ s: String, _ key: String) -> Int {  // a counter from the test page's title, -1 when it is not there
            guard let r = s.range(of: key + "=[0-9]+", options: .regularExpression) else { return -1 }
            return Int(s[r].dropFirst(key.count + 1)) ?? -1
        }
        func tabs(_ t: Tile) -> Int? {
            ui {  // tab buttons in the window's tab strip
                guard let win = self.v.axOf(t) else { return nil }
                var queue = [win]
                var seen = 0
                while !queue.isEmpty, seen < 600 {
                    let e = queue.removeFirst()
                    seen += 1
                    if axString(e, kAXRoleAttribute) == "AXTabGroup" {
                        return axKids(e).filter { axString($0, kAXRoleAttribute) == "AXRadioButton" }.count
                    }
                    queue += axKids(e)
                }
                return nil
            }
        }
        func file(_ i: FileItem) -> Bool { ui { self.chromePid.map { chromeFile($0, i) } ?? false } }
        func close(_ t: Tile) -> Bool {
            ui {
                var b: CFTypeRef?
                guard let e = self.v.axOf(t),
                    AXUIElementCopyAttributeValue(e, kAXCloseButtonAttribute as CFString, &b) == .success,
                    let btn = b, CFGetTypeID(btn) == AXUIElementGetTypeID()
                else { return false }
                return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
            }
        }
        func proof(_ name: String) {  // picture of the real screen, taken by the app
            let done = DispatchSemaphore(value: 0)
            let main = CGMainDisplayID()
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
                guard let disp = c?.displays.first(where: { $0.displayID == main }) else {
                    done.signal()
                    return
                }
                let cfg = SCStreamConfiguration()
                cfg.width = disp.width * 2
                cfg.height = disp.height * 2
                SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: disp, excludingWindows: []), configuration: cfg
                ) { img, _ in
                    if let img {
                        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(
                            to: outDir.appendingPathComponent(name))
                    }
                    done.signal()
                }
            }
            _ = done.wait(timeout: .now() + 6)
        }

        /// Waits for the window you asked for, and checks the workbench's promise for it: tile at the spot,
        /// real window on the hidden display, canvas still on screen, keyboard in the new window.
        func newTile(_ label: String, after: CGWindowID, spot: CGPoint, profile: String?, incognito: Bool) -> Tile? {
            guard wait(40, { self.v.tiles.contains { $0.key > after && $0.value.staged && self.v.focus === $0.value } })
            else {
                check(
                    "\(label): tile appears and its window reaches the hidden display", false,
                    "tiles \(ui { self.v.tiles.values.map { "\($0.id) staged=\($0.staged)" } })")
                if let t = ui({ self.v.tiles.first { $0.key > after }?.value }) { mine.append(t) }
                return nil
            }
            guard let t = ui({ self.v.tiles.filter { $0.key > after }.min { $0.key < $1.key }?.value }) else {
                check("\(label): tile remained available after appearing", false)
                return nil
            }
            mine.append(t)
            pause(0.8)
            let c = world(t)
            let f = ui { liveFrame(t.id) ?? .zero }
            let place = ui { self.v.place(t) ?? .zero }
            check(
                "\(label): tile appears at the asked spot", hypot(c.x - spot.x, c.y - spot.y) < 1,
                "window \(t.id) | asked \(Int(spot.x)),\(Int(spot.y)) | got \(Int(c.x)),\(Int(c.y))")
            check(
                "\(label): the real Chrome window is on the hidden display, at its place, not on your screen",
                near(f, place) && ui { self.v.stageBounds.contains(f) },
                "window \(Int(f.width))x\(Int(f.height))@\(Int(f.minX)),\(Int(f.minY)) | place \(Int(place.minX)),\(Int(place.minY))"
            )
            // The first window of a profile whose only window is your own, on the desktop, is born
            // there and the screen goes there for a moment. So the window must be on screen with the
            // keyboard at the latest 2.5 s after it opened, and the row says whether the canvas had
            // left. The "never left" check polls every 40 ms.
            let left = !canvasShown
            let there = wait(2.5) { self.canvasShown && self.ui { self.chromeFront } && self.focusedID() == t.id }
            check(
                "\(label): the canvas is on screen and the new window has the keyboard, at the latest 2.5 s after it opened",
                there,
                "the canvas had left: \(left) | canvas shown=\(canvasShown) | Chrome active=\(ui { self.chromeFront }) | Chrome's focused window=\(focusedID() ?? 0)"
            )
            _ = wait(3) { !self.title(t).isEmpty }
            let ttl = title(t)
            if incognito {
                check(
                    "\(label): it is an incognito window", ttl.localizedCaseInsensitiveContains("incognito"),
                    "title \"\(ttl)\"")
            } else if let profile, !ttl.isEmpty {
                check(
                    "\(label): it belongs to profile \(profile)",
                    profileIn(ttl) == profile && ui { t.profile } == profile,
                    "title \"\(ttl)\" | tile says \(ui { t.profile } ?? "none")")
            }
            return t
        }
        func open(_ label: String, _ profile: String?, _ incognito: Bool, _ spot: CGPoint) -> Tile? {
            guard !aborted else { return nil }
            let after = ui { max(self.v.lastMaxID, self.v.tiles.keys.max() ?? 0) }
            ui { self.v.openWindow(profile: profile, incognito: incognito, at: spot) }
            return newTile(label, after: after, spot: spot, profile: profile, incognito: incognito)
        }
        /// Opens the test page in the window that has the keyboard (Chrome opens a link from another app in
        /// its front window).
        func load(_ t: Tile, fixedTitle: Bool = false) -> Bool {
            let html =
                fixedTitle
                ? "<title>chukki reopen test</title>fixed title"
                : "<title>start</title><body style='margin:0;background:#024;color:#8cf;font:50px system-ui'><div id=o></div><script>let f=0,c=0,k=0,m=0,x=0,l=0;(function r(){f++;o.textContent=f;requestAnimationFrame(r)})();onmousedown=e=>{c++;x=e.clientX;document.body.style.background=c%2?'#402':'#024'};onmousemove=()=>m++;onkeydown=()=>k++;setInterval(()=>{document.title=`fps=${f-l} vis=${document.visibilityState} clicks=${c} moves=${m} keys=${k} x=${x}`;l=f},500)</script>"
            let page = outDir.appendingPathComponent("e2e-page.html")
            guard wait(3, { self.chromeFront && self.focusedID() == t.id }), mayType(),
                (try? html.write(to: page, atomically: true, encoding: .utf8)) != nil,
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID)
            else { return false }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.open([page], withApplicationAt: app, configuration: cfg)
            return wait(8) { self.title(t).hasPrefix(fixedTitle ? "chukki reopen" : "fps=") }
        }
        /// A real click on the tile's picture at u, v (0...1 from its top-left). Returns where that is in
        /// the real window, in points.
        func clickIn(_ t: Tile, _ u: CGFloat, _ vv: CGFloat) -> CGPoint {
            let r = ui { self.v.screenRect(t) }
            click(CGPoint(x: r.minX + u * r.width, y: r.minY + vv * r.height))
            return CGPoint(x: u * CanvasView.workSize.width, y: vv * CanvasView.workSize.height)
        }
        func leave(_ t: Tile) {  // out through the left edge
            let r = ui { self.v.place(t) ?? .zero }
            mouse(.mouseMoved, CGPoint(x: r.minX - 6, y: r.midY))
            pause(0.4)
        }

        func run() {
            log("E2E start")
            let ready = wait(15) { self.v.seeded && !self.v.places.isEmpty } && AXIsProcessTrusted() && chromePid != nil
            let sb = ui { self.v.stageBounds.each.first ?? .zero }
            check(
                "app ready: window list, Accessibility, hidden display, Chrome running", ready,
                "hidden display \(Int(sb.width))x\(Int(sb.height))@\(Int(sb.minX)),\(Int(sb.minY)) | \(ui { self.v.places.count }) places | Stage Manager on=\(UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false) | screens \(NSScreen.screens.count)"
            )
            guard ready, let pid = chromePid else { return done() }
            pause(1.5)
            ui { self.d.back() }
            guard wait(5, { NSApp.isActive && self.v.window!.isOnActiveSpace }) else {
                check("canvas is in front on its Space at the start", false)
                return done()
            }
            let yours = chromeWindows().subtracting(
                args.firstIndex(of: "--close").flatMap { $0 + 1 < args.count ? CGWindowID(args[$0 + 1]) : nil }.map {
                    [$0]
                } ?? [])
            let startPointer = pointer
            startMax = ui { self.v.lastMaxID }
            let profiles = ui { chromeProfiles(pid).map(\.name) }
            check(
                "Chrome's profiles are readable from its own Profiles menu", !profiles.isEmpty,
                "\(profiles.count): \(profiles)")

            // The workbench may hold your own windows already. The test works in an empty part of the
            // canvas, far below them.
            let yoursHere = ui { self.v.tiles.count }
            ui {
                if let all = self.v.allTiles {
                    self.v.cam.zoom(
                        about: CGPoint(x: self.v.bounds.midX, y: self.v.bounds.midY), by: 0.25 / self.v.cam.scale)
                    self.v.cam.look(at: CGPoint(x: all.midX, y: all.minY - 6000), in: self.v.bounds.size)
                    self.v.apply()
                }
            }
            pause(0.5)
            // A: the real path. Double-click empty canvas, take the first menu line with the keyboard.
            let spot = {
                self.ui { () -> (CGPoint, CGPoint, CGWindowID) in
                    let vp = CGPoint(x: self.v.bounds.midX + 150, y: self.v.bounds.midY - 60)
                    let s = self.v.window!.convertPoint(toScreen: self.v.convert(vp, to: nil))
                    return (CGPoint(x: s.x, y: self.top - s.y), self.v.cam.toWorld(vp), self.v.lastMaxID)
                }
            }
            var (p, w, after) = spot()
            if ui({ self.d.switchedStageManager }) { pause(7) }  // let macOS settle after the Stage Manager change
            var asked = false
            for _ in 0..<2 where !asked && !aborted {  // a click in another app closes the menu: one more try
                ui { self.d.back() }
                guard wait(10, { self.canvasOnTop(p) }) else { break }
                pause(1)
                // Read at the click: a pinch on the trackpad can move the view during the wait, and
                // a spot read earlier would be stale.
                (p, w, after) = spot()
                click(p, count: 2)
                pause(0.8)
                key(125)
                key(36)  // down arrow, return: a line of the menu
                asked = wait(3) { self.v.pendingSpot != nil || self.v.tiles.keys.contains { $0 > after } }
            }
            guard asked else {
                log(
                    "E2E VOID: the new-window menu closed twice with no pick; front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") (someone used the Mac)"
                )
                return cleanup(yours, startPointer)
            }
            pause(0.3)
            let pA = ui { self.v.pendingProfile }  // the profile that menu line names
            guard
                let a = newTile(
                    "A double-click + menu, profile \(pA ?? "?")", after: after, spot: w, profile: pA, incognito: false)
            else {
                key(53)
                return cleanup(yours, startPointer)
            }

            check(
                "A: typed text reaches the tile's window with the pointer still on the canvas (the test page loads)",
                load(a), "title \"\(title(a).prefix(50))\"")
            pause(1.2)
            var ttl = title(a)
            check(
                "A: Chrome's own title names the profile that was asked",
                profileIn(ttl) == pA && ui { a.profile } == pA,
                "title ends \"\(ttl.suffix(34))\" | tile says \(ui { a.profile } ?? "none")")
            check(
                "A: the page paints at full rate in place", num(ttl, "fps") >= full && ttl.contains("vis=visible"),
                "page says \"\(ttl.prefix(60))\" (it counts paints in 0.5 s: \(stageHz / 2) = \(stageHz) per second, the stage's rate)"
            )

            // In at 100%: a real click on the picture must be a click at the same point of the page,
            // and the real pointer must be in the real window.
            func inAt(_ label: String, _ u: CGFloat, _ vv: CGFloat) {
                let c0 = num(title(a), "clicks")
                let z = ui { self.v.cam.scale }
                let at = clickIn(a, u, vv)
                pause(1.3)
                let place = ui { self.v.place(a) ?? .zero }
                let pt = pointer
                let t1 = title(a)
                let okPointer = abs(pt.x - place.minX - at.x) < 4 && abs(pt.y - place.minY - at.y) < 4
                check(
                    "\(label): the pointer is in the tile and the page got the click at the same point",
                    ui { self.v.inside === a } && okPointer && num(t1, "clicks") == c0 + 1
                        && abs(num(t1, "x") - Int(at.x)) <= 3,
                    "zoom \(Int(z * 100))% | clicked tile point \(Int(at.x)),\(Int(at.y)) | pointer in window at \(Int(pt.x - place.minX)),\(Int(pt.y - place.minY)) | page: clicks \(c0) -> \(num(t1, "clicks")), x=\(num(t1, "x"))"
                )
            }
            func outCheck(_ label: String) {
                leave(a)
                let r = ui { self.v.screenRect(a) }
                let pt = pointer
                // goOut keeps the pointer 2 points inside the canvas window: a tile as wide as the
                // screen has its edge at 0
                let edge = max(r.minX - 4, (ui { self.v.window?.frame.minX } ?? 0) + 2)
                check(
                    "\(label): moving out of the tile puts the pointer back on the canvas at that edge",
                    ui { self.v.inside == nil } && abs(pt.x - edge) < 4 && abs(pt.y - r.midY) < 6
                        && !ui { self.v.stageBounds.contains(pt) },
                    "pointer \(Int(pt.x)),\(Int(pt.y)) | tile's left edge \(Int(r.minX)), middle \(Int(r.midY))")
            }
            ui {
                self.v.cam = self.v.tileView(a)
                self.v.cam.zoom(about: CGPoint(x: self.v.bounds.midX, y: self.v.bounds.midY), by: 0.9)
                self.v.apply()
            }  // 90%: at 100% it is focus mode, with no way out at the side
            pause(0.6)
            func zoom(_ z: CGFloat) {
                ui {
                    self.v.cam.zoom(
                        about: CGPoint(x: self.v.bounds.midX, y: self.v.bounds.midY), by: z / self.v.cam.scale)
                    self.v.apply()
                }
                pause(0.6)
            }
            inAt("in at fit zoom", 0.5, 0.6)
            // Inside: hover, clicks and keys are Chrome's own.
            ttl = title(a)
            let c1 = num(ttl, "clicks")
            let m1 = num(ttl, "moves")
            let k1 = num(ttl, "keys")
            let pt = pointer
            for i in 1...10 { mouse(.mouseMoved, CGPoint(x: pt.x + CGFloat(i) * 6, y: pt.y + CGFloat(i) * 3)) }
            let pt2 = CGPoint(x: pt.x + 60, y: pt.y + 30)
            for _ in 0..<2 {
                mouse(.leftMouseDown, pt2)
                mouse(.leftMouseUp, pt2)
                pause(0.15)
            }
            for _ in 0..<5 { key(0) }
            pause(1.2)
            ttl = title(a)
            check(
                "inside the tile: hover, 2 more clicks and 5 keys reach the page",
                num(ttl, "moves") > m1 && num(ttl, "clicks") == c1 + 2 && num(ttl, "keys") == k1 + 5,
                "page says \"\(ttl.prefix(70))\"")
            check("inside the tile: the canvas is still on your screen", canvasShown)
            // Chrome's menus past the window's edge: a right click 3% in from the right edge opens a
            // menu that reaches past it. The picture grows (reach), the spill layer shows it, the
            // window does not move; after Escape the picture is the window alone again. Skipped on the
            // last place of the stage: Chrome opens the menu to the left there.
            let pl = ui { self.v.place(a) ?? .zero }
            let edge = CGPoint(x: pl.minX + pl.width * 0.97, y: pl.midY)
            let fullW = Int(CanvasView.workSize.width * 2)
            let tMenu = CACurrentMediaTime()
            if pl.maxX + 340 < sb.maxX {
                mouse(.mouseMoved, edge)
                mouse(.rightMouseDown, edge, button: .right)
                mouse(.rightMouseUp, edge, button: .right)
                check(
                    "menu: a right click at the window's right edge grows the picture and the spill layer shows it",
                    wait(2) { a.reach != nil && self.v.spillOf === a },
                    "\(Int((CACurrentMediaTime() - tMenu) * 1000)) ms after the click | window \(Int(pl.width)) wide")
                check("menu: the window did not move", near(ui { liveFrame(a.id) ?? .zero }, pl))
                key(53)
                check(
                    "menu: Escape: the picture is the window alone again and the spill layer goes",
                    wait(2) { a.reach == nil && self.v.spill.isHidden && self.width(a) == fullW },
                    "picture \(width(a)) px wide, full size is \(fullW)")
            } else {
                log("E2E SKIP menu grow: no room right of the window on the stage")
            }
            proof("e2e-workbench.png")
            outCheck("out at fit zoom")
            let k2 = num(title(a), "keys")
            for _ in 0..<3 { key(0) }
            pause(1.2)
            check(
                "pointer back on the canvas: the tile keeps the keyboard, 3 keys reach its page",
                num(title(a), "keys") == k2 + 3 && !ui { self.v.stageBounds.contains(self.pointer) },
                "keys \(k2) -> \(num(title(a), "keys"))")
            // Out through the edge with no click, then back over the window: it goes straight in, with
            // no click in the page (backIn). Then out again for the steps below.
            let c3 = num(title(a), "clicks")
            let s3 = ui { self.v.screenRect(a) }
            mouse(.mouseMoved, CGPoint(x: s3.minX + 20, y: s3.midY))
            check(
                "back over the window with no click outside it: the pointer goes in, the page gets no click",
                wait(1.5) { self.v.inside === a } && num(title(a), "clicks") == c3,
                "clicks \(c3) -> \(num(title(a), "clicks"))")
            leave(a)
            // The pointer in the window, Settings over it: a move onto Settings must bring the pointer
            // out, onto Settings.
            _ = clickIn(a, 0.5, 0.6)
            pause(1.3)
            ui { SettingsWindow.show() }
            pause(0.8)
            if let sw = ui({
                NSApp.windows.first { $0 !== self.v.window && $0.isVisible && $0.styleMask.contains(.titled) }
            }) {
                let f = ui { sw.frame }
                let s = ui { self.v.screenRect(a) }
                let r = ui { self.v.place(a) ?? .zero }
                let z = ui { self.v.cam.scale }
                mouse(.mouseMoved, CGPoint(x: r.minX + (f.midX - s.minX) / z, y: r.minY + (top - f.midY - s.minY) / z))
                pause(0.4)
                let pt = pointer
                check(
                    "Settings over the window you work in: a move onto it brings the pointer out of the window, onto Settings",
                    ui { self.v.inside == nil } && abs(pt.x - f.midX) < 8 && abs(pt.y - (top - f.midY)) < 8,
                    "inside a window: \(ui { self.v.inside != nil }) | pointer \(Int(pt.x)),\(Int(pt.y)) | Settings' middle \(Int(f.midX)),\(Int(top - f.midY))"
                )
                ui { sw.close() }
                pause(0.4)
            } else {
                check("Settings over the window you work in: the Settings window opened", false)
            }
            // The same at 60% zoom: the picture is smaller, the point must still match.
            zoom(0.6)
            inAt("in at 60%", 0.25, 0.7)
            outCheck("out at 60%")
            // At any zoom a click is a click in the page, and the view stays.
            zoom(0.3)
            let c2 = num(title(a), "clicks")
            _ = clickIn(a, 0.5, 0.5)
            pause(1.5)
            check(
                "click at 30% zoom: the view stays, the pointer is in, the page gets the click",
                ui { self.v.inside === a && abs(self.v.cam.scale - 0.3) < 0.02 } && num(title(a), "clicks") > c2,
                "zoom now \(Int(ui { self.v.cam.scale } * 100))% | clicks \(c2) -> \(num(title(a), "clicks"))")
            leave(a)

            let sx = CanvasView.workSize.width + 60
            let sy = CanvasView.workSize.height + 120  // one tile and some air
            // B: another profile, beside A. Then: are both windows live at the same time?
            var b: Tile?
            let pB = profiles.first { $0 != pA } ?? pA
            if profiles.count > 1 {
                // The first window of a profile is the hard case: Chrome shows one of your own
                // windows of that profile on the way. The canvas must stay the front window of your
                // screen through all of it.
                let mid = CGPoint(x: CGDisplayBounds(CGMainDisplayID()).midX, y: top / 2)
                // The watch owns its counts and hands them over once, when asked to stop: no
                // variable is written by two threads at a time.
                let stop = DispatchSemaphore(value: 0)
                let watch = DispatchQueue(label: "e2e.watch")
                var looks = 0
                var away = 0
                let got: (Int, Int) -> Void = {
                    looks = $0
                    away = $1
                }
                watch.async {
                    var l = 0
                    var a = 0
                    while stop.wait(timeout: .now() + 0.04) == .timedOut {
                        l += 1
                        if !self.canvasOnTop(mid) { a += 1 }
                    }
                    got(l, a)
                }
                b = open("B other profile \(pB ?? "?")", pB, false, CGPoint(x: w.x + sx, y: w.y))
                pause(1.5)
                stop.signal()
                watch.sync {}
                check(
                    "B: the canvas stayed the front window of your screen while the first window of another profile opened",
                    away == 0 && looks > 20, "\(away) of \(looks) looks (every 40 ms) saw another window in front")
                if let b {
                    check(
                        "B: typed text reaches B, not A (the test page loads in B)", load(b),
                        "B \"\(title(b).prefix(30))\" | A \"\(title(a).prefix(30))\"")
                    fitMine()
                    pause(2.2)
                    let fa = num(title(a), "fps")
                    let fb = num(title(b), "fps")
                    check(
                        "2 windows are live at the same time (A does not have the keyboard)", fa >= full && fb >= full,
                        "A paints \(fa * 2) per second, B paints \(fb * 2) per second")
                    // Sharpness, read from the pictures themselves. Regression check: after a
                    // jump from the map the tile stayed at 1/8 size for over 60 s.
                    ui {
                        self.v.cam = self.v.tileView(a)
                        self.v.apply()
                    }
                    pause(2)  // A fills the screen, B is off screen and small
                    sharp("jump from the map to a window that is off screen", b) { self.v.jump(to: b) }
                    let n = ui {
                        self.v.renumber()
                        return a.number
                    }
                    if n <= 9 {
                        sharp("jump back by the key control-option-\(n)", a) { self.v.hotKey(10 + n) }
                        check(
                            "the jump key gave window A the keyboard and the view",
                            ui { self.v.focus === a && self.v.cam == self.v.tileView(a) }, "A is number \(n)")
                    } else {
                        sharp("jump back", a) { self.v.jump(to: a) }
                    }
                    ui {
                        self.v.cam.look(at: CGPoint(x: w.x, y: w.y + 9000), in: self.v.bounds.size)
                        self.v.apply()
                    }
                    pause(2.5)  // far away: both tiles are off screen and their pictures small
                    sharp("come back to a window that was off screen (its picture was \(width(a)) px wide)", a) {
                        self.v.cam = self.v.tileView(a)
                        self.v.apply()
                    }
                }
            } else {
                log("E2E SKIP second profile: Chrome has one profile")
            }

            // C: incognito. A second tab in it stays one tile. Closing it removes the tile.
            if let c = open("C incognito", pB, true, CGPoint(x: w.x, y: w.y - sy)) {
                let n0 = tabs(c)
                let pressed = wait(3, { self.focusedID() == c.id }) && file(.newTab)
                pause(1.5)
                let n1 = tabs(c)
                let count = ui { self.v.tiles.count }
                check(
                    "C: File > New tab adds a tab to the same window", pressed && n0 != nil && n1 == n0.map { $0 + 1 },
                    "tabs \(n0.map(String.init) ?? "?") -> \(n1.map(String.init) ?? "?")")
                pause(2.5)
                check(
                    "C: a window with 2 tabs is still one tile",
                    ui { self.v.tiles[c.id] != nil && self.v.tiles.count == count })
                ui { self.v.closeWindow(c) }
                check(
                    "C: the tile's close mark closes the Chrome window and the tile goes",
                    wait(8) { self.v.tiles[c.id] == nil })
            }

            // D: the same profile a second time. Close it, reopen it from Chrome: the tile comes back
            // at its spot, on the hidden display.
            reopen: if let dd = open(
                "D profile \(pB ?? "?") a second time", pB, false, CGPoint(x: w.x + sx, y: w.y - sy))
            {
                let was = world(dd)
                check("D: a page loads in D", load(dd, fixedTitle: true), "title \"\(title(dd).prefix(30))\"")
                pause(2.5)  // the app reads titles every 2 s
                check(
                    "D: closing the Chrome window removes its tile", close(dd) && wait(8) { self.v.tiles[dd.id] == nil }
                )
                // Chrome's reopen is per profile. Press it only while a test window of D's profile
                // has the keyboard: pressed from a window of the other profile, it reopened one of
                // the user's own closed tabs.
                guard let sib = b ?? (pB == pA ? a : nil) else {
                    log("E2E SKIP D reopen: no test window of profile \(pB ?? "?") is open")
                    break reopen
                }
                ui { self.v.focusOn(sib) }
                let after = ui { max(self.v.lastMaxID, self.v.tiles.keys.max() ?? 0) }
                let pressed = !aborted && wait(3) { self.focusedID() == sib.id } && file(.reopenClosed)
                if pressed, wait(25, { self.v.tiles.contains { $0.key > after && $0.value.staged } }) {
                    pause(2.5)
                    guard let r = ui({ self.v.tiles.filter { $0.key > after }.min { $0.key < $1.key }?.value }) else {
                        check("D: File > Re-open closed kept the tile alive", false)
                        break reopen
                    }
                    mine.append(r)
                    let now = world(r)
                    let f = ui { liveFrame(r.id) ?? .zero }
                    check(
                        "D: File > Re-open closed brings the tile back at its old spot, on the hidden display",
                        hypot(now.x - was.x, now.y - was.y) < 1 && ui { self.v.stageBounds.contains(f) },
                        "old \(Int(was.x)),\(Int(was.y)) | new \(Int(now.x)),\(Int(now.y)) | window \(r.id) at \(Int(f.minX)),\(Int(f.minY))"
                    )
                } else {
                    check(
                        "D: File > Re-open closed brings the tile back", false,
                        "menu pressed=\(pressed), no new window on the stage in 25 s")
                }
            }

            // Many windows at once: every one must keep painting while you work in another one.
            var live = [a] + (b.map { [$0] } ?? [])
            for (i, prof) in [pA, pB, pA, pB].prefix(max(0, ui { self.v.places.count } - yoursHere - 3)).enumerated()
            {  // one window per place on the hidden display
                if let t = open(
                    "extra window \(i + 1)", prof, false,
                    CGPoint(x: w.x + CGFloat(i % 2) * sx, y: w.y - 2 * sy - CGFloat(i / 2) * sy)), load(t)
                {
                    live.append(t)
                }
            }
            fitMine()
            pause(2.5)
            let rates = live.map { t -> String in
                let ttl = title(t)
                return
                    "\(t.id): \(num(ttl, "fps") * 2)/s \(ttl.contains("vis=visible") ? "visible" : "hidden") real \(ui { liveFrame(t.id).map { "\(Int($0.width))x\(Int($0.height))" } ?? "none" })"
            }
            check(
                "\(live.count) windows with the test page (\(ui { self.v.tiles.count }) tiles in all) paint at full rate at the same time",
                live.count >= 3 - min(yoursHere, 1) && live.allSatisfy { num(title($0), "fps") >= full },
                rates.joined(separator: " | "))
            let atPlace = ui {
                self.v.tiles.values.filter { t in
                    self.v.place(t).map { r in near(liveFrame(t.id) ?? .zero, r) } ?? false
                }.count
            }
            let all = ui { self.v.tiles.count }
            check(
                "every window in the workbench has its own place on the hidden display at full size",
                atPlace == all && ui { Set(self.v.tiles.values.map(\.slot)).count } == all,
                "\(atPlace) of \(all) windows at their place | \(ui { self.v.places.count }) places")
            proof("e2e-workbench-all.png")

            // Drag a tile with the real mouse: it moves, and that is not a click into it.
            ui { self.d.back() }
            fitMine()
            pause(0.8)
            let r = ui { self.v.screenRect(a) }
            let p0 = CGPoint(x: r.midX, y: r.midY)
            let w0 = world(a)
            let s = ui { self.v.cam.scale }
            // Command held: no guide or grid snap (Guides.swift), so the tile must follow the hand
            // exactly. At the test's zoom 40 world points of grid are about 8 screen points.
            mouse(.mouseMoved, p0)
            pause(0.1)
            mouse(.leftMouseDown, p0, flags: .maskCommand)
            for i in 1...8 {
                mouse(
                    .leftMouseDragged, CGPoint(x: p0.x + CGFloat(i) * 15, y: p0.y - CGFloat(i) * 8), flags: .maskCommand
                )
            }
            mouse(.leftMouseUp, CGPoint(x: p0.x + 120, y: p0.y - 64), flags: .maskCommand)
            pause(0.4)
            let w1 = world(a)
            check(
                "drag moves tile A with the pointer and does not go into it",
                abs((w1.x - w0.x) * s - 120) < 2 && abs((w1.y - w0.y) * s - 64) < 2 && ui { self.v.inside == nil },
                "moved \(Int((w1.x - w0.x) * s)),\(Int((w1.y - w0.y) * s))pt on screen, asked 120,64")
            check(
                "no Chrome window was on your real screen at the end",
                ui {
                    self.mine.allSatisfy { t in
                        self.v.tiles[t.id] == nil || self.v.stageBounds.contains(liveFrame(t.id) ?? .zero)
                    }
                })
            cleanup(yours, startPointer)
        }

        func cleanup(_ yours: Set<CGWindowID>, _ startPointer: CGPoint) {
            for t in mine where ui({ self.v.tiles[t.id] === t }) {
                if !close(t) { log("E2E note: could not close test window \(t.id)") }
                pause(0.6)
            }
            let clean = wait(10) { self.mine.allSatisfy { self.v.tiles[$0.id] == nil } }
            // Windows the test made that never became tiles: newer than the start, with a title only
            // the test or an empty window has.
            ui { self.d.back() }
            pause(1.2)
            if let pid = chromePid {
                let named = args.firstIndex(of: "--close").flatMap {
                    $0 + 1 < args.count ? CGWindowID(args[$0 + 1]) : nil
                }  // a stray from an earlier run, by number
                for (id, e) in ui({ axMap(pid) }) where (id > startMax && !yours.contains(id)) || id == named {
                    let ttl = ui { axString(e, kAXTitleAttribute) ?? "" }
                    guard
                        ["New Tab", "Untitled", "fps=", "chukki reopen", "New Incognito"].contains(where: ttl.hasPrefix)
                    else { continue }
                    var b: CFTypeRef?
                    if ui({ AXUIElementCopyAttributeValue(e, kAXCloseButtonAttribute as CFString, &b) }) == .success,
                        let btn = b, CFGetTypeID(btn) == AXUIElementGetTypeID()
                    {
                        log(
                            "E2E note: closed stray test window \(id): \(ui { AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) } == .success)"
                        )
                    }
                }
            }
            try? FileManager.default.removeItem(at: outDir.appendingPathComponent("e2e-page.html"))
            pause(1)
            let now = chromeWindows().filter { $0 > startMax }
            check(
                "cleanup: every test window closed", clean && now.subtracting(yours).isEmpty,
                "test windows left: \(now.subtracting(yours).sorted())")
            check(
                "your own Chrome windows are all still there", yours.isSubset(of: chromeWindows()),
                "\(yours.count) before, \(yours.intersection(chromeWindows()).count) of them now")
            CGWarpMouseCursorPosition(startPointer)
            done()
        }
        func done() {
            let real = ui { self.v.realClicks }
            if real > 0 { log("E2E VOID: \(real) clicks came from the real mouse during the test") }
            log("E2E DONE pass=\(pass) fail=\(fail)")
            ui { self.d.back() }
        }
    }
#endif
