// ContextDrop: explicit tile-to-tile context drop (Option-drag strip or capture thumbnail) and on-demand Vision OCR.
import AppKit
import Carbon.HIToolbox
import CoreML
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Payload transferred on an explicit context drop onto another window.
enum ContextDropPayload: Equatable {
    case markdownLink(title: String, url: String)
    case imageFile(URL)

    var pasteboardPreview: String {
        switch self {
        case .markdownLink(let title, let url):
            return ContextDropFormatter.markdownLink(title: title, url: url)
        case .imageFile(let url):
            return url.lastPathComponent
        }
    }
}

/// Pure Markdown formatter that strips brackets and control characters so pasted links never break formatting.
enum ContextDropFormatter {
    static func markdownLink(title: String, url: String) -> String {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        let cleanTitle = sanitizeTitle(title)
        if cleanURL.isEmpty { return cleanTitle }
        if cleanTitle.isEmpty { return cleanURL }
        return "[\(cleanTitle)](\(cleanURL))"
    }

    static func sanitizeTitle(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar)
                || scalar == "[" || scalar == "]"
            {
                return " "
            }
            return Character(scalar)
        }
        return String(filtered)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

/// One recognized text segment returned by Vision, using bottom-left normalized coordinates in `[0, 1]`.
struct ContextDropTextBox: Equatable {
    let text: String
    let rect: CGRect
}

/// Completed Vision OCR result ready for clipboard copy and brief bounding-box feedback.
struct ContextDropOCRResult: Equatable {
    let text: String
    let lineCount: Int
    let boxes: [CGRect]
}

private let ocrQueue = DispatchQueue(label: "chukki.context.ocr", qos: .utility)

