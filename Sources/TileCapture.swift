// TileCapture: instant tooltip-proof window screenshots and zero-extra-stream VideoToolbox H.264 recordings.
import AVFoundation
import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum CaptureKind: String {
    case screenshot
    case recording

    var ext: String { self == .screenshot ? "png" : "mp4" }
    var label: String { self == .screenshot ? "Screenshot" : "Recording" }
}

/// Returns the 1-based `screencapture -D` display index for `targetID`, rejecting virtual stage displays (`0x7AB`).
func realCaptureDisplayIndex(
    activeDisplayIDs: [CGDirectDisplayID], targetID: CGDirectDisplayID,
    vendorOf: (CGDirectDisplayID) -> UInt32 = CGDisplayVendorNumber
) -> Int? {
    guard vendorOf(targetID) != 0x7AB else { return nil }
    guard let idx = activeDisplayIDs.firstIndex(of: targetID) else { return nil }
    return idx + 1
}

/// Pure filename sanitizer and generator for saved screenshots and recordings.
enum CaptureNaming {
    static func makeFilename(title: String, kind: CaptureKind, date: Date = Date()) -> String {
        let cleaned = sanitize(title)
        let stem = cleaned.isEmpty ? "Window" : cleaned
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Chukki - \(stem) - \(fmt.string(from: date)).\(kind.ext)"
    }

    static func sanitize(_ raw: String) -> String {
        let stripped = raw.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar) || scalar == "/" || scalar == ":" || scalar == "\\" {
                return " "
            }
            return Character(scalar)
        }
        let collapsed = String(stripped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard collapsed.count > 60 else { return collapsed }
        return String(collapsed.prefix(60)).trimmingCharacters(in: .whitespaces)
    }
}

/// Pure filesystem helpers for default folders, unique naming, and free-space safety checks.
enum CaptureStorage {
    static let minFreeBytes: Int64 = 500 * 1024 * 1024

    static func configuredDirectory(_ settings: Settings = .shared) -> URL? {
        let raw = settings.string(.captureFolder).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue,
            FileManager.default.isWritableFile(atPath: expanded)
        else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    static func quickFolderURL(_ id: String) -> URL {
        let fm = FileManager.default
        switch id {
        case "desktop":
            return fm.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop", isDirectory: true)
        case "downloads":
            return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
        default:
            let pictures =
                fm.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures", isDirectory: true)
            let dir = pictures.appendingPathComponent("Chukki", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
    }

    static func displayName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Copy.Capture.askEveryTime }
        let home = NSHomeDirectory()
        if trimmed == home + "/Desktop" { return "Desktop" }
        if trimmed == home + "/Downloads" { return "Downloads" }
        if trimmed == home + "/Pictures/Chukki" { return "Pictures / Chukki" }
        return (trimmed as NSString).lastPathComponent
    }

    static func uniqueURL(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(filename)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var index = 2
        while index < 10_000 {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let next = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: next.path) { return next }
            index += 1
        }
        return directory.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)"))
    }

    static func hasEnoughDiskSpace(at url: URL, minBytes: Int64 = minFreeBytes) -> Bool {
        let target = url.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
            let available = values.volumeAvailableCapacityForImportantUsage
        else { return true }
        return available >= minBytes
    }

    static func moveAtomically(from tempURL: URL, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        do {
            try fm.moveItem(at: tempURL, to: destination)
        } catch {
            try fm.copyItem(at: tempURL, to: destination)
            try? fm.removeItem(at: tempURL)
        }
    }

    static func formattedBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: max(0, bytes))
    }

    static func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// Hardware-accelerated single-stream H.264 `.mp4` recorder fed directly by `Tile.recordingSink`.
final class TileVideoRecorder {
    let tileID: CGWindowID
    let targetTitle: String
    let targetFPS: Int
    let tempURL: URL

    private let queue = DispatchQueue(label: "chukki.capture.video", qos: .userInitiated)
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var width = 0
    private var height = 0

    private let stateLock = NSLock()
    private var _paused = false
    private var _finishing = false
    private var sessionStartPTS: CMTime = .invalid
    private var pausedAtPTS: CMTime = .invalid
    private var totalPausedDuration: CMTime = .zero
    private var lastWrittenPTS: CMTime = .invalid
    private var lastAcceptedHost: Double = 0
    private var recordedSeconds: TimeInterval = 0
    private var activeSegmentStartHost: Double = 0
    private var frameCount = 0

    private var diskCheckTimer: DispatchSourceTimer?
    var onLowDisk: (() -> Void)?

    init(tileID: CGWindowID, title: String, fps: Int) {
        self.tileID = tileID
        self.targetTitle = title
        self.targetFPS = fps == 30 ? 30 : 60
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("chukki-rec-\(tileID)-\(UUID().uuidString).mp4")
        self.tempURL = tmp
        self.activeSegmentStartHost = CACurrentMediaTime()
        startDiskGuard()
    }

    deinit {
        diskCheckTimer?.cancel()
    }

