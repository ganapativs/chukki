// Updates from GitHub, the app's only network request: once a day it asks which release is the newest. Update takes
// that release, checks that Chukki's own certificate signed it, and quits; a small script then puts it in this copy's
// place and opens it. The same certificate signs every release, so macOS keeps the two permissions. A file the app
// takes itself is not marked as downloaded, so macOS does not stop its first launch.
import AppKit
import Security

private let bundleSignLock = NSLock()
private nonisolated(unsafe) var cachedCurrentBundleSigned: Bool?

@MainActor final class Updates: ObservableObject {
    static let shared = Updates()
    enum State: Equatable { case idle, checking, newest, noAnswer, found(String), updating, failed }
    @Published private(set) var state = State.idle
    @Published private(set) var currentBundleSigned: Bool?
    private static var signCheckStarted = false
    nonisolated static let page = URL(string: "https://github.com/ganapativs/chukki/releases/latest")!
    /// Who may sign an update. A new certificate needs one release signed with the old one that names both.
    nonisolated static let rule =
        "identifier \"app.chukki.mac\" and certificate leaf = H\"00600f7c75cb0485fc4097cd5995ce1705627fcb\""
    private let net = URLSession(configuration: .ephemeral)  // no cookies, nothing kept on disk
    private var timer: Timer?

    /// Once a day, 30 s after a start at the earliest. The switch is read each time.
    func start() {
        let d = UserDefaults.standard
        warmSignatureCheck()
        let now = Copy.Pref.versionNumber
        // 1.1.0 kept no version, only the time it asked
        let was = d.string(forKey: "ranVersion") ?? (d.object(forKey: "updatesAt") == nil ? now : "1.1.0")
        d.set(now, forKey: "ranVersion")
        if Updates.newer(now, than: was) {
            log("update: was \(was), now \(now)")
            // the canvas is in full screen by then
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.canvas?.showToast(Copy.Update.done(now)) }
        }
        let look = { @MainActor [self] in
            guard Settings.shared.bool(.updates), d.double(forKey: "updatesAt") + 86400 < Date().timeIntervalSince1970
            else { return }
            await check()
            guard case .found(let v) = state else { return }
            canvas?.showToast(Copy.Update.out(v), action: Copy.Update.update) { self.install() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { Task { await look() } }
        timer = .scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in Task { await look() } }
        timer?.tolerance = 600
    }
    private var canvas: CanvasView? { (NSApp.delegate as? AppDelegate)?.canvas }