/// On-demand Apple Vision text recognizer. Holds zero idle state and releases buffers as soon as recognition ends.
enum ContextDropOCR {
    /// Groups recognized segments into natural top-to-bottom, left-to-right reading order.
    static func joinLines(observations: [ContextDropTextBox]) -> ContextDropOCRResult {
        let valid = observations.compactMap { item -> ContextDropTextBox? in
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return ContextDropTextBox(text: trimmed, rect: item.rect)
        }
        guard !valid.isEmpty else {
            return ContextDropOCRResult(text: "", lineCount: 0, boxes: [])
        }
        // Vision coordinates put y=0 at the bottom and y=1 at the top.
        let sorted = valid.sorted { a, b in
            if abs(a.rect.midY - b.rect.midY) > max(a.rect.height, b.rect.height) * 0.55 {
                return a.rect.midY > b.rect.midY
            }
            return a.rect.minX < b.rect.minX
        }
        var rows: [[ContextDropTextBox]] = []
        for item in sorted {
            if let last = rows.last, let anchor = last.first,
                abs(item.rect.midY - anchor.rect.midY) <= max(item.rect.height, anchor.rect.height) * 0.55
            {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        let lines = rows.map { row in
            row.sorted { $0.rect.minX < $1.rect.minX }
                .map(\.text)
                .joined(separator: " ")
        }
        return ContextDropOCRResult(
            text: lines.joined(separator: "\n"),
            lineCount: lines.count,
            boxes: sorted.map(\.rect)
        )
    }

    static func recognizeText(
        in image: CGImage, forceCPUOnly: Bool = false,
        completion: @escaping (Result<ContextDropOCRResult, Error>) -> Void
    ) {
        ocrQueue.async {
            autoreleasepool {
                func perform(level: VNRequestTextRecognitionLevel, correction: Bool, cpuOnly: Bool) throws
                    -> ContextDropOCRResult
                {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = level
                    request.usesLanguageCorrection = correction
                    if cpuOnly,
                        let cpu = MLComputeDevice.allComputeDevices.first(where: {
                            if case .cpu = $0 { return true }
                            return false
                        })
                    {
                        request.setComputeDevice(cpu, for: .main)
                        request.setComputeDevice(cpu, for: .postProcessing)
                    }
                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([request])
                    let raw = (request.results ?? []).compactMap { obs -> ContextDropTextBox? in
                        guard let candidate = obs.topCandidates(1).first else { return nil }
                        return ContextDropTextBox(text: candidate.string, rect: obs.boundingBox)
                    }
                    return joinLines(observations: raw)
                }

                // Prefer GPU/ANE accurate OCR on physical Macs; fall back to CPU-only modes on headless VMs.
                let attempts: [(VNRequestTextRecognitionLevel, Bool, Bool)] =
                    forceCPUOnly
                    ? [(.accurate, true, true), (.fast, false, true)]
                    : [(.accurate, true, false), (.accurate, true, true), (.fast, false, true)]
                var lastError: Error?
                for (level, correction, cpuOnly) in attempts {
                    do {
                        let result = try perform(level: level, correction: correction, cpuOnly: cpuOnly)
                        DispatchQueue.main.async { completion(.success(result)) }
                        return
                    } catch {
                        lastError = error
                    }
                }
                let err = lastError ?? NSError(domain: "app.chukki.ocr", code: 1)
                DispatchQueue.main.async { completion(.failure(err)) }
            }
        }
    }
}

/// Per-canvas transient state for context drop highlights, floating drag chip, sent pill, and testable sinks.
final class ContextDropState {
    weak var owner: CanvasView?
    var ringLayer: CALayer?
    weak var ringTarget: Tile?
    weak var dragSource: Tile?
    var dragChip: NSView?
    var sentPill: NSView?
    var sentPillGen: UInt64 = 0
    var ocrFlashLayer: CAShapeLayer?
    var ocrFlashGen: UInt64 = 0
    var pasteSink: ((Tile, ContextDropPayload) -> Void)?
    var payloadResolver: ((Tile, @escaping (ContextDropPayload?) -> Void) -> Void)?

    init(owner: CanvasView) { self.owner = owner }
}

private var contextDropStates: [ObjectIdentifier: ContextDropState] = [:]

extension CanvasView {
    private func contextState() -> ContextDropState {
        let key = ObjectIdentifier(self)
        if let state = contextDropStates[key], state.owner === self { return state }
        contextDropStates = contextDropStates.filter { $0.value.owner != nil }
        let state = ContextDropState(owner: self)
        contextDropStates[key] = state
        return state
    }

    /// True while an explicit Option-drag context send from a standalone tile strip is active.
    var isContextDragging: Bool {
        guard let state = contextDropStates[ObjectIdentifier(self)], state.owner === self else { return false }
        return state.dragSource != nil
    }

    /// Current tile highlighted by the context-drop accent ring, if any.
    var contextDropTarget: Tile? { contextState().ringTarget }

    /// Current `"Sent to <App>"` micro-pill view, exposed for offscreen layout/state verification.
    var contextSentPill: NSView? { contextState().sentPill }

    /// Testable hook invoked instead of posting a synthetic `⌘V` `CGEvent` when set.
    var contextPasteSink: ((Tile, ContextDropPayload) -> Void)? {
        get { contextState().pasteSink }
        set { contextState().pasteSink = newValue }
    }

    /// Optional override for resolving a dragged tile's context payload (defaults to off-main AX URL lookup).
    var contextPayloadResolver: ((Tile, @escaping (ContextDropPayload?) -> Void) -> Void)? {
        get { contextState().payloadResolver }
        set { contextState().payloadResolver = newValue }
    }

    // MARK: - Option-Drag Context Send

    func beginContextDrag(from source: Tile, at viewPoint: CGPoint) {
        let state = contextState()
        cancelContextDrag()
        state.dragSource = source
        updateContextDragChip(source: source, at: viewPoint)
        haptic(.snap)
        updateContextDropTarget(at: viewPoint, excluding: source)
    }

    func updateContextDrag(at viewPoint: CGPoint) {
        let state = contextState()
        guard let source = state.dragSource else { return }
        updateContextDragChip(source: source, at: viewPoint)
        updateContextDropTarget(at: viewPoint, excluding: source)
    }

    func endContextDrag(at viewPoint: CGPoint) {
        let state = contextState()
        guard let source = state.dragSource else { return }
        let target = contextDropTile(at: viewPoint, excluding: source)
        cancelContextDrag()
        guard let target else { return }
        sendTileContext(from: source, to: target)
    }

    func cancelContextDrag() {
        let state = contextState()
        state.dragSource = nil
        state.dragChip?.removeFromSuperview()
        state.dragChip = nil
        clearContextDropRing()
    }

    func contextDropTile(at viewPoint: CGPoint, excluding source: Tile? = nil) -> Tile? {
        guard let raw = underPointer(viewPoint).1 ?? tile(at: viewPoint) else { return nil }
        let resolved = isHiddenCard(raw) ? (pile(raw)?.first ?? raw) : raw
        guard resolved !== source, !resolved.closing else { return nil }
        return resolved
    }

    func updateContextDropTarget(at viewPoint: CGPoint, excluding source: Tile? = nil) {
        if let target = contextDropTile(at: viewPoint, excluding: source) {
            showContextDropRing(on: target)
        } else {
            clearContextDropRing()
        }
    }

    private func updateContextDragChip(source: Tile, at viewPoint: CGPoint) {
        let state = contextState()
        let labelText = baseName(source).trimmingCharacters(in: .whitespacesAndNewlines)
        let title = labelText.isEmpty ? Copy.Context.dragContextTip : labelText
        if state.dragChip == nil {
            let th = Settings.shared.theme
            let font = Tokens.font(Tokens.nameStrip)
            let measured = (title as NSString).size(withAttributes: [.font: font]).width
            let w = min(220, max(88, measured + 38))
            let h: CGFloat = 28
            let (panel, content) = glass(NSSize(width: w, height: h), radius: h / 2)
            let icon = NSImageView(frame: NSRect(x: 10, y: 7, width: 14, height: 14))
            icon.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
            icon.contentTintColor = Tokens.accent
            content.addSubview(icon)
            let tf = NSTextField(labelWithString: title)
            tf.font = font
            tf.textColor = th.ink(Tokens.inkPrimary)
            tf.lineBreakMode = .byTruncatingTail
            tf.frame = NSRect(x: 28, y: 6, width: w - 38, height: 16)
            content.addSubview(tf)
            panel.wantsLayer = true
            panel.layer?.shadowColor = NSColor.black.cgColor
            panel.layer?.shadowOpacity = solidMaterials ? 0 : (th.light ? 0.16 : 0.42)
            panel.layer?.shadowRadius = 12
            panel.layer?.shadowOffset = CGSize(width: 0, height: -4)
            panel.layer?.zPosition = 7
            addSubview(panel)
            state.dragChip = panel
        }
        if let chip = state.dragChip {
            let x = min(max(8, viewPoint.x + 14), max(8, bounds.width - chip.frame.width - 8))
            let y = min(max(8, viewPoint.y + 14), max(8, bounds.height - chip.frame.height - 8))
            chip.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        }
    }

    // MARK: - Target Drop Ring

    func showContextDropRing(on target: Tile) {
        let state = contextState()
        guard let hostLayer = layer else { return }
        let frameInView = cam.toView(target.layer.frame)
        let out: CGFloat = highContrast ? 2.5 : 2.0
        let ringRect = frameInView.insetBy(dx: -out, dy: -out)
        let cornerRadius = max(4, Chrome.radius * target.zoom * cam.scale + out)

        if state.ringTarget === target, let ring = state.ringLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.frame = ringRect
            ring.cornerRadius = cornerRadius
            CATransaction.commit()
            return
        }

        let isNew = state.ringLayer == nil
        let ring = state.ringLayer ?? CALayer()
        ring.name = "contextDropRing"
        ring.borderWidth = highContrast ? 2.5 : 2.0
        ring.borderColor = Tokens.accent.cgColor
        ring.backgroundColor = Tokens.accent.withAlphaComponent(0.06).cgColor
        ring.cornerCurve = .continuous
        ring.zPosition = 4
        ring.actions = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull()]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = ringRect
        ring.cornerRadius = cornerRadius
        if isNew {
            ring.opacity = 0
            hostLayer.addSublayer(ring)
        }
        CATransaction.commit()

        state.ringLayer = ring
        state.ringTarget = target

        let duration = Tokens.time(0.08)
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = ring.presentation()?.opacity ?? ring.opacity
        anim.toValue = 1
        anim.duration = duration
        anim.timingFunction = easeOut
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.opacity = 1
        CATransaction.commit()
        ring.add(anim, forKey: "fade")
        haptic(.snap)
    }