    var isPaused: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _paused
    }

    var elapsedSeconds: TimeInterval {
        stateLock.lock()
        defer { stateLock.unlock() }
        if _paused || _finishing { return recordedSeconds }
        return recordedSeconds + max(0, CACurrentMediaTime() - activeSegmentStartHost)
    }

    var writtenFrames: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return frameCount
    }

    func togglePause() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !_finishing else { return _paused }
        let now = CACurrentMediaTime()
        if _paused {
            _paused = false
            activeSegmentStartHost = now
        } else {
            recordedSeconds += max(0, now - activeSegmentStartHost)
            _paused = true
        }
        return _paused
    }

    func append(pixelBuffer pb: CVPixelBuffer, pts: CMTime, size: CGSize) {
        stateLock.lock()
        guard !_finishing else {
            stateLock.unlock()
            return
        }
        if _paused {
            if !pausedAtPTS.isValid { pausedAtPTS = pts }
            stateLock.unlock()
            return
        }
        if pausedAtPTS.isValid {
            let delta = CMTimeSubtract(pts, pausedAtPTS)
            if delta.seconds > 0 {
                totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
            }
            pausedAtPTS = .invalid
        }
        let now = CACurrentMediaTime()
        let minStep = 1.0 / Double(targetFPS) * 0.90
        if lastAcceptedHost > 0 && now - lastAcceptedHost < minStep {
            stateLock.unlock()
            return
        }
        lastAcceptedHost = now
        let adjustedOffset = totalPausedDuration
        stateLock.unlock()

        let w = max(2, (Int(size.width) / 2) * 2)
        let h = max(2, (Int(size.height) / 2) * 2)
        // Retain pixel buffer across the async hop onto our serial writer queue.
        let retained = pb
        queue.async { [weak self] in
            self?.writeFrame(retained, rawPTS: pts, pausedOffset: adjustedOffset, width: w, height: h)
        }
    }

    private func ensureWriter(width w: Int, height h: Int, firstPTS: CMTime) -> Bool {
        if let writer { return writer.status == .writing }
        try? FileManager.default.removeItem(at: tempURL)
        guard let wtr = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4) else { return false }
        let bitrate = max(2_500_000, min(18_000_000, Int(Double(w * h) * (targetFPS == 60 ? 2.4 : 1.5))))
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: targetFPS,
            AVVideoMaxKeyFrameIntervalKey: targetFPS * 2,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: compression,
        ]
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        inp.expectsMediaDataInRealTime = true
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let adp = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: inp, sourcePixelBufferAttributes: attrs)
        guard wtr.canAdd(inp) else { return false }
        wtr.add(inp)
        guard wtr.startWriting() else { return false }
        wtr.startSession(atSourceTime: firstPTS)
        writer = wtr
        input = inp
        adaptor = adp
        width = w
        height = h
        stateLock.lock()
        sessionStartPTS = firstPTS
        stateLock.unlock()
        return true
    }

    private func writeFrame(_ pb: CVPixelBuffer, rawPTS: CMTime, pausedOffset: CMTime, width w: Int, height h: Int) {
        stateLock.lock()
        let finishing = _finishing
        let start = sessionStartPTS
        stateLock.unlock()
        guard !finishing else { return }

        let rebased = start.isValid ? CMTimeSubtract(rawPTS, pausedOffset) : rawPTS
        guard rebased.isValid, rebased.seconds.isFinite else { return }
        if !ensureWriter(width: w, height: h, firstPTS: rebased) { return }
        guard let input, let adaptor, input.isReadyForMoreMediaData else { return }

        var pts = rebased
        stateLock.lock()
        if lastWrittenPTS.isValid, pts <= lastWrittenPTS {
            pts = CMTimeAdd(lastWrittenPTS, CMTime(value: 1, timescale: CMTimeScale(max(targetFPS, 30))))
        }
        stateLock.unlock()

        if adaptor.append(pb, withPresentationTime: pts) {
            stateLock.lock()
            lastWrittenPTS = pts
            frameCount += 1
            stateLock.unlock()
        }
    }

    func finish(
        completion: @escaping (Result<(url: URL, duration: TimeInterval, size: CGSize, bytes: Int64), Error>) -> Void
    ) {
        diskCheckTimer?.cancel()
        diskCheckTimer = nil
        stateLock.lock()
        if _finishing {
            stateLock.unlock()
            return
        }
        if !_paused {
            recordedSeconds += max(0, CACurrentMediaTime() - activeSegmentStartHost)
        }
        _finishing = true
        let duration = max(recordedSeconds, 0)
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            guard let writer = self.writer, let input = self.input else {
                try? FileManager.default.removeItem(at: self.tempURL)
                let err = NSError(
                    domain: "app.chukki.capture", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: Copy.Capture.emptyRecording])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            if writer.status == .writing {
                input.markAsFinished()
                let sem = DispatchSemaphore(value: 0)
                writer.finishWriting { sem.signal() }
                _ = sem.wait(timeout: .now() + 5)
            }
            if writer.status == .completed {
                let attrs = try? FileManager.default.attributesOfItem(atPath: self.tempURL.path)
                let bytes = (attrs?[.size] as? Int64) ?? 0
                let result = (
                    url: self.tempURL, duration: duration, size: CGSize(width: self.width, height: self.height),
                    bytes: bytes
                )
                DispatchQueue.main.async { completion(.success(result)) }
            } else {
                let err =
                    writer.error
                    ?? NSError(
                        domain: "app.chukki.capture", code: 2,
                        userInfo: [NSLocalizedDescriptionKey: Copy.Capture.recordingFailed])
                try? FileManager.default.removeItem(at: self.tempURL)
                DispatchQueue.main.async { completion(.failure(err)) }
            }
        }
    }

    private func startDiskGuard() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if !CaptureStorage.hasEnoughDiskSpace(at: self.tempURL) {
                DispatchQueue.main.async { [weak self] in self?.onLowDisk?() }
            }
        }
        timer.resume()
        diskCheckTimer = timer
    }
}

/// Pending captured item displayed in the bottom-right Floating Capture Card (and optional Save Popover).
final class CaptureArtifact {
    let kind: CaptureKind
    let filename: String
    let title: String
    let pixelSize: CGSize
    let duration: TimeInterval
    let thumbnail: NSImage?
    var fileURL: URL
    var isTemporary: Bool
    var bytes: Int64
    var copiedToClipboard: Bool

    init(
        kind: CaptureKind, filename: String, title: String, pixelSize: CGSize, duration: TimeInterval = 0,
        thumbnail: NSImage?, fileURL: URL, isTemporary: Bool, bytes: Int64, copiedToClipboard: Bool
    ) {
        self.kind = kind
        self.filename = filename
        self.title = title
        self.pixelSize = pixelSize
        self.duration = duration
        self.thumbnail = thumbnail
        self.fileURL = fileURL
        self.isTemporary = isTemporary
        self.bytes = bytes
        self.copiedToClipboard = copiedToClipboard
    }
}