    func check() async {
        guard state != .checking, state != .updating else { return }
        state = .checking
        // the page of the newest release sends you on to .../releases/tag/v1.2.3
        var ask = URLRequest(url: Updates.page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        ask.httpMethod = "HEAD"
        guard let (_, reply) = try? await net.data(for: ask),
            let http = reply as? HTTPURLResponse, (200...399).contains(http.statusCode),
            let v = reply.url.flatMap(Updates.version)
        else {
            state = .noAnswer
            return log("update: no answer from GitHub")
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updatesAt")
        state = Updates.newer(v, than: Copy.Pref.versionNumber) ? .found(v) : .newest
        log("update: \(v) is the newest, this is \(Copy.Pref.versionNumber)")
    }

    func install() {
        guard case .found(let v) = state else { return }
        state = .updating
        canvas?.showToast(Copy.Update.note)
        Task {
            do {
                let app = Bundle.main.bundleURL
                let new = try await Updates.fetch(v, net)
                try Updates.swap(new, into: app, after: getpid())
                log("update: \(v) is checked, quitting")
                NSApp.terminate(nil)
                // still here: the quit was stopped, and the script gave up
                try await Task.sleep(for: .seconds(65))
                state = .found(v)
            } catch {
                log("update: not installed, \(error)")
                state = .failed
                canvas?.showToast(Copy.Update.failed, action: Copy.Update.get) { NSWorkspace.shared.open(Updates.page) }
            }
        }
    }

    nonisolated static func version(_ u: URL) -> String? {
        let t = u.lastPathComponent
        return u.host == "github.com" && t.wholeMatch(of: #/v\d+\.\d+\.\d+/#) != nil ? String(t.dropFirst()) : nil
    }
    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        guard a != "Development build", b != "Development build" else { return false }
        let pa = a.split(separator: ".").map { Int($0) }
        let pb = b.split(separator: ".").map { Int($0) }
        guard !pa.isEmpty, !pb.isEmpty, pa.allSatisfy({ $0 != nil }), pb.allSatisfy({ $0 != nil }) else { return false }
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let va = i < pa.count ? (pa[i] ?? 0) : 0
            let vb = i < pb.count ? (pb[i] ?? 0) : 0
            if va != vb { return va > vb }
        }
        return false
    }
    /// This release, unpacked and checked.
    nonisolated static func fetch(_ v: String, _ net: URLSession) async throws -> URL {
        let from = URL(string: "https://github.com/ganapativs/chukki/releases/download/v\(v)/Chukki.zip")!
        let (zip, reply) = try await net.download(from: from)
        defer { try? FileManager.default.removeItem(at: zip) }
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw Refused.noFile }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chukki-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var keepDir = false
        defer { if !keepDir { try? FileManager.default.removeItem(at: dir) } }
        let p = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", zip.path, dir.path])
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Refused.noFile }
        let app = dir.appendingPathComponent("Chukki.app")
        guard signed(app) else { throw Refused.signature }
        // the signature covers Info.plist: an old release under a new name is refused
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == v else { throw Refused.version }
        keepDir = true
        return app
    }
    enum Refused: Error { case noFile, signature, version, place }
    /// Cached signature status for the running bundle. Normally pre-warmed off the main thread by
    /// `warmSignatureCheck()`; if read synchronously before warming finishes, computes and caches the true value
    /// instead of returning a false negative.
    nonisolated static var isCurrentBundleSigned: Bool {
        bundleSignLock.lock()
        if let cached = cachedCurrentBundleSigned {
            bundleSignLock.unlock()
            return cached
        }
        bundleSignLock.unlock()
        let ok = Updates.signed(Bundle.main.bundleURL)
        bundleSignLock.lock()
        cachedCurrentBundleSigned = ok
        bundleSignLock.unlock()
        DispatchQueue.main.async {
            if Updates.shared.currentBundleSigned != ok {
                Updates.shared.currentBundleSigned = ok
            }
        }
        return ok
    }
    /// Computes the running bundle's code signature off the main thread once and publishes the result.
    func warmSignatureCheck() {
        bundleSignLock.lock()
        if let cached = cachedCurrentBundleSigned {
            bundleSignLock.unlock()
            if currentBundleSigned != cached { currentBundleSigned = cached }
            return
        }
        bundleSignLock.unlock()
        guard !Self.signCheckStarted else { return }
        Self.signCheckStarted = true
        let appURL = Bundle.main.bundleURL
        DispatchQueue.global(qos: .utility).async {
            let ok = Updates.signed(appURL)
            bundleSignLock.lock()
            cachedCurrentBundleSigned = ok
            bundleSignLock.unlock()
            DispatchQueue.main.async {
                Updates.shared.currentBundleSigned = ok
            }
        }
    }
    /// Whole, and signed with Chukki's certificate.
    nonisolated static func signed(_ app: URL) -> Bool {
        var code: SecStaticCode?
        var need: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess,
            SecRequirementCreateWithString(rule as CFString, [], &need) == errSecSuccess,
            let code, let need
        else { return false }
        return SecStaticCodeCheckValidity(
            code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), need) == errSecSuccess
    }
    /// $1 the app's process, $2 the new app, $3 the app, $4 the folder to clear. The kept copy goes only when the app is
    /// whole.
    nonisolated static let swapScript = """
        n=0
        while kill -0 "$1" 2>/dev/null; do
          n=$((n + 1)); [ $n -gt 300 ] && { rm -rf "$4"; exit 1; }
          sleep 0.2
        done
        sleep 3
        if ditto "$3" "$2.old"; then
          if rm -rf "$3/Contents.new" && ditto "$2/Contents" "$3/Contents.new" && rm -rf "$3/Contents" &&
            mv "$3/Contents.new" "$3/Contents" && codesign --verify --strict "$3"; then
            rm -rf "$2.old" "$4"
            open "$3"
          else
            rm -rf "$3/Contents.new"
            if codesign --verify --strict "$3"; then
              rm -rf "$2.old" "$4"
            else
              rm -rf "$3/Contents"
              ditto "$2.old/Contents" "$3/Contents" && rm -rf "$2.old" "$4"
            fi
            open "$3"
          fi
        else
          rm -rf "$2.old" "$4"
          open "$3"
        fi
        """
    /// A script that outlives the app: waits for its end (8 s of hidden displays, 60 s at most), copies over the bundle
    /// in place (a bundle moved away loses Accessibility) and opens it. A copy that went wrong is taken back.
    nonisolated static func swap(_ new: URL, into app: URL, after pid: pid_t) throws {
        // opened from the disk image or from Downloads: macOS runs it from a place nobody can write to
        guard FileManager.default.isWritableFile(atPath: app.path), !app.path.contains("/AppTranslocation/") else {
            throw Refused.place
        }
        let stageDir = new.deletingLastPathComponent().path
        try Process.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", swapScript, "update", String(pid), new.path, app.path, stageDir])
    }
}