    func clearContextDropRing() {
        let state = contextState()
        state.ringTarget = nil
        guard let ring = state.ringLayer else { return }
        state.ringLayer = nil
        ring.removeAllAnimations()
        ring.removeFromSuperlayer()
    }

    // MARK: - Context Dispatch

    func sendTileContext(from source: Tile, to target: Tile, pasteboard: NSPasteboard? = nil) {
        let fallbackTitle = isConcealed(source) ? Copy.Strip.hiddenTitle : baseName(source)
        if let resolver = contextState().payloadResolver {
            resolver(source) { [weak self] payload in
                guard let self else { return }
                guard let payload else {
                    self.showToast(Copy.Context.dropNoLink)
                    return
                }
                self.sendContext(from: source, to: target, payload: payload, pasteboard: pasteboard)
            }
            return
        }
        guard let pid = source.pid else {
            return sendContext(
                from: source, to: target,
                payload: .markdownLink(title: fallbackTitle, url: ""),
                pasteboard: pasteboard)
        }
        let wid = source.id
        let knownAX = source.ax
        axQueue.async { [weak self] in
            let urlString =
                axWindow(wid, pid: pid, known: knownAX).flatMap { w in
                    pageLink(axString(w, kAXDocumentAttribute))
                        ?? pageLink(addressField(w).flatMap { axString($0, kAXValueAttribute) })
                }?.absoluteString ?? ""
            DispatchQueue.main.async {
                guard let self, !Tile.quitting, self.tiles[target.id] === target, !target.closing else { return }
                if urlString.isEmpty && fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.showToast(Copy.Context.dropNoLink)
                    return
                }
                self.sendContext(
                    from: source, to: target,
                    payload: .markdownLink(title: fallbackTitle, url: urlString),
                    pasteboard: pasteboard)
            }
        }
    }

    func sendCaptureCardContext(
        artifact: CaptureArtifact, to target: Tile, pasteboard: NSPasteboard? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard FileManager.default.fileExists(atPath: artifact.fileURL.path) else {
            showToast(Copy.Capture.writeFailed)
            completion?(false)
            return
        }
        sendContext(
            from: target, to: target, payload: .imageFile(artifact.fileURL),
            pasteboard: pasteboard, completion: completion)
    }

    /// Writes the payload to the pasteboard, focuses `target`, posts one clean `⌘V` (or calls `contextPasteSink`),
    /// and displays the `"Sent to <App>"` glass micro-pill near `target`'s strip.
    func sendContext(
        from source: Tile, to target: Tile, payload: ContextDropPayload,
        pasteboard: NSPasteboard? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        let board = pasteboard ?? (hooks ? linkBoard : .general)
        writeContextPayload(payload, to: board)

        let appName = target.app?.localizedName ?? baseName(target)
        let label = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayApp = label.isEmpty ? "Window" : label

        jump(to: target)

        if let sink = contextState().pasteSink {
            sink(target, payload)
            haptic(.pass)
            showSentMicroPill(appName: displayApp, near: target)
            announceContext(Copy.Context.sent(to: displayApp))
            log("context: sent \(payloadKindName(payload)) from \(source.id) to \(target.id)")
            completion?(true)
        } else if hooks {
            haptic(.pass)
            showSentMicroPill(appName: displayApp, near: target)
            announceContext(Copy.Context.sent(to: displayApp))
            log("context: sent \(payloadKindName(payload)) from \(source.id) to \(target.id)")
            completion?(false)
        } else if AXIsProcessTrusted() {
            haptic(.pass)
            showSentMicroPill(appName: displayApp, near: target)
            announceContext(Copy.Context.sent(to: displayApp))
            log("context: sent \(payloadKindName(payload)) from \(source.id) to \(target.id)")
            whenFocused(target) { [weak self] focused in
                guard let self, focused, self.tiles[target.id] === target, !target.closing else {
                    completion?(false)
                    return
                }
                completion?(self.postPasteKeystroke())
            }
        } else {
            showToast(Copy.Context.ocrNoAccess)
            completion?(false)
        }
    }

    private func payloadKindName(_ payload: ContextDropPayload) -> String {
        switch payload {
        case .markdownLink: return "link"
        case .imageFile: return "file"
        }
    }

    private func writeContextPayload(_ payload: ContextDropPayload, to board: NSPasteboard) {
        board.clearContents()
        switch payload {
        case .markdownLink(let title, let url):
            let formatted = ContextDropFormatter.markdownLink(title: title, url: url)
            board.setString(formatted, forType: .string)
        case .imageFile(let url):
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if let data = try? Data(contentsOf: url) {
                item.setData(data, forType: .png)
                if let img = NSImage(data: data), let tiff = img.tiffRepresentation {
                    item.setData(tiff, forType: .tiff)
                }
            }
            board.writeObjects([item])
        }
    }

    private func postPasteKeystroke() -> Bool {
        guard let src = CGEventSource(stateID: .hidSystemState),
            let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
            let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Sent Micro-Pill

    func showSentMicroPill(appName: String, near target: Tile) {
        let state = contextState()
        state.sentPillGen &+= 1
        let gen = state.sentPillGen
        state.sentPill?.removeFromSuperview()
        state.sentPill = nil

        let th = Settings.shared.theme
        let text = Copy.Context.sent(to: appName)
        let font = Tokens.font(Tokens.nameStrip)
        let textW = (text as NSString).size(withAttributes: [.font: font]).width
        let w = min(280, max(112, textW + 42))
        let h: CGFloat = 28
        let (panel, content) = glass(NSSize(width: w, height: h), radius: h / 2)

        let icon = NSImageView(frame: NSRect(x: 10, y: 7, width: 14, height: 14))
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        icon.contentTintColor = Tokens.semanticText(named: "Green", light: th.light)
        content.addSubview(icon)

        let tf = NSTextField(labelWithString: text)
        tf.font = font
        tf.textColor = th.ink(Tokens.inkPrimary)
        tf.lineBreakMode = .byTruncatingTail
        tf.frame = NSRect(x: 28, y: 6, width: w - 38, height: 16)
        content.addSubview(tf)

        panel.wantsLayer = true
        panel.layer?.shadowColor = NSColor.black.cgColor
        panel.layer?.shadowOpacity = solidMaterials ? 0 : (th.light ? 0.14 : 0.38)
        panel.layer?.shadowRadius = 12
        panel.layer?.shadowOffset = CGSize(width: 0, height: -4)

        let targetCam = fly?.to ?? cam
        let r = targetCam.toView(target.layer.frame)
        let x = min(max(12, r.midX - w / 2), max(12, bounds.width - w - 12))
        let topPad = centeredTopSafeInset()
        var maxY = max(12, bounds.height - h - topPad)
        let lo = x - 8
        let hi = x + w + 8
        for bar in [toolbar, focusBar, recordingPill] {
            guard let bar, !bar.isHidden, bar.alphaValue > 0.01,
                bar.frame.minX < hi, bar.frame.maxX > lo,
                bar.frame.midY > bounds.midY
            else { continue }
            maxY = min(maxY, max(12, bar.frame.minY - h - 8))
        }
        let idealY = r.maxY + CanvasView.header + 8
        let y = min(max(12, idealY), maxY)
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        panel.setAccessibilityRole(.staticText)
        panel.setAccessibilityLabel(text)
        addSubview(panel)
        state.sentPill = panel

        if !calm, let layer = panel.layer {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = -4
            slide.toValue = 0
            slide.duration = Tokens.time(0.14)
            slide.timingFunction = easeOut
            layer.add(slide, forKey: "pillSlide")
        }
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Tokens.time(0.14)
            ctx.timingFunction = easeOut
            panel.animator().alphaValue = 1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self, weak panel] in
            guard let self, let panel, self.contextState().sentPillGen == gen else { return }
            NSAnimationContext.runAnimationGroup(
                { ctx in
                    ctx.duration = Tokens.time(0.10)
                    ctx.timingFunction = easeOut
                    panel.animator().alphaValue = 0
                },
                completionHandler: { [weak self, weak panel] in
                    panel?.removeFromSuperview()
                    guard let self, self.contextState().sentPillGen == gen else { return }
                    self.contextState().sentPill = nil
                })
        }
    }

    // MARK: - On-Demand Vision OCR

    /// Copies recognized text from the target window's live IOSurface to the clipboard ONLY (never auto-pastes).
    func ocrWindowText(
        for explicit: Tile? = nil, pasteboard: NSPasteboard? = nil,
        completion: ((ContextDropOCRResult?) -> Void)? = nil
    ) {
        guard let t = targetForCapture(explicit: explicit) else {
            showToast(Copy.Context.ocrNoWindow)
            completion?(nil)
            return
        }
        if isConcealed(t) {
            showToast(Copy.Context.ocrHiddenBlocked)
            completion?(nil)
            return
        }
        let (src, rect) = latestSurface(for: t)
        let surf = src as? IOSurface
        surf?.incrementUseCount()
        ocrQueue.async { [weak self] in
            defer { surf?.decrementUseCount() }
            guard let cg = snapshotSurface(src, contentsRect: rect, maxDim: .greatestFiniteMagnitude) else {
                DispatchQueue.main.async {
                    self?.showToast(Copy.Context.ocrFailed)
                    completion?(nil)
                }
                return
            }
            ContextDropOCR.recognizeText(in: cg) { [weak self] result in
                guard let self else {
                    completion?(nil)
                    return
                }
                switch result {
                case .failure:
                    self.showToast(Copy.Context.ocrFailed)
                    completion?(nil)
                case .success(let ocr):
                    self.finishOCRResult(ocr, tile: t, pasteboard: pasteboard, completion: completion)
                }
            }
        }
    }

    /// Runs Vision OCR directly on an image (used by CaptureCardOverlay's "Copy Text" button and offscreen tests).
    func ocrImage(
        _ image: CGImage, tile: Tile? = nil, pasteboard: NSPasteboard? = nil,
        completion: ((ContextDropOCRResult?) -> Void)? = nil
    ) {
        ContextDropOCR.recognizeText(in: image) { [weak self] result in
            guard let self else {
                completion?(nil)
                return
            }
            switch result {
            case .failure:
                self.showToast(Copy.Context.ocrFailed)
                completion?(nil)
            case .success(let ocr):
                self.finishOCRResult(ocr, tile: tile, pasteboard: pasteboard, completion: completion)
            }
        }
    }

    private func finishOCRResult(
        _ ocr: ContextDropOCRResult, tile: Tile?, pasteboard: NSPasteboard?,
        completion: ((ContextDropOCRResult?) -> Void)?
    ) {
        guard ocr.lineCount > 0, !ocr.text.isEmpty else {
            haptic(.limit)
            showToast(Copy.Context.ocrEmpty)
            announceContext(Copy.Context.ocrVoiceEmpty)
            completion?(ocr)
            return
        }
        let board = pasteboard ?? (hooks ? linkBoard : .general)
        board.clearContents()
        board.setString(ocr.text, forType: .string)

        if let tile, tiles[tile.id] === tile, !calm {
            flashOCRBoxes(ocr.boxes, on: tile)
        }
        haptic(.pass)
        showToast(Copy.Context.ocrCopied(ocr.lineCount))
        announceContext(Copy.Context.ocrVoiceCopied(ocr.lineCount))
        log("context: ocr copied \(ocr.lineCount) line(s)")
        completion?(ocr)
    }

    private func flashOCRBoxes(_ boxes: [CGRect], on tile: Tile) {
        guard !boxes.isEmpty, let hostLayer = layer else { return }
        let state = contextState()
        state.ocrFlashGen &+= 1
        let gen = state.ocrFlashGen
        state.ocrFlashLayer?.removeAllAnimations()
        state.ocrFlashLayer?.removeFromSuperlayer()

        let rect = cam.toView(tile.layer.frame)
        guard rect.width > 4, rect.height > 4 else { return }

        let path = CGMutablePath()
        for norm in boxes.prefix(120) {
            let box = CGRect(
                x: norm.minX * rect.width - 1,
                y: norm.minY * rect.height - 1,
                width: max(2, norm.width * rect.width + 2),
                height: max(2, norm.height * rect.height + 2))
            path.addRoundedRect(in: box, cornerWidth: 2, cornerHeight: 2)
        }
        let overlay = CAShapeLayer()
        overlay.name = "ocrFlashLayer"
        overlay.frame = rect
        overlay.cornerRadius = max(2, Chrome.radius * tile.zoom * cam.scale)
        overlay.cornerCurve = .continuous
        overlay.masksToBounds = true
        overlay.path = path
        overlay.lineWidth = 1
        overlay.strokeColor = Tokens.accent.withAlphaComponent(0.65).cgColor
        overlay.fillColor = Tokens.accent.withAlphaComponent(0.10).cgColor
        overlay.opacity = 0
        hostLayer.addSublayer(overlay)
        state.ocrFlashLayer = overlay

        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 0.95
        anim.toValue = 0
        anim.duration = Tokens.time(0.22)
        anim.timingFunction = easeOut
        overlay.add(anim, forKey: "ocrFlash")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self, weak overlay] in
            overlay?.removeFromSuperlayer()
            guard let self, self.contextState().ocrFlashGen == gen else { return }
            self.contextState().ocrFlashLayer = nil
        }
    }

    private func announceContext(_ message: String) {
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