/// Draggable preview thumbnail so captures can drop directly onto another canvas window, Slack, GitHub, or Finder.
final class CaptureThumbView: NSImageView, NSDraggingSource {
    var fileURLProvider: (() -> URL?)?
    weak var artifact: CaptureArtifact?

    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        [.copy]
    }

    override func mouseDown(with event: NSEvent) {
        guard let url = fileURLProvider?(), FileManager.default.fileExists(atPath: url.path) else {
            return super.mouseDown(with: event)
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
}

/// Bottom-right Floating Capture Card with optional non-blocking Save Popover when no default folder is set.
final class CaptureCardOverlay: NSView {
    let artifact: CaptureArtifact
    let needsFolderChoice: Bool
    var onChooseFolder: ((URL, Bool) -> Void)?
    var onCopy: (() -> Void)?
    var onCopyText: (() -> Void)?
    var onReveal: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var dismissTimer: Timer?
    private var hovered = false
    private let statusLabel = NSTextField(labelWithString: "")
    private var rememberCheck: NSButton?
    private var cardView: NSView!
    private var popoverView: NSView?
    private var thumbView: CaptureThumbView!
    private var titleField: NSTextField!
    private var subField: NSTextField!
    private var popoverTitle: NSTextField?
    private var popoverSub: NSTextField?
    private var actionButtons: [(button: Press, primary: Bool)] = []

    init(artifact: CaptureArtifact, needsFolderChoice: Bool, light: Bool) {
        self.artifact = artifact
        self.needsFolderChoice = needsFolderChoice
        let cardH: CGFloat = 104
        let popH: CGFloat = needsFolderChoice ? 168 : 0
        let gap: CGFloat = needsFolderChoice ? 8 : 0
        let width: CGFloat = 304
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: cardH + gap + popH))
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityRole(.group)

        let hudFill = Tokens.hudFill(light: light, alphaLight: 0.96, alphaDark: 0.94)
        let border =
            (light
            ? NSColor(white: 0, alpha: highContrast ? 0.34 : 0.14)
            : NSColor(white: 1, alpha: highContrast ? 0.36 : 0.16))
            .cgColor
        let inkPrimary = light ? NSColor(white: 0.08, alpha: 0.94) : NSColor(white: 1, alpha: 0.93)
        let inkSecondary = light ? NSColor(white: 0.12, alpha: 0.72) : NSColor(white: 1, alpha: 0.68)
        let accentInk = Tokens.semanticText(named: "Mint", light: light)

        func makeBox(frame: NSRect) -> NSView {
            let box = NSView(frame: frame)
            box.wantsLayer = true
            box.layer?.cornerRadius = Tokens.Radius.switcher
            box.layer?.cornerCurve = .continuous
            box.layer?.backgroundColor = hudFill.cgColor
            box.layer?.borderWidth = 1
            box.layer?.borderColor = border
            box.layer?.shadowColor = NSColor.black.cgColor
            box.layer?.shadowOpacity = light ? 0.16 : 0.45
            box.layer?.shadowRadius = 18
            box.layer?.shadowOffset = CGSize(width: 0, height: -6)
            return box
        }

        // Main capture card
        let card = makeBox(frame: NSRect(x: 0, y: 0, width: width, height: cardH))
        addSubview(card)
        cardView = card

        let thumb = CaptureThumbView(frame: NSRect(x: 10, y: 42, width: 78, height: 52))
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 7
        thumb.layer?.cornerCurve = .continuous
        thumb.layer?.masksToBounds = true
        thumb.layer?.borderWidth = 1
        thumb.layer?.borderColor = border
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.image = artifact.thumbnail
        thumb.artifact = artifact
        thumb.fileURLProvider = { [weak self] in self?.artifact.fileURL }
        thumb.toolTip = Copy.Capture.dragHint
        thumb.setAccessibilityLabel("\(artifact.title) preview")
        card.addSubview(thumb)
        thumbView = thumb

        if artifact.kind == .recording {
            let badge = NSTextField(labelWithString: CaptureStorage.formattedDuration(artifact.duration))
            badge.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            badge.textColor = .white
            badge.wantsLayer = true
            badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
            badge.layer?.cornerRadius = 4
            badge.alignment = .center
            let bw = min(thumb.bounds.width - 8, max(40, badge.fittingSize.width.rounded(.up) + 8))
            badge.frame = NSRect(x: thumb.bounds.width - bw - 4, y: 4, width: bw, height: 14)
            thumb.addSubview(badge)
        }

        let titleField = NSTextField(labelWithString: artifact.title)
        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = inkPrimary
        titleField.lineBreakMode = .byTruncatingTail
        titleField.frame = NSRect(x: 98, y: 74, width: width - 110, height: 17)
        card.addSubview(titleField)
        self.titleField = titleField

        let dims =
            artifact.pixelSize.width > 0
            ? "\(Int(artifact.pixelSize.width)) x \(Int(artifact.pixelSize.height))"
            : artifact.kind.label
        let subText =
            artifact.kind == .recording
            ? "\(dims) \u{00B7} \(CaptureStorage.formattedBytes(artifact.bytes))"
            : "\(dims) \u{00B7} PNG"
        let subField = NSTextField(labelWithString: subText)
        subField.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        subField.textColor = inkSecondary
        subField.lineBreakMode = .byTruncatingTail
        subField.frame = NSRect(x: 98, y: 58, width: width - 110, height: 15)
        card.addSubview(subField)
        self.subField = subField

        statusLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        statusLabel.textColor = accentInk
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.stringValue =
            needsFolderChoice
            ? Copy.Capture.waitingFolder
            : (artifact.copiedToClipboard ? Copy.Capture.savedAndCopied : Copy.Capture.saved)
        statusLabel.frame = NSRect(x: 98, y: 42, width: width - 110, height: 15)
        card.addSubview(statusLabel)

        let btnY: CGFloat = 10
        let specs: [(title: String, frame: NSRect, tip: String?, action: () -> Void)] =
            artifact.kind == .screenshot
            ? [
                (
                    Copy.Capture.copy, NSRect(x: 10, y: btnY, width: 58, height: 24), "Copy image",
                    { [weak self] in
                        self?.onCopy?()
                        self?.setStatus(Copy.Capture.copied)
                    }
                ),
                (
                    Copy.Context.copyText, NSRect(x: 74, y: btnY, width: 84, height: 24),
                    Copy.tip(Copy.Context.copyText, "ocrWindow"),
                    { [weak self] in self?.onCopyText?() }
                ),
                (
                    Copy.Capture.reveal, NSRect(x: 164, y: btnY, width: 66, height: 24), nil,
                    { [weak self] in self?.onReveal?() }
                ),
                (
                    Copy.Capture.done, NSRect(x: 236, y: btnY, width: 58, height: 24), nil,
                    { [weak self] in self?.onDismiss?() }
                ),
            ]
            : {
                let btnW: CGFloat = (width - 20 - 12) / 3
                return [
                    (
                        Copy.Capture.copyFile, NSRect(x: 10, y: btnY, width: btnW, height: 24), nil,
                        { [weak self] in
                            self?.onCopy?()
                            self?.setStatus(Copy.Capture.copied)
                        }
                    ),
                    (
                        Copy.Capture.reveal, NSRect(x: 10 + btnW + 6, y: btnY, width: btnW, height: 24), nil,
                        { [weak self] in self?.onReveal?() }
                    ),
                    (
                        Copy.Capture.done, NSRect(x: 10 + (btnW + 6) * 2, y: btnY, width: btnW, height: 24), nil,
                        { [weak self] in self?.onDismiss?() }
                    ),
                ]
            }()
        for spec in specs {
            let b = makeActionButton(
                title: spec.title, frame: spec.frame, primary: false, light: light, action: spec.action)
            b.toolTip = spec.tip
            card.addSubview(b)
        }

        // Optional attached Save Popover when no default save folder is configured yet.
        if needsFolderChoice {
            let pop = makeBox(frame: NSRect(x: 0, y: cardH + gap, width: width, height: popH))
            addSubview(pop)
            popoverView = pop

            let pt = NSTextField(labelWithString: Copy.Capture.savePopoverTitle)
            pt.font = .systemFont(ofSize: 12.5, weight: .semibold)
            pt.textColor = inkPrimary
            pt.frame = NSRect(x: 12, y: popH - 28, width: width - 24, height: 17)
            pop.addSubview(pt)
            popoverTitle = pt

            let ps = NSTextField(labelWithString: Copy.Capture.savePopoverNote)
            ps.font = .systemFont(ofSize: 10.5, weight: .regular)
            ps.textColor = inkSecondary
            ps.frame = NSRect(x: 12, y: popH - 44, width: width - 24, height: 15)
            pop.addSubview(ps)
            popoverSub = ps

            let fw = (width - 24 - 6) / 2
            let fh: CGFloat = 26
            let quick: [(String, String, CGFloat, CGFloat)] = [
                ("Desktop", "desktop", 12, popH - 76),
                ("Downloads", "downloads", 12 + fw + 6, popH - 76),
                ("Pictures / Chukki", "pictures", 12, popH - 108),
                (Copy.Capture.chooseFolder, "custom", 12 + fw + 6, popH - 108),
            ]
            for (label, id, x, y) in quick {
                let b = makeActionButton(
                    title: label, frame: NSRect(x: x, y: y, width: fw, height: fh),
                    primary: false, light: light
                ) { [weak self] in
                    guard let self else { return }
                    let remember = self.rememberCheck?.state == .on
                    if id == "custom" {
                        self.openFolderPicker(remember: remember)
                    } else {
                        self.onChooseFolder?(CaptureStorage.quickFolderURL(id), remember)
                    }
                }
                pop.addSubview(b)
            }

            let check = NSButton(checkboxWithTitle: Copy.Capture.rememberFolder, target: nil, action: nil)
            check.state = .on
            check.font = .systemFont(ofSize: 11, weight: .regular)
            check.attributedTitle = NSAttributedString(
                string: Copy.Capture.rememberFolder,
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: inkPrimary])
            check.frame = NSRect(x: 10, y: 34, width: width - 20, height: 20)
            pop.addSubview(check)
            rememberCheck = check

            let copyOnly = makeActionButton(
                title: Copy.Capture.copyOnly,
                frame: NSRect(x: width - 172, y: 8, width: 84, height: 22),
                primary: false, light: light
            ) { [weak self] in
                self?.onCopy?()
                self?.hidePopoverAndArmDismiss(status: Copy.Capture.copied)
            }
            let discard = makeActionButton(
                title: Copy.Capture.discard,
                frame: NSRect(x: width - 82, y: 8, width: 70, height: 22),
                primary: false, light: light
            ) { [weak self] in
                self?.onDiscard?()
            }
            pop.addSubview(copyOnly)
            pop.addSubview(discard)
        } else {
            armAutoDismiss()
        }
    }

    required init?(coder: NSCoder) { nil }

    private func openFolderPicker(remember: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = Copy.Capture.choosePrompt
        panel.title = Copy.Capture.choosePanelTitle
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.onChooseFolder?(url, remember)
        }
    }

    private func makeActionButton(
        title: String, frame: NSRect, primary: Bool, light: Bool, action: @escaping () -> Void
    ) -> Press {
        let b = Press(title: title, action)
        b.frame = frame
        b.isBordered = false
        b.press = true
        b.wantsLayer = true
        b.font = .systemFont(ofSize: 11, weight: .medium)
        b.layer?.cornerRadius = Tokens.Radius.button
        b.layer?.cornerCurve = .continuous
        styleActionButton(b, primary: primary, light: light)
        b.setAccessibilityLabel(title)
        actionButtons.append((b, primary))
        return b
    }

    private func styleActionButton(_ b: Press, primary: Bool, light: Bool) {
        let bg =
            primary
            ? Tokens.accent
            : (light ? NSColor(white: 0, alpha: 0.065) : NSColor(white: 1, alpha: 0.08))
        b.layer?.backgroundColor = bg.cgColor
        b.layer?.borderWidth = highContrast ? 1 : 0
        b.layer?.borderColor =
            highContrast ? (light ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.50)).cgColor : nil
        b.hoverInk = primary ? .white : (light ? NSColor(white: 0.08, alpha: 1) : .white)
        b.contentTintColor =
            primary ? .white : (light ? NSColor(white: 0.1, alpha: 0.92) : NSColor(white: 1, alpha: 0.90))
    }

    func restyle(light: Bool) {
        let hudFill = Tokens.hudFill(light: light, alphaLight: 0.96, alphaDark: 0.94)
        let border =
            (light
            ? NSColor(white: 0, alpha: highContrast ? 0.34 : 0.14)
            : NSColor(white: 1, alpha: highContrast ? 0.36 : 0.16))
            .cgColor
        let inkPrimary = light ? NSColor(white: 0.08, alpha: 0.94) : NSColor(white: 1, alpha: 0.93)
        let inkSecondary = light ? NSColor(white: 0.12, alpha: 0.72) : NSColor(white: 1, alpha: 0.68)
        let accentInk = Tokens.semanticText(named: "Mint", light: light)
        for box in [cardView, popoverView].compactMap({ $0 }) {
            box.layer?.backgroundColor = hudFill.cgColor
            box.layer?.borderColor = border
            box.layer?.shadowOpacity = light ? 0.16 : 0.45
        }
        thumbView?.layer?.borderColor = border
        titleField?.textColor = inkPrimary
        subField?.textColor = inkSecondary
        statusLabel.textColor = accentInk
        popoverTitle?.textColor = inkPrimary
        popoverSub?.textColor = inkSecondary
        rememberCheck?.attributedTitle = NSAttributedString(
            string: Copy.Capture.rememberFolder,
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: inkPrimary])
        for entry in actionButtons {
            styleActionButton(entry.button, primary: entry.primary, light: light)
        }
    }

    func setStatus(_ text: String) {
        statusLabel.stringValue = text
        guard isVoiceOverEnabledCached(), let target = window ?? NSApp else { return }
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    func hidePopoverAndArmDismiss(status: String) {
        statusLabel.stringValue = status
        if let pop = popoverView {
            let newH: CGFloat = 104
            pop.removeFromSuperview()
            popoverView = nil
            setFrameSize(NSSize(width: frame.width, height: newH))
        }
        armAutoDismiss()
    }

    private func armAutoDismiss() {
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: false) { [weak self] _ in
            guard let self, !self.hovered else { return }
            self.onDismiss?()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self,
                userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        dismissTimer?.invalidate()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if popoverView == nil { armAutoDismiss() }
    }

    deinit {
        dismissTimer?.invalidate()
    }
}

