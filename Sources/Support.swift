// Support: the test-hook switch, run.log, the slow-frame log, memory.
import AppKit

/// The test hooks (shot, settings and film requests) are on only with a test flag. Without a flag a request file
/// was read once a second in every run, so any process could get pictures of your pages through this app's Screen
/// Recording grant, or set a login item.
#if HOOKS
    func hooksOn(_ a: [String]) -> Bool { a.contains { ["--hooks", "--e2e", "--sweep"].contains($0) } }
    let hooks = hooksOn(CommandLine.arguments)
#else
    let hooks = false
#endif
/// Where run.log and every picture go. With a test flag: beside the app, where the scripts and E2E read them.
/// Without: ~/Library/Logs/Chukki, mode 0700, so no other account can read them or plant a link there (beside an
/// app in /Applications every admin account can write).
let outDir: URL = {
    if hooks { return Bundle.main.bundleURL.deletingLastPathComponent() }
    let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Chukki")
    let fm = FileManager.default
    try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // a folder made by an older build keeps its mode otherwise
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
    return d
}()
// the last run's log stays as run-prev.log: a restart (or a crash dialog's Reopen) no longer wipes what happened
// before it
let logURL: URL = {
    // --selfcheck and --sweep log to their own file: a build's self-check used to push the running app's log
    // into run-prev.log.
    let kind = ["selfcheck", "sweep"].first { CommandLine.arguments.contains("--" + $0) }
    let fm = FileManager.default
    let u = outDir.appendingPathComponent((kind ?? "run") + ".log")
    let prev = outDir.appendingPathComponent("run-prev.log")
    if kind == nil {
        try? fm.removeItem(at: prev)
        try? fm.moveItem(at: u, to: prev)
    } else {
        try? fm.removeItem(at: u)
    }
    return u
}()

/// Main-thread work over 4 ms is half a frame at 120 per second: the log names it, so a late frame has a cause.
func slow(_ what: String, _ t0: Double) {
    let ms = (CACurrentMediaTime() - t0) * 1000
    if ms > 4 { log(String(format: "slow: %@ %.1f ms on the main thread", what, ms)) }
}
/// Questions and orders to Chrome that need no answer on the main thread. Chrome answers on its own main thread:
/// while it is busy (a window opens), a question waits there.
let axQueue = DispatchQueue(label: "chukki.ax", qos: .userInteractive)
/// Who gets the keyboard: the raise, the front, and "is it focused". On axQueue they waited behind every move and
/// size of a window that opens, up to 1 s each.
let focusQueue = DispatchQueue(label: "chukki.focus", qos: .userInteractive)
#if HOOKS
    /// Every pass of the main run loop longer than 6 ms, also outside the tick (a late frame with no slow: row
    /// had no name).
    func watchPasses() {
        var t0 = 0.0
        let o = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { _, a in
            if a == .afterWaiting {
                t0 = CACurrentMediaTime()
            } else if t0 > 0 {
                let ms = (CACurrentMediaTime() - t0) * 1000
                t0 = 0
                if ms > 6 { log(String(format: "pass: %.1f ms on the main thread", ms)) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }
#endif
let logQueue = DispatchQueue(label: "chukki.log")  // file writes stay off the main thread: one cost a late frame
private var logHandle: FileHandle?
private var logBytes: UInt64 = 0

func log(_ s: String) {
    // Tests read times in ms (tests/screen.sh H1); a normal run keeps whole seconds.
    let line =
        hooks
        ? String(format: "%.3fs ", Date().timeIntervalSince(started)) + s + "\n"
        : "\(Int(Date().timeIntervalSince(started)))s \(s)\n"
    logQueue.async {
        let data = Data(line.utf8)
        if let h = logHandle, logBytes < 8_000_000 {
            h.write(data)
            logBytes += UInt64(data.count)
            return
        }
        try? logHandle?.close()
        logHandle = nil
        if logBytes >= 8_000_000 {
            let prev = outDir.appendingPathComponent("run-prev.log")
            try? FileManager.default.removeItem(at: prev)
            try? FileManager.default.moveItem(at: logURL, to: prev)
            logBytes = 0
        }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let h = try? FileHandle(forWritingTo: logURL) {
            logBytes = h.seekToEndOfFile()
            h.write(data)
            logBytes += UInt64(data.count)
            logHandle = h
        }
    }
}

/// The memory this app is charged for, as Activity Monitor shows it.
func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let ok = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n)
        }
    }
    return ok == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
}

/// The height of the menu-bar display, for flipping between AppKit and window-server points. NSScreen.screens[0]
/// traps when no display is up (a lid closing).
func mainTop() -> CGFloat { CGDisplayBounds(CGMainDisplayID()).height }
// AppKit's bottom-left screen rect to the top-left one of the window server
func flipY(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: mainTop() - r.maxY, width: r.width, height: r.height) }
// the sound looks: never in front of a jump's raise on axQueue
let mediaQueue = DispatchQueue(label: "media", qos: .utility)
