// Opt-in local Unix domain socket bridge for the companion MV3 Chrome extension (`extension/`).
// Zero network exposure, owner-only socket (0600), strict 2 MB payload bound, typed inbound/outbound protocol.
// When off or disconnected, Chukki degrades seamlessly to Accessibility + MediaRemote.
import AppKit
import Darwin
import Security

struct BridgeTabPayload: Codable, Equatable {
    let id: String
    let index: Int
    let title: String
    let url: String
    let active: Bool
    let audible: Bool
    let muted: Bool
    let favIconURL: String?
}

struct BridgeWindowPayload: Codable, Equatable {
    let id: Int
    let focused: Bool
    let title: String
    let tabs: [BridgeTabPayload]
}

enum BridgeInbound: Equatable {
    case hello(version: String, browser: String, token: String?)
    case snapshot([BridgeWindowPayload])
    case ack(id: String, ok: Bool, error: String?)
    case invalid(String)
}

enum BridgeOutbound: Equatable {
    case ping(id: String)
    case activateTab(id: String, tabId: String)
    case closeTab(id: String, tabId: String)
    case discardTab(id: String, tabId: String)
    case toggleMute(id: String, tabId: String)
    case newTab(id: String, url: String?, windowId: Int?)

    func jsonData() -> Data? {
        var obj: [String: Any]
        switch self {
        case .ping(let id): obj = ["type": "ping", "id": id]
        case .activateTab(let id, let tabId): obj = ["type": "activateTab", "id": id, "tabId": tabId]
        case .closeTab(let id, let tabId): obj = ["type": "closeTab", "id": id, "tabId": tabId]
        case .discardTab(let id, let tabId): obj = ["type": "discardTab", "id": id, "tabId": tabId]
        case .toggleMute(let id, let tabId): obj = ["type": "toggleMute", "id": id, "tabId": tabId]
        case .newTab(let id, let url, let windowId):
            obj = ["type": "newTab", "id": id]
            if let url { obj["url"] = url }
            if let windowId { obj["windowId"] = windowId }
        }
        return try? JSONSerialization.data(withJSONObject: obj)
    }
}

/// Parses one raw JSON payload at the trust boundary into a typed `BridgeInbound` value.
func parseBridgeInbound(_ data: Data) -> BridgeInbound {
    guard !data.isEmpty, data.count <= ExtensionBridge.maxPayloadBytes else {
        return .invalid("payload_size")
    }
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let type = obj["type"] as? String
    else { return .invalid("malformed_json") }
    switch type {
    case "hello":
        return .hello(
            version: obj["version"] as? String ?? "?",
            browser: obj["browser"] as? String ?? "chromium",
            token: obj["token"] as? String)
    case "ack":
        return .ack(
            id: obj["id"] as? String ?? "",
            ok: obj["ok"] as? Bool ?? false,
            error: obj["error"] as? String)
    case "snapshot":
        struct Envelope: Codable { let windows: [BridgeWindowPayload] }
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data) else {
            return .invalid("bad_snapshot")
        }
        return .snapshot(env.windows)
    default:
        return .invalid("unknown_type")
    }
}

/// Encodes a length-prefixed (uint32-LE) native-messaging frame.
func encodeBridgeFrame(_ payload: Data) -> Data {
    var len = UInt32(payload.count).littleEndian
    var out = Data(bytes: &len, count: 4)
    out.append(payload)
    return out
}