/// Top-center floating pill while actively recording a window (breathing dot, monospaced timer, Pause, Stop).
final class CaptureRecordingPill: NSView {
    var onTogglePause: (() -> Void)?
    var onStop: (() -> Void)?
    var onTick: ((TimeInterval) -> Void)?

    private let dotLayer = CALayer()
    private let timeLabel = NSTextField(labelWithString: "00:00")
    private let pauseBtn: Press
    private let stopBtn: Press
    private var tickTimer: Timer?
    private let elapsedProvider: () -> TimeInterval

    init(light: Bool, elapsedProvider: @escaping () -> TimeInterval) {
        self.elapsedProvider = elapsedProvider
        let width: CGFloat = 232
        let height: CGFloat = 34
        let pauseButton = Press(title: Copy.Capture.pause) {}
        self.pauseBtn = pauseButton
        let stopButton = Press(title: Copy.Capture.stop) {}
        self.stopBtn = stopButton
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = height / 2
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        dotLayer.frame = CGRect(x: 13, y: (height - 8) / 2, width: 8, height: 8)
        dotLayer.cornerRadius = 4
        layer?.addSublayer(dotLayer)
        startPulse()

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        timeLabel.frame = NSRect(x: 28, y: 9, width: 60, height: 16)
        addSubview(timeLabel)

        pauseBtn.frame = NSRect(x: 94, y: 5, width: 66, height: 24)
        pauseBtn.isBordered = false
        pauseBtn.press = true
        pauseBtn.wantsLayer = true
        pauseBtn.font = .systemFont(ofSize: 11, weight: .medium)
        pauseBtn.layer?.cornerRadius = 12
        pauseBtn.setAccessibilityLabel(Copy.Capture.pause)
        pauseBtn.act = { [weak self] in self?.onTogglePause?() }
        addSubview(pauseBtn)

        stopBtn.frame = NSRect(x: 166, y: 5, width: 58, height: 24)
        stopBtn.isBordered = false
        stopBtn.press = true
        stopBtn.wantsLayer = true
        stopBtn.font = .systemFont(ofSize: 11, weight: .semibold)
        stopBtn.layer?.cornerRadius = 12
        stopBtn.contentTintColor = .white
        stopBtn.setAccessibilityLabel(Copy.Capture.stopRecordingLabel)
        stopBtn.act = { [weak self] in self?.onStop?() }
        addSubview(stopBtn)
        restyle(light: light)

        setAccessibilityElement(false)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(Copy.Capture.recordingBarLabel)

        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let elapsed = self.elapsedProvider()
            self.timeLabel.stringValue = CaptureStorage.formattedDuration(elapsed)
            self.onTick?(elapsed)
        }
    }

    required init?(coder: NSCoder) { nil }

    func restyle(light: Bool) {
        layer?.backgroundColor = Tokens.hudFill(light: light, alphaLight: 0.96, alphaDark: 0.94).cgColor
        layer?.borderColor = Tokens.danger(light: light).withAlphaComponent(highContrast ? 0.72 : 0.42).cgColor
        layer?.shadowOpacity = light ? 0.16 : 0.44
        dotLayer.backgroundColor = Tokens.dangerFill(light: light).cgColor
        timeLabel.textColor = light ? NSColor(white: 0.08, alpha: 0.94) : NSColor(white: 1, alpha: 0.94)
        pauseBtn.layer?.backgroundColor =
            (light ? NSColor(white: 0, alpha: 0.07) : NSColor(white: 1, alpha: 0.10)).cgColor
        pauseBtn.layer?.borderWidth = highContrast ? 1 : 0
        pauseBtn.layer?.borderColor =
            highContrast ? (light ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.50)).cgColor : nil
        pauseBtn.contentTintColor = light ? NSColor(white: 0.1, alpha: 0.92) : NSColor(white: 1, alpha: 0.92)
        stopBtn.layer?.backgroundColor = Tokens.dangerFill(light: light).cgColor
        stopBtn.layer?.borderWidth = highContrast ? 1 : 0
        stopBtn.layer?.borderColor = highContrast ? NSColor.white.withAlphaComponent(0.65).cgColor : nil
        stopBtn.contentTintColor = .white
    }

    func updatePaused(_ paused: Bool) {
        pauseBtn.title = paused ? Copy.Capture.resume : Copy.Capture.pause
        pauseBtn.setAccessibilityLabel(paused ? Copy.Capture.resume : Copy.Capture.pause)
        if paused {
            dotLayer.removeAnimation(forKey: "pulse")
            dotLayer.opacity = 0.45
        } else {
            dotLayer.opacity = 1.0
            startPulse()
        }
        timeLabel.stringValue = CaptureStorage.formattedDuration(elapsedProvider())
    }

    private func startPulse() {
        dotLayer.removeAnimation(forKey: "pulse")
        guard !calm else {
            dotLayer.opacity = 1.0
            return
        }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.55
        anim.duration = 1.2
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dotLayer.add(anim, forKey: "pulse")
    }

    func stopTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
        dotLayer.removeAllAnimations()
    }

    deinit {
        tickTimer?.invalidate()
    }
}

