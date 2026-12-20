// Chukki: a workbench for Chrome windows on an endless canvas. The real Chrome windows live on a display you cannot
// see (the stage); each tile is the live picture of one window, and a click on it sends your real pointer and
// keyboard to that window, in place, at any zoom. No Chrome patch, extension or browser engine; two private macOS
// calls, no SIP change: CGVirtualDisplay (vd.h) and _AXUIElementGetWindow. Chukki: normal run. --hooks: normal run
// with the test hooks on: shot, settings and film requests are read, and run.log and pictures go beside the app.
// --e2e: end-to-end test with real Chrome windows and real mouse and key events, results to run.log (hooks on).
// Without --hooks or --e2e no request file is read, and run.log goes to ~/Library/Logs/Chukki (Support.swift).
// --selfcheck: (test copy) camera and level-of-detail maths, rows go to selfcheck.log so a build never moves the
// running app's run.log. --sweep: (test copy) closes test windows that a broken test run left open (rows go to
// sweep.log).
import AppKit

let started = Date()
let args = CommandLine.arguments
#if HOOKS
    if args.contains("--selfcheck") {
        signal(SIGTRAP) { _ in _exit(1) }
        selfCheck()
        exit(0)
    }  // a failed assert fails the build with no crash window
    // closes test windows that a broken run left open: Chrome windows on this Space whose title starts with the
    // test page's "fps="
    if hooks, args.contains("--sweep") {
        if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first?.processIdentifier {
            // --sweep <window number> ...: also the windows a run's NOTE names ("test windows still
            // open after a quit test"), and a file dialog a test left open on one (its Cancel).
            let ids = Set(args.compactMap { UInt32($0) })
            func all(_ e: AXUIElement, _ d: Int = 0) -> [AXUIElement] {
                d > 6 ? [] : [e] + axKids(e).flatMap { all($0, d + 1) }
            }
            for w in axWindows(pid) where axWindowID(w).map(ids.contains) == true {
                if let c = all(w).first(where: {
                    axString($0, kAXRoleAttribute) == kAXButtonRole && axString($0, kAXTitleAttribute) == "Cancel"
                }) {
                    log(
                        "sweep: Cancel on a dialog of window \(axWindowID(w) ?? 0): \(AXUIElementPerformAction(c, kAXPressAction as CFString) == .success)"
                    )
                    usleep(400_000)
                }
            }
            for w in axWindows(pid)
            where axString(w, kAXTitleAttribute)?.hasPrefix("fps=") == true || axWindowID(w).map(ids.contains) == true {
                var b: CFTypeRef?
                guard AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute as CFString, &b) == .success else {
                    continue
                }
                log(
                    "sweep: closed test window \(axWindowID(w) ?? 0): \(AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success)"
                )
            }
            sleep(1)
            log(
                "sweep: test windows left on this Space: \(axWindows(pid).filter { axString($0, kAXTitleAttribute)?.hasPrefix("fps=") == true }.count)"
            )
        }
        logQueue.sync {}
        exit(0)
    }
    if hooks, let i = args.firstIndex(of: "--frame"), args.count > i + 5,
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first?.processIdentifier
    {  // --frame <window number> <x> <y> <width> <height>: a test gives its own test window a place and a size
        let n = args[(i + 1)...].compactMap { Double($0) }
        if let w = axWindows(pid).first(where: { axWindowID($0).map(Double.init) == n[0] }) {
            var p = CGPoint(x: n[1], y: n[2])
            var z = CGSize(width: n[3], height: n[4])
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &z)!)
        }
        exit(0)
    }
#endif
let app = NSApplication.shared
// The hot keys' default follows VoiceOver at the first launch only, then stays: a later VoiceOver change must not
// move your keys.
if UserDefaults.standard.object(forKey: "hotKeyMods") == nil {
    UserDefaults.standard.set(Settings.defaults["hotKeyMods"], forKey: "hotKeyMods")
}
_ = stageHz  // first read here, on the main thread: it asks NSScreen for the canvas screen's rate
let delegate = AppDelegate()
delegate.e2e = hooks && args.contains("--e2e")
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