final class ExtensionBridge: ObservableObject {
    static let shared = ExtensionBridge()
    static let maxPayloadBytes = 2_000_000
    static let defaultSocketURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chukki", isDirectory: true)
        return dir.appendingPathComponent("bridge.sock")
    }()
    static let nativeHostManifestURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Google/Chrome/NativeMessagingHosts/app.chukki.bridge.json")
    }()
    /// Copy of the bundled MV3 extension kept outside the `.app` package so Chrome's Load Unpacked picker can select it.
    static let stagedExtensionURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chukki/extension", isDirectory: true)
    }()

    static func bundledExtensionURL() -> URL {
        Bundle.main.resourceURL?.appendingPathComponent("extension", isDirectory: true)
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/extension", isDirectory: true)
    }

    /// Mirrors the bundled MV3 extension files outside the opaque `.app` bundle and ensures the native host is executable.
    @discardableResult
    static func prepareExtensionFolder(
        from source: URL = bundledExtensionURL(), to destination: URL = stagedExtensionURL
    ) -> URL {
        let fm = FileManager.default
        let sourceManifest = source.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: sourceManifest.path) else { return source }
        let files = ["manifest.json", "background.js", "README.md", "host/chukki-bridge-host.py"]
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try fm.createDirectory(
                at: destination.appendingPathComponent("host", isDirectory: true), withIntermediateDirectories: true)
            for rel in files {
                let src = source.appendingPathComponent(rel)
                let dst = destination.appendingPathComponent(rel)
                guard fm.fileExists(atPath: src.path) else { continue }
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
            }
            let host = destination.appendingPathComponent("host/chukki-bridge-host.py")
            if fm.fileExists(atPath: host.path) {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: host.path)
            }
            return destination
        } catch {
            return source
        }
    }

    /// Brings Finder to the front cooperatively so reveals/opens leave a Full Screen canvas Space reliably.
    static func revealInFinder(_ url: URL, select: Bool = true) {
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        if let finder { NSApp.yieldActivation(to: finder) }
        if select {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            finder?.activate(options: .activateAllWindows)
        } else if let finderApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: finderApp, configuration: cfg)
        } else {
            NSWorkspace.shared.open(url)
        }
        // When Finder had zero windows open, it may create one a moment later without switching off a Full Screen Space.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard NSApp.isActive,
                let activeFinder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
                    .first,
                !activeFinder.isActive
            else { return }
            NSApp.yieldActivation(to: activeFinder)
            activeFinder.activate(options: .activateAllWindows)
        }
    }

    @Published private(set) var isRunning = false
    @Published private(set) var isConnected = false
    @Published private(set) var connectedTabCount = 0
    @Published private(set) var lastStatus = ""

    let socketURL: URL
    let tokenURL: URL
    private(set) var bridgeToken: String = ""
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private let queue = DispatchQueue(label: "chukki.bridge", qos: .utility)
    private let stateLock = NSLock()
    private var windows: [BridgeWindowPayload] = []
    private var serverFD: Int32 = -1
    private var clientFD: Int32 = -1
    private var clientAuthenticated = false  // under stateLock alongside connectedFlag
    private var connectedFlag = false  // under stateLock for thread-safe reads off main
    private var acceptSource: DispatchSourceRead?
    private var clientSource: DispatchSourceRead?
    private var readBuffer = Data()
    private var pendingWrites: [Data] = []  // queue-only outbound frame queue
    private var writeRetryScheduled = false
    private var cmdSeq = 0
    var onUpdate: (() -> Void)?

    init(socketURL: URL = ExtensionBridge.defaultSocketURL, tokenURL: URL? = nil) {
        self.socketURL = socketURL
        self.tokenURL = tokenURL ?? socketURL.deletingLastPathComponent().appendingPathComponent("bridge.token")
        queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
    }

    deinit { stop() }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255, using: &rng) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    func wireRegistry() {
        BrowserRegistry.externalTabsProvider = { [weak self] windowID, title in
            self?.tabs(forWindowID: windowID, title: title) ?? []
        }
        BrowserRegistry.externalTabActivator = { [weak self] tab in
            guard let self, tab.id.hasPrefix("ext:") else { return false }
            let rawID = String(tab.id.dropFirst(4))
            return self.activateTab(rawID)
        }
        BrowserRegistry.externalAudibleProvider = { [weak self] in
            self?.audibleTabs() ?? []
        }
        BrowserRegistry.externalBridgeConnected = { [weak self] in
            self?.isConnectedNow ?? false
        }
        BrowserRegistry.externalTabCloser = { [weak self] tab in
            guard let self, tab.id.hasPrefix("ext:") else { return false }
            let rawID = String(tab.id.dropFirst(4))
            return self.closeTab(rawID)
        }
        BrowserRegistry.externalTabDiscarder = { [weak self] tab in
            guard let self, tab.id.hasPrefix("ext:") else { return false }
            let rawID = String(tab.id.dropFirst(4))
            return self.discardTab(rawID)
        }
    }

    var isConnectedNow: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connectedFlag
    }

    private var isAuthenticatedNow: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return clientAuthenticated
    }

    func syncWithSetting() {
        if Settings.shared.bool(.extensionBridge) {
            wireRegistry()  // here, not on the bridge's queue: the main thread reads these
            startAsync()
        } else {
            stopAsync()
        }
    }

    func startAsync() {
        queue.async { [weak self] in _ = self?.startLocked() }
    }

    func stopAsync() {
        queue.async { [weak self] in self?.stopLocked() }
    }

    @discardableResult func start() -> Bool {
        wireRegistry()
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) {
            return startLocked()
        }
        return queue.sync { startLocked() }
    }

    private func startLocked() -> Bool {
        if serverFD >= 0 { return true }
        let dir = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let path = socketURL.path
        unlink(path)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = path.utf8CString
        guard utf8.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            publish(running: false, connected: false, count: 0, status: "Socket path too long")
            return false
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            publish(running: false, connected: false, count: 0, status: "Could not create socket")
            return false
        }
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: utf8.count) { dst in
                utf8.withUnsafeBufferPointer { src in memcpy(dst, src.baseAddress, utf8.count) }
            }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        guard bound == 0 else {
            close(fd)
            publish(running: false, connected: false, count: 0, status: "Could not bind socket")
            return false
        }
        chmod(path, 0o600)  // Owner-only local IPC
        let token = Self.generateToken()
        bridgeToken = token
        // Create token file directly with 0600 permissions so it is never briefly world-readable.
        let tmpToken = tokenURL.appendingPathExtension("tmp")
        unlink(tmpToken.path)
        guard
            FileManager.default.createFile(
                atPath: tmpToken.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]),
            rename(tmpToken.path, tokenURL.path) == 0
        else {
            unlink(tmpToken.path)
            close(fd)
            unlink(path)
            bridgeToken = ""
            publish(running: false, connected: false, count: 0, status: "Could not write bridge token")
            return false
        }
        guard listen(fd, 4) == 0 else {
            close(fd)
            unlink(path)
            unlink(tokenURL.path)
            bridgeToken = ""
            publish(running: false, connected: false, count: 0, status: "Could not listen on socket")
            return false
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        serverFD = fd
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptClient() }
        src.setCancelHandler { close(fd) }
        src.resume()
        acceptSource = src
        publish(running: true, connected: false, count: 0, status: "Waiting for Chrome extension")
        log("bridge: listening on \(socketURL.lastPathComponent)")
        return true
    }

    func stop() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) {
            stopLocked()
            return
        }
        queue.sync { stopLocked() }
    }

    private func stopLocked() {
        closeClientLocked()
        let oldAccept = acceptSource
        acceptSource = nil
        let oldServerFD = serverFD
        serverFD = -1
        if let oldAccept {
            oldAccept.cancel()
        } else if oldServerFD >= 0 {
            close(oldServerFD)
        }
        unlink(socketURL.path)
        unlink(tokenURL.path)
        bridgeToken = ""
        stateLock.lock()
        windows = []
        connectedFlag = false
        stateLock.unlock()
        publish(running: false, connected: false, count: 0, status: "Off")
    }

    private func acceptClient() {
        let fd = accept(serverFD, nil, nil)
        guard fd >= 0 else { return }
        // The token keeps out clients that cannot read Application Support. A process of the same user can read
        // it, and that user is trusted with the bridge like the rest of their account. One authenticated client
        // holds the socket until it closes; Chrome's host exits with the extension, so that frees it.
        if clientFD >= 0 && isAuthenticatedNow {
            log("bridge: rejecting new connection while authenticated client is active")
            close(fd)
            return
        }
        closeClientLocked()
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        clientFD = fd
        stateLock.lock()
        clientAuthenticated = false
        connectedFlag = false
        stateLock.unlock()
        readBuffer.removeAll(keepingCapacity: false)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.readClient() }
        src.setCancelHandler { close(fd) }
        src.resume()
        clientSource = src
        publish(running: true, connected: false, count: 0, status: "Authenticating")
    }

    private func closeClientLocked(publishStatus: String? = nil) {
        let oldSource = clientSource
        clientSource = nil
        let oldFD = clientFD
        clientFD = -1
        if let oldSource {
            oldSource.cancel()
        } else if oldFD >= 0 {
            close(oldFD)
        }
        stateLock.lock()
        clientAuthenticated = false
        connectedFlag = false
        windows = []
        stateLock.unlock()
        readBuffer.removeAll(keepingCapacity: false)
        pendingWrites.removeAll(keepingCapacity: false)
        writeRetryScheduled = false
        if let publishStatus {
            publish(running: serverFD >= 0, connected: false, count: 0, status: publishStatus)
        }
    }

    private func readClient() {
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while clientFD >= 0 {
            let n = read(clientFD, &chunk, chunk.count)
            if n > 0 {
                readBuffer.append(contentsOf: chunk[0..<n])
                drainBuffer()
            } else if n == 0 {
                closeClientLocked(publishStatus: "Waiting for Chrome extension")
                break
            } else {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK {
                    closeClientLocked(publishStatus: "Disconnected")
                }
                break
            }
        }
    }

    private func drainBuffer() {
        while readBuffer.count >= 4 {
            let size = readBuffer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
            if size == 0 || size > UInt32(ExtensionBridge.maxPayloadBytes) {
                log("bridge: dropping client for invalid frame size \(size)")
                closeClientLocked(publishStatus: "Disconnected")
                return
            }
            let total = 4 + Int(size)
            guard readBuffer.count >= total else { return }
            let payload = Data(readBuffer[readBuffer.startIndex + 4..<readBuffer.startIndex + total])
            readBuffer.removeFirst(total)
            if case .invalid(let reason) = handleRawFrame(payload, requireAuth: true),
                reason == "bad_token" || reason == "unauthenticated"
            {
                closeClientLocked(publishStatus: "Disconnected")
                return
            }
        }
    }

    /// Public boundary entry point so tests can validate framing, auth handshake, snapshot updates, and hostile inputs.
    @discardableResult func handleRawFrame(_ data: Data, requireAuth: Bool = false) -> BridgeInbound {
        let msg = parseBridgeInbound(data)
        switch msg {
        case .hello(let version, let browser, let token):
            if requireAuth {
                guard let token, Self.constantTimeEqual(token, bridgeToken) else {
                    log("bridge: rejected hello with invalid token")
                    return .invalid("bad_token")
                }
            }
            stateLock.lock()
            if requireAuth { clientAuthenticated = true }
            connectedFlag = true
            stateLock.unlock()
            // The extension learns that the app is here, and its next wait is short again.
            if requireAuth {
                _ = send(.ping(id: nextID()))
            }
            publish(
                running: serverFD >= 0, connected: true, count: nil, status: "Connected (\(browser) \(version))")
        case .snapshot(let wins):
            if requireAuth && !isAuthenticatedNow {
                log("bridge: rejected unauthenticated snapshot")
                return .invalid("unauthenticated")
            }
            let total = wins.reduce(0) { $0 + $1.tabs.count }
            stateLock.lock()
            windows = wins
            connectedFlag = true
            stateLock.unlock()
            publish(running: serverFD >= 0, connected: true, count: total, status: "\(total) tabs synced")
            if let cb = onUpdate { DispatchQueue.main.async(execute: cb) }
        case .ack:
            if requireAuth && !isAuthenticatedNow {
                return .invalid("unauthenticated")
            }
        case .invalid(let reason):
            log("bridge: rejected inbound frame (\(reason))")
        }
        return msg
    }

    private func send(_ cmd: BridgeOutbound) -> Bool {
        guard isAuthenticatedNow, let data = cmd.jsonData() else { return false }
        let frame = encodeBridgeFrame(data)
        queue.async { [weak self] in
            guard let self, self.clientFD >= 0, self.isAuthenticatedNow else { return }
            self.pendingWrites.append(frame)
            if !self.writeRetryScheduled { self.drainWritesLocked(retries: 0) }
        }
        return true
    }

    private func drainWritesLocked(retries: Int) {
        writeRetryScheduled = false
        guard clientFD >= 0, isAuthenticatedNow else {
            pendingWrites.removeAll(keepingCapacity: false)
            return
        }
        while !pendingWrites.isEmpty {
            let frame = pendingWrites[0]
            var written = 0
            let status: Int = frame.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                while written < frame.count {
                    let n = write(clientFD, base.advanced(by: written), frame.count - written)
                    if n > 0 {
                        written += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        return 1  // retry async
                    } else {
                        return -1
                    }
                }
                return 0
            }
            if status == 0 {
                pendingWrites.removeFirst()
            } else if status == 1 && retries < 20 {
                if written > 0 {
                    pendingWrites[0] = Data(frame.dropFirst(written))
                }
                writeRetryScheduled = true
                queue.asyncAfter(deadline: .now() + 0.002) { [weak self] in
                    self?.drainWritesLocked(retries: retries + 1)
                }
                return
            } else {
                closeClientLocked(publishStatus: "Disconnected")
                return
            }
        }
    }

    private func nextID() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        cmdSeq += 1
        return String(cmdSeq)
    }

    private func publish(running: Bool, connected: Bool, count: Int?, status: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isRunning = running
            self.isConnected = connected
            if let count { self.connectedTabCount = count }
            self.lastStatus = status
        }
    }

    /// Matches bridge tabs to a Chukki tile by an unambiguous title match. Chrome's window ids (chrome.windows) and
    /// the Mac's CGWindowIDs are unrelated numbers, so the title is the only link. An empty or shared title matches
    /// nothing, and the caller falls back to AX.
    func tabs(forWindowID windowID: CGWindowID, title: String) -> [BrowserTab] {
        stateLock.lock()
        let snapshot = windows
        stateLock.unlock()
        guard !snapshot.isEmpty else { return [] }
        let lowTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowTitle.isEmpty else { return [] }
        let byTitle = snapshot.filter { w in
            let wt = w.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !wt.isEmpty && (lowTitle == wt || lowTitle.contains(wt) || wt.contains(lowTitle))
        }
        guard byTitle.count == 1 else { return [] }
        let win = byTitle[0]
        return win.tabs.map { t in
            BrowserTab(
                id: "ext:\(t.id)", windowID: windowID, index: t.index, title: t.title, url: t.url,
                active: t.active, audible: t.audible, muted: t.muted, favIconURL: t.favIconURL)
        }
    }

    /// Returns all currently audible tabs reported by the extension (zero AX tree walks).
    func audibleTabs() -> [BrowserTab] {
        stateLock.lock()
        let snapshot = windows
        stateLock.unlock()
        return snapshot.flatMap { w in
            w.tabs.filter(\.audible).map { t in
                BrowserTab(
                    id: "ext:\(t.id)", windowID: CGWindowID(clamping: max(0, w.id)), index: t.index, title: t.title,
                    url: t.url,
                    active: t.active, audible: true, muted: t.muted, favIconURL: t.favIconURL)
            }
        }
    }

    /// Compact signature of unmuted audible tabs so snapshot pushes only wake media reconciliation when audio changes.
    func audibleSignature() -> String {
        stateLock.lock()
        let snapshot = windows
        stateLock.unlock()
        var parts: [String] = []
        for w in snapshot {
            for t in w.tabs where t.audible && !t.muted {
                parts.append("\(w.id):\(t.id):\(t.active ? 1 : 0):\(t.title)")
            }
        }
        return parts.joined(separator: "\n")
    }

    func allTabsSnapshot() -> [BridgeWindowPayload] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return windows
    }

    @discardableResult func activateTab(_ tabID: String) -> Bool {
        send(.activateTab(id: nextID(), tabId: tabID))
    }
    @discardableResult func toggleMute(_ tabID: String) -> Bool {
        send(.toggleMute(id: nextID(), tabId: tabID))
    }
    @discardableResult func closeTab(_ tabID: String) -> Bool {
        send(.closeTab(id: nextID(), tabId: tabID))
    }
    @discardableResult func discardTab(_ tabID: String) -> Bool {
        send(.discardTab(id: nextID(), tabId: tabID))
    }

    /// Writes the Google Chrome native messaging host manifest pointing to `extension/host/chukki-bridge-host.py`.
    static func installNativeHostManifest(
        at url: URL = nativeHostManifestURL,
        hostScriptPath: String? = nil,
        allowedOrigins: [String]
    ) -> Result<URL, Error> {
        let placeholder = "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"
        let originRegex = try? NSRegularExpression(pattern: #"^chrome-extension://[a-p]{32}/$"#)
        let cleanOrigins = allowedOrigins.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { s in
            guard s != placeholder, let originRegex else { return false }
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            return originRegex.firstMatch(in: s, range: range) != nil
        }
        guard !cleanOrigins.isEmpty else {
            return .failure(
                NSError(
                    domain: "app.chukki.bridge", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Provide your loaded Google Chrome extension ID origin."]))
        }
        let host: String = {
            if let hostScriptPath { return hostScriptPath }
            let staged = prepareExtensionFolder().appendingPathComponent("host/chukki-bridge-host.py")
            if FileManager.default.fileExists(atPath: staged.path) { return staged.path }
            return bundledExtensionURL().appendingPathComponent("host/chukki-bridge-host.py").path
        }()
        let manifest: [String: Any] = [
            "name": "app.chukki.bridge",
            "description": "Chukki optional native messaging bridge",
            "path": host,
            "type": "stdio",
            "allowed_origins": cleanOrigins,
        ]
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            return .success(url)
        } catch {
            return .failure(error)
        }
    }
}