private let captureQueue = DispatchQueue(label: "chukki.capture.encode", qos: .utility)

extension CanvasView {
    func targetForCapture(explicit: Tile? = nil) -> Tile? {
        explicit ?? inside ?? pointed() ?? focus
    }

    var isRecordingWindow: Bool { activeVideoRecorder != nil }

    /// Captures only the current real hardware display (never Chukki's virtual stage display) via macOS
    /// `screencapture` with the native draggable floating thumbnail (`-u`).
    func captureScreenScreenshot() {
        // Instant non-interactive `-m -u` capture: use a short 0.35 s probe guard instead of latching
        // `shotCornerActive = true` for 1 s so dragging the floating thumbnail or clicking a tile works right away.
        shotGuardUntil = max(shotGuardUntil, CACurrentMediaTime() + 0.35)
        armShotCornerGuard(probeOnly: true)
        if inside != nil { leaveTile(why: "screenshot", yours: true) }
        if pipInside { leavePip() }
        capBaselinePending = true
        let screen = (window?.screen.flatMap { isChukkiStage($0.displayID) ? nil : $0 }) ?? canvasScreen()
        let mainID = CGMainDisplayID()
        let targetID = screen?.displayID ?? mainID
        var count: UInt32 = 0
        var active = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &active, &count)
        let activeList = Array(active.prefix(Int(count)))
        let args: [String]
        if targetID == mainID {
            args = ["-m", "-u"]
        } else if let idx = realCaptureDisplayIndex(activeDisplayIDs: activeList, targetID: targetID) {
            args = ["-D", "\(idx)", "-u"]
        } else {
            args = ["-m", "-u"]
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = args
            do {
                try p.run()
            } catch {
                log("capture: screencapture failed: \(error.localizedDescription)")
            }
        }
    }

    @objc func screenshotMenuItem(_ sender: NSMenuItem) {
        let t = tiles[CGWindowID(sender.tag)]
        captureWindowScreenshot(for: t)
    }

    @objc func recordMenuItem(_ sender: NSMenuItem) {
        let t = tiles[CGWindowID(sender.tag)]
        toggleWindowRecording(for: t)
    }

    /// Redacts private/incognito page titles before writing screenshot or recording filenames/cards to disk.
    static func captureTitle(for t: Tile, fallback: String) -> String {
        guard t.incognito else { return fallback }
        return "\(BrowserRegistry.shared.privateLabel(for: t.app?.bundleIdentifier)) Window"
    }

    /// Tooltip-proof instant screenshot: reads the existing live IOSurface with zero focus change or pointer warp.
    func captureWindowScreenshot(for explicit: Tile? = nil) {
        guard let t = targetForCapture(explicit: explicit) else {
            return showToast(Copy.Capture.noWindow)
        }
        if isConcealed(t) {
            return showToast(Copy.Capture.hiddenBlocked)
        }
        let title = Self.captureTitle(for: t, fallback: baseName(t))
        let pointerNorm: CGPoint? = {
            guard Settings.shared.bool(.captureIncludePointer), inside === t, let r = place(t),
                r.width > 0, r.height > 0, let p = CGEvent(source: nil)?.location
            else { return nil }
            let u = min(max((p.x - r.minX) / r.width, 0), 1)
            let v = min(max((p.y - r.minY) / r.height, 0), 1)
            return CGPoint(x: u, y: v)
        }()

        // Instant same-frame feedback: hairline perimeter glint + strip checkmark status + haptic + optional sound.
        flashCaptureGlint(on: t)
        flashStripScreenshotStatus(on: t)
        haptic(.pass)
        SoundFX.play(.snap)

        // Paused (.shared) compacted tiles grab a crisp SCScreenshotManager frame so saved images are never blurry.
        if t.paused == .shared, sharpness(t) < 0.9, let w = t.window {
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let cfg = SCStreamConfiguration()
            cfg.width = Int(t.size.width * tileCaptureScale)
            cfg.height = Int(t.size.height * tileCaptureScale)
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { [weak self] img, _ in
                guard let self else { return }
                if let img {
                    captureQueue.async {
                        self.encodeAndPresentScreenshot(img, title: title, pointerNorm: pointerNorm)
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let tile = self.tiles[t.id] else { return }
                        let (src, rect) = self.latestSurface(for: tile)
                        let surf = src as? IOSurface
                        surf?.incrementUseCount()
                        captureQueue.async { [weak self] in
                            defer { surf?.decrementUseCount() }
                            guard let cg = snapshotSurface(src, contentsRect: rect, maxDim: .greatestFiniteMagnitude)
                            else {
                                DispatchQueue.main.async { self?.showToast(Copy.Capture.captureFailed) }
                                return
                            }
                            self?.encodeAndPresentScreenshot(cg, title: title, pointerNorm: pointerNorm)
                        }
                    }
                }
            }
            return
        }

        // Fast path (< 1 ms main thread): retain existing live IOSurface and encode PNG on utility queue.
        let (src, rect) = latestSurface(for: t)
        let surf = src as? IOSurface
        surf?.incrementUseCount()
        captureQueue.async { [weak self] in
            defer { surf?.decrementUseCount() }
            guard let cg = snapshotSurface(src, contentsRect: rect, maxDim: .greatestFiniteMagnitude) else {
                DispatchQueue.main.async { self?.showToast(Copy.Capture.captureFailed) }
                return
            }
            self?.encodeAndPresentScreenshot(cg, title: title, pointerNorm: pointerNorm)
        }
    }

    /// Encodes a CGImage to PNG, optionally composites the pointer, copies to clipboard if enabled, and presents the card.
    func encodeAndPresentScreenshot(
        _ rawImage: CGImage, title: String, pointerNorm: CGPoint? = nil,
        completion: ((CaptureArtifact?) -> Void)? = nil
    ) {
        let finalImage: CGImage = pointerNorm.flatMap { compositePointer(onto: rawImage, at: $0) } ?? rawImage
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            DispatchQueue.main.async {
                self.showToast(Copy.Capture.captureFailed)
                completion?(nil)
            }
            return
        }
        CGImageDestinationAddImage(dest, finalImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            DispatchQueue.main.async {
                self.showToast(Copy.Capture.captureFailed)
                completion?(nil)
            }
            return
        }
        let pngData = data as Data
        let filename = CaptureNaming.makeFilename(title: title, kind: .screenshot)
        let configuredDir = CaptureStorage.configuredDirectory()
        let isTemporary = configuredDir == nil
        let targetURL: URL =
            configuredDir.map { CaptureStorage.uniqueURL(in: $0, filename: filename) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("chukki-shot-\(UUID().uuidString).png")
        do {
            try pngData.write(to: targetURL, options: .atomic)
        } catch {
            DispatchQueue.main.async {
                self.showToast(Copy.Capture.writeFailed)
                completion?(nil)
            }
            return
        }

        let copyClip = Settings.shared.bool(.captureCopyClipboard)
        let thumb = NSImage(cgImage: finalImage, size: NSSize(width: finalImage.width, height: finalImage.height))
        let artifact = CaptureArtifact(
            kind: .screenshot,
            filename: filename,
            title: title.isEmpty ? "Window" : title,
            pixelSize: CGSize(width: finalImage.width, height: finalImage.height),
            thumbnail: thumb,
            fileURL: targetURL,
            isTemporary: isTemporary,
            bytes: Int64(pngData.count),
            copiedToClipboard: copyClip
        )

        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completion?(artifact)
                return
            }
            if copyClip {
                self.copyImageToPasteboard(pngData: pngData, image: thumb)
            }
            log(
                "capture: screenshot \(finalImage.width)x\(finalImage.height) \(isTemporary ? "pending save" : "saved")"
            )
            self.presentCaptureCard(artifact, needsFolderChoice: isTemporary)
            self.announceCapture(
                isTemporary ? Copy.Capture.voiceScreenshotReady : Copy.Capture.voiceScreenshotSaved)
            completion?(artifact)
        }
    }

    private func compositePointer(onto image: CGImage, at norm: CGPoint) -> CGImage? {
        let w = image.width
        let h = image.height
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = norm.x * CGFloat(w)
        let py = (1.0 - norm.y) * CGFloat(h)
        let s = max(1.0, CGFloat(w) / 1400.0)
        ctx.saveGState()
        ctx.translateBy(x: px, y: py)
        ctx.scaleBy(x: s, y: s)
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 0, y: 0))
        arrow.addLine(to: CGPoint(x: 0, y: -22))
        arrow.addLine(to: CGPoint(x: 6, y: -17))
        arrow.addLine(to: CGPoint(x: 10, y: -25))
        arrow.addLine(to: CGPoint(x: 13, y: -23.5))
        arrow.addLine(to: CGPoint(x: 9, y: -15.5))
        arrow.addLine(to: CGPoint(x: 16, y: -15.5))
        arrow.closeSubpath()
        ctx.addPath(arrow)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.addPath(arrow)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.6)
        ctx.strokePath()
        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// Toggles zero-extra-stream VideoToolbox H.264 recording for the target window.
    func toggleWindowRecording(for explicit: Tile? = nil) {
        if activeVideoRecorder != nil {
            stopWindowRecording()
            return
        }
        guard let t = targetForCapture(explicit: explicit) else {
            return showToast(Copy.Capture.noWindow)
        }
        if isConcealed(t) {
            return showToast(Copy.Capture.hiddenBlocked)
        }
        if !CaptureStorage.hasEnoughDiskSpace(at: URL(fileURLWithPath: NSTemporaryDirectory())) {
            return showToast(Copy.Capture.lowDiskSpace)
        }
        let fps = Int(Settings.shared.string(.captureVideoFPS)) ?? 60
        let rec = TileVideoRecorder(
            tileID: t.id, title: Self.captureTitle(for: t, fallback: baseName(t)), fps: fps)
        rec.onLowDisk = { [weak self] in
            self?.stopWindowRecording(reason: Copy.Capture.lowDiskStopped)
        }
        activeVideoRecorder = rec
        t.setRecordingSink { [weak rec] pb, pts, size in
            rec?.append(pixelBuffer: pb, pts: pts, size: size)
        }
        // Keep the recorded tile at full resolution and target fps while recording.
        settled = false
        updateLOD(force: true)
        showRecordingPill(for: rec)
        syncCaptureChrome(for: t.id, rebuildFocusBar: true)
        haptic(.change)
        SoundFX.play(.press)
        announceCapture(Copy.Capture.voiceRecordingStarted)
        log("capture: recording started for window \(t.id) at \(fps) fps")
    }

    func stopWindowRecording(reason: String? = nil) {
        guard let rec = activeVideoRecorder else { return }
        activeVideoRecorder = nil
        if let t = tiles[rec.tileID] {
            t.setRecordingSink(nil)
        }
        removeRecordingPill()
        syncCaptureChrome(for: rec.tileID, rebuildFocusBar: true)
        settled = false
        updateLOD(force: true)
        haptic(.pass)
        SoundFX.play(.snap)
        if let reason { showToast(reason) }

        rec.finish { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.showToast(error.localizedDescription)
                log("capture: recording failed (\(error.localizedDescription))")
            case .success(let info):
                let filename = CaptureNaming.makeFilename(title: rec.targetTitle, kind: .recording)
                let configuredDir = CaptureStorage.configuredDirectory()
                var finalURL = info.url
                var isTemporary = true
                if let dir = configuredDir {
                    let dest = CaptureStorage.uniqueURL(in: dir, filename: filename)
                    do {
                        try CaptureStorage.moveAtomically(from: info.url, to: dest)
                        finalURL = dest
                        isTemporary = false
                    } catch {
                        log("capture: failed moving recording (\(error.localizedDescription))")
                    }
                }
                let thumb = self.makeVideoThumbnail(for: finalURL)
                let artifact = CaptureArtifact(
                    kind: .recording,
                    filename: filename,
                    title: rec.targetTitle.isEmpty ? "Window" : rec.targetTitle,
                    pixelSize: info.size,
                    duration: info.duration,
                    thumbnail: thumb,
                    fileURL: finalURL,
                    isTemporary: isTemporary,
                    bytes: info.bytes,
                    copiedToClipboard: false
                )
                log(
                    "capture: recording finished \(CaptureStorage.formattedDuration(info.duration)) \(CaptureStorage.formattedBytes(info.bytes))"
                )
                self.presentCaptureCard(artifact, needsFolderChoice: isTemporary)
                self.announceCapture(
                    isTemporary ? Copy.Capture.voiceRecordingReady : Copy.Capture.voiceRecordingSaved)
            }
        }
    }

    private func makeVideoThumbnail(for url: URL) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 160)
        if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)
    }

    private func flashCaptureGlint(on t: Tile) {
        let glint = CALayer()
        glint.frame = t.layer.bounds.insetBy(dx: -1.5, dy: -1.5)
        glint.cornerRadius = t.layer.cornerRadius + 1.5
        glint.cornerCurve = .continuous
        glint.borderWidth = 2
        glint.borderColor = Tokens.accent.cgColor
        glint.opacity = 0
        t.layer.addSublayer(glint)
        if calm {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.85
            fade.toValue = 0
            fade.duration = 0.14
            glint.add(fade, forKey: "glint")
        } else {
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.95
            opacity.toValue = 0
            opacity.duration = 0.22
            opacity.timingFunction = easeOut
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 1.012
            scale.duration = 0.22
            scale.timingFunction = easeOut
            let group = CAAnimationGroup()
            group.animations = [opacity, scale]
            group.duration = 0.22
            glint.add(group, forKey: "glint")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            glint.removeFromSuperlayer()
        }
    }

    func presentCaptureCard(_ artifact: CaptureArtifact, needsFolderChoice: Bool) {
        dismissCaptureCard(animated: false)
        let light = Settings.shared.theme.light
        let card = CaptureCardOverlay(artifact: artifact, needsFolderChoice: needsFolderChoice, light: light)
        card.onCopy = { [weak self] in
            self?.copyCaptureArtifactToPasteboard(artifact)
        }
        card.onCopyText = { [weak self, weak card] in
            guard let self else { return }
            captureQueue.async {
                let cg: CGImage? =
                    CGImageSourceCreateWithURL(artifact.fileURL as CFURL, nil)
                    .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                    ?? artifact.thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                guard let cg else {
                    DispatchQueue.main.async {
                        self.showToast(Copy.Context.ocrFailed)
                        card?.setStatus(Copy.Context.ocrFailed)
                    }
                    return
                }
                DispatchQueue.main.async {
                    self.ocrImage(cg) { result in
                        guard let result else {
                            card?.setStatus(Copy.Context.ocrFailed)
                            return
                        }
                        if result.lineCount > 0 {
                            card?.setStatus(Copy.Context.ocrCopied(result.lineCount))
                        } else {
                            card?.setStatus(Copy.Context.ocrEmpty)
                        }
                    }
                }
            }
        }
        card.onReveal = {
            ExtensionBridge.revealInFinder(artifact.fileURL, select: true)
        }
        card.onDiscard = { [weak self] in
            if artifact.isTemporary { try? FileManager.default.removeItem(at: artifact.fileURL) }
            self?.dismissCaptureCard(animated: true)
        }
        card.onDismiss = { [weak self] in
            self?.dismissCaptureCard(animated: true)
        }
        card.onChooseFolder = { [weak self, weak card] dir, remember in
            guard let self else { return }
            let dest = CaptureStorage.uniqueURL(in: dir, filename: artifact.filename)
            do {
                try CaptureStorage.moveAtomically(from: artifact.fileURL, to: dest)
                artifact.fileURL = dest
                artifact.isTemporary = false
                if remember {
                    Settings.shared.set(.captureFolder, dir.path)
                }
                let status =
                    remember
                    ? Copy.Capture.savedFolderDefault(CaptureStorage.displayName(for: dir.path))
                    : Copy.Capture.savedFolderOnce(CaptureStorage.displayName(for: dir.path))
                card?.hidePopoverAndArmDismiss(status: status)
                self.layoutCaptureOverlays()
                self.announceCapture(status)
            } catch {
                self.showToast(Copy.Capture.writeFailed)
            }
        }
        captureCard = card
        addSubview(card)
        layoutCaptureOverlays()
        if !calm {
            card.alphaValue = 0
            if let l = card.layer {
                l.setAffineTransform(CGAffineTransform(translationX: 0, y: -10).scaledBy(x: 0.94, y: 0.94))
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = easeOut
                card.animator().alphaValue = 1
                card.layer?.setAffineTransform(.identity)
            }
        } else {
            card.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                card.animator().alphaValue = 1
            }
        }
    }

    func dismissCaptureCard(animated: Bool) {
        guard let card = captureCard else { return }
        captureCard = nil
        guard animated else {
            card.removeFromSuperview()
            return
        }
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = calm ? 0.12 : 0.18
                ctx.timingFunction = easeOut
                card.animator().alphaValue = 0
            },
            completionHandler: {
                card.removeFromSuperview()
            })
    }

    func flashStripScreenshotStatus(on t: Tile) {
        t.shotConfirmGen &+= 1
        let gen = t.shotConfirmGen
        t.shotConfirmed = true
        if !calm {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.14
            fade.timingFunction = easeOut
            t.shotMark.add(fade, forKey: "shotConfirm")
        }
        t.shotMark.contents = headMarks["shotDone"]
        let green = Tokens.semanticText(named: "Green", light: Settings.shared.theme.light)
        if focusBarTileID == t.id, let btn = focusBarShotBtn {
            btn.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: Copy.Capture.saved)
            btn.contentTintColor = green
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak t] in
            guard let self, let t, t.shotConfirmGen == gen else { return }
            t.shotConfirmed = false
            t.shotMark.contents = self.headMarks["shot"]
            if self.focusBarTileID == t.id, let btn = self.focusBarShotBtn {
                btn.image = NSImage(
                    systemSymbolName: "camera", accessibilityDescription: Copy.Capture.screenshotWindow)
                btn.contentTintColor = self.ink
            }
        }
    }

    /// Styles the Focus Bar record button for idle vs active recording with monospaced elapsed time.
    func styleFocusBarRecButton(_ btn: Press, tileID: CGWindowID) {
        let light = Settings.shared.theme.light
        let rec = activeVideoRecorder?.tileID == tileID ? activeVideoRecorder : nil
        btn.wantsLayer = true
        if let rec {
            let text = CaptureStorage.formattedDuration(rec.elapsedSeconds)
            let dangerInk = Tokens.danger(light: light)
            let dangerFill = Tokens.dangerFill(light: light)
            btn.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: Copy.Capture.stop)
            btn.imagePosition = .imageLeading
            btn.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            btn.title = text
            btn.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            btn.contentTintColor = dangerInk
            btn.ground = dangerFill.withAlphaComponent(light ? 0.14 : 0.22)
            btn.hoverInk = dangerInk
            btn.layer?.borderWidth = 1
            btn.layer?.borderColor = dangerInk.withAlphaComponent(highContrast ? 0.9 : 0.45).cgColor
            let tip =
                rec.isPaused
                ? Copy.Capture.stripRecordingPausedTip(text) : Copy.Capture.stripRecordingTip(text)
            btn.toolTip = Copy.tip(tip, "recordVideo")
            btn.setAccessibilityLabel(Copy.tip(tip, "recordVideo"))
        } else {
            btn.image = NSImage(
                systemSymbolName: "record.circle", accessibilityDescription: Copy.Capture.recordWindow)
            btn.imagePosition = .imageOnly
            btn.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            btn.title = ""
            btn.contentTintColor = ink
            btn.ground = nil
            btn.hoverInk = ink
            btn.layer?.borderWidth = 0
            btn.toolTip = Copy.tip(Copy.Capture.recordWindow, "recordVideo")
            btn.setAccessibilityLabel(Copy.tip(Copy.Capture.recordWindow, "recordVideo"))
        }
    }

    /// Refreshes strip recording badge, `recMark`, dot pulse, and Focus Bar status from the single recording timer.
    func syncCaptureChrome(for tileID: CGWindowID, rebuildFocusBar: Bool = false) {
        if let t = tiles[tileID] {
            let rec = activeVideoRecorder?.tileID == tileID ? activeVideoRecorder : nil
            t.recMark.contents = headMarks[rec != nil ? "recStop" : "rec"]
            if let rec {
                let text = CaptureStorage.formattedDuration(rec.elapsedSeconds)
                if (t.recBadgeText.string as? String) != text {
                    t.recBadgeText.string = text
                    let textW = (text as NSString).size(withAttributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
                    ]).width.rounded(.up)
                    let fullW = max(56, textW + 24)
                    t.recBadge.bounds.size.width = fullW
                    t.recBadgeText.frame = CGRect(x: 17, y: 2, width: max(35, textW + 3), height: 14)
                }
                paintCaptureBadge(t, hovered: recBadgeHoveredTile === t)
                if rec.isPaused || calm {
                    t.recDot.removeAnimation(forKey: "pulse")
                    t.recDot.opacity = rec.isPaused ? 0.45 : 1.0
                } else if t.recDot.animation(forKey: "pulse") == nil {
                    t.recDot.opacity = 1.0
                    let anim = CABasicAnimation(keyPath: "opacity")
                    anim.fromValue = 1.0
                    anim.toValue = 0.45
                    anim.duration = 1.2
                    anim.autoreverses = true
                    anim.repeatCount = .infinity
                    anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    t.recDot.add(anim, forKey: "pulse")
                }
            } else {
                t.recDot.removeAnimation(forKey: "pulse")
                t.recDot.opacity = 1.0
                if recBadgeHoveredTile === t { recBadgeHoveredTile = nil }
                paintCaptureBadge(t, hovered: false)
            }
            layoutLabel(t)
        }
        if rebuildFocusBar, headUp, focusBarTileID == tileID, let t = tiles[tileID] {
            focusBar?.removeFromSuperview()
            focusBar = nil
            focusBarTileID = 0
            focusBarShotBtn = nil
            focusBarRecBtn = nil
            headUp = false
            showHead(t)
            layoutCaptureOverlays()
            return
        }
        if focusBarTileID == tileID, let btn = focusBarRecBtn {
            styleFocusBarRecButton(btn, tileID: tileID)
        }
    }

    private func showRecordingPill(for rec: TileVideoRecorder) {
        removeRecordingPill()
        let pill = CaptureRecordingPill(light: Settings.shared.theme.light) { [weak rec] in
            rec?.elapsedSeconds ?? 0
        }
        pill.onTick = { [weak self, weak rec] _ in
            guard let self, let rec else { return }
            self.syncCaptureChrome(for: rec.tileID)
        }
        pill.onTogglePause = { [weak self, weak rec, weak pill] in
            guard let rec else { return }
            let paused = rec.togglePause()
            pill?.updatePaused(paused)
            self?.syncCaptureChrome(for: rec.tileID)
        }
        pill.onStop = { [weak self] in
            self?.stopWindowRecording()
        }
        recordingPill = pill
        addSubview(pill)
        layoutCaptureOverlays()
    }

    private func removeRecordingPill() {
        recordingPill?.stopTimer()
        recordingPill?.removeFromSuperview()
        recordingPill = nil
    }

    func layoutCaptureOverlays() {
        if let card = captureCard {
            var bottomY: CGFloat = 18
            if let pb = playBar, !pb.isHidden, pb.alphaValue > 0.01 {
                bottomY = max(bottomY, pb.frame.maxY + 12)
            }
            if let m = mini, !m.held, m.frame.maxX > bounds.width - card.frame.width - 36 {
                bottomY = max(bottomY, m.frame.maxY + 12)
            }
            let x = max(18, bounds.width - card.frame.width - 18 - rightDockClearance())
            let y = min(max(18, bottomY), max(18, bounds.height - card.frame.height - 18))
            card.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
        if let pill = recordingPill {
            let grabberUp = focusGrabber.map { $0.interactive && !$0.isHidden } == true
            var topOffset = focusHeadBarTopOffset + (headUp ? 50 : (grabberUp ? 16 : 12))
            if !immersed, !zenMode, Settings.shared.string(.toolbarPlace) != "Left",
                let tools = toolbar, !tools.isHidden, tools.alphaValue > 0.01
            {
                topOffset = max(topOffset, bounds.height - tools.frame.minY + 8)
            }
            let x = ((bounds.width - pill.frame.width) / 2).rounded()
            let y = max(18, bounds.height - topOffset - pill.frame.height)
            pill.setFrameOrigin(NSPoint(x: x, y: y.rounded()))
        }
    }

    private func copyImageToPasteboard(pngData: Data, image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        if let tiff = image.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
    }

    private func copyCaptureArtifactToPasteboard(_ artifact: CaptureArtifact) {
        if artifact.kind == .screenshot, let data = try? Data(contentsOf: artifact.fileURL) {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(data, forType: .png)
            if let img = artifact.thumbnail, let tiff = img.tiffRepresentation {
                pb.setData(tiff, forType: .tiff)
            }
        } else {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([artifact.fileURL as NSURL])
        }
    }

    private func announceCapture(_ message: String) {
        guard isVoiceOverEnabledCached(), let target = window ?? NSApp else { return }
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}
