// End-to-end issue reporter and privacy-scrubbed diagnostic ZIP exporter.
// Collects logs, crash reports, display topology, resource/energy metrics, MetalFX status, canvas counts,
// browser/audio/bridge state, and sanitized layout/scenes snapshots into a mode-0700 temp folder, packs them
// via a pure-Swift PKZIP builder, and deletes all temporary files as soon as the sheet closes or the app quits.
import AppKit
import CoreGraphics
import Foundation
import Metal
import MetalFX
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Privacy Redactor

enum DiagnosticsRedactor {
    private static let userPathRegex = try? NSRegularExpression(
        pattern: #"(/Users/|file:///Users/)[^/\n\r"'(),:\[\]]+"#, options: [.caseInsensitive])
    private static let emailRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#)
    private static let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>\])},;]+"#)
    private static let tokenRegex = try? NSRegularExpression(
        pattern:
            #"\b(?:[0-9a-fA-F]{32,}|eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,})\b"#
    )
    private static let bearerRegex = try? NSRegularExpression(
        pattern:
            #"(?i)(?:["']?(?:authorization|token|api[_-]?key|access[_-]?token|secret)["']?\s*[:=]\s*["']?(?:bearer\s+)?|bearer\s+)[^\s"'&,;}]+"#
    )
    private static let quotedTitleRegex = try? NSRegularExpression(
        pattern: #"(?:title|name|tab|window)=("([^"\\]|\\.)*"|'([^'\\]|\\.)*')"#,
        options: [.caseInsensitive])
    private static let logNamedLineRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(scene|profile|song|track|artist|renamed)\s*[:=]\s*[^\n\r,;]+"#)

    static func redact(_ text: String, enabled: Bool) -> String {
        guard enabled, !text.isEmpty else { return text }
        var out = text
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if !home.isEmpty && home != "/" {
            out = out.replacingOccurrences(of: home, with: "~", options: .caseInsensitive)
        }
        let user = NSUserName()
        if user.count >= 2 && user != "root" {
            out = out.replacingOccurrences(of: "/Users/\(user)", with: "/Users/<user>", options: .caseInsensitive)
        }
        let fullName = NSFullUserName()
        if fullName.count >= 3 && fullName != user {
            out = out.replacingOccurrences(of: fullName, with: "<user>", options: .caseInsensitive)
        }
        out = replace(userPathRegex, in: out, with: "/Users/<user>")
        out = replace(emailRegex, in: out, with: "<redacted-email>")
        out = replace(urlRegex, in: out, with: "<redacted-url>")
        out = replace(bearerRegex, in: out, with: "<redacted-token>")
        out = replace(quotedTitleRegex, in: out, with: "title=\"<redacted>\"")
        out = replace(logNamedLineRegex, in: out, with: "$1=<redacted>")
        out = replace(tokenRegex, in: out, with: "<redacted-token>")
        return out
    }

    static func redactJSONObject(_ obj: Any, enabled: Bool) -> Any {
        guard enabled else { return obj }
        if let dict = obj as? [String: Any] {
            var out: [String: Any] = [:]
            var titleIdx = 1
            var domainIdx = 1
            for (k, v) in dict {
                let lk = k.lowercased()
                if lk == "titles" || lk == "names" {
                    if let sub = v as? [String: Any] {
                        var anon: [String: Any] = [:]
                        for sk in sub.keys.sorted() {
                            anon[sk] = lk == "titles" ? "Window-\(titleIdx)" : "Name-\(titleIdx)"
                            titleIdx += 1
                        }
                        out[k] = anon
                    } else {
                        out[k] = redactJSONObject(v, enabled: true)
                    }
                } else if lk == "title" || lk == "customname" || lk == "name" || lk == "appname" || lk == "profile"
                    || lk == "domainhint" || lk == "domain" || lk == "host" || lk == "titletokens"
                    || lk == "url" || lk == "href" || lk == "faviconurl" || lk == "path" || lk == "filepath"
                    || lk == "email"
                {
                    if v is String {
                        if lk.contains("domain") || lk == "host" {
                            out[k] = "domain-\(domainIdx).example"
                            domainIdx += 1
                        } else if lk == "url" || lk == "href" || lk == "faviconurl" {
                            out[k] = "<redacted-url>"
                        } else if lk == "path" || lk == "filepath" {
                            out[k] = "<redacted-path>"
                        } else if lk == "email" {
                            out[k] = "<redacted-email>"
                        } else if lk == "profile" {
                            out[k] = "Profile-\(titleIdx)"
                            titleIdx += 1
                        } else {
                            out[k] = "Window-\(titleIdx)"
                            titleIdx += 1
                        }
                    } else if lk == "titletokens", let arr = v as? [Any] {
                        out[k] = arr.enumerated().map { "tok-\($0.offset + 1)" }
                    } else {
                        out[k] = redactJSONObject(v, enabled: true)
                    }
                } else {
                    out[k] = redactJSONObject(v, enabled: true)
                }
            }
            return out
        }
        if let arr = obj as? [Any] {
            return arr.map { redactJSONObject($0, enabled: true) }
        }
        if let s = obj as? String {
            return redact(s, enabled: true)
        }
        return obj
    }

    static func sanitizeJSONData(_ data: Data, enabled: Bool) -> Data {
        guard enabled else { return data }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
            let out = try? JSONSerialization.data(
                withJSONObject: redactJSONObject(obj, enabled: true),
                options: [.prettyPrinted, .sortedKeys])
        else {
            // Fail closed when redaction is enabled so corrupt JSON never leaks raw window titles or profiles.
            return Data("{\n  \"redacted\": true,\n  \"error\": \"unparseable-json-omitted\"\n}\n".utf8)
        }
        return out
    }

    private static func replace(_ regex: NSRegularExpression?, in s: String, with replacement: String) -> String {
        guard let regex else { return s }
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return regex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: replacement)
    }
}

// MARK: - Pure-Swift PKZIP Builder (Zero Subprocesses)

enum ZipArchiveBuilder {
    struct Entry {
        let name: String
        let data: Data
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    static func build(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        let (dosTime, dosDate) = dosTimestamp(Date())

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let raw = entry.data
            let crc = crc32(raw)
            let compressed: Data
            let method: UInt16
            if raw.count >= 64, let z = try? (raw as NSData).compressed(using: .zlib) as Data, z.count < raw.count {
                compressed = z
                method = 8  // raw DEFLATE (NSData .zlib emits raw RFC 1951 deflate stream)
            } else {
                compressed = raw
                method = 0  // STORE
            }

            let localOffset = UInt32(out.count)
            // Local file header (PK\x03\x04)
            appendU32(&out, 0x0403_4B50)
            appendU16(&out, 20)  // version needed
            appendU16(&out, 0x0800)  // UTF-8 filename flag
            appendU16(&out, method)
            appendU16(&out, dosTime)
            appendU16(&out, dosDate)
            appendU32(&out, crc)
            appendU32(&out, UInt32(compressed.count))
            appendU32(&out, UInt32(raw.count))
            appendU16(&out, UInt16(nameData.count))
            appendU16(&out, 0)  // extra length
            out.append(nameData)
            out.append(compressed)

            // Central directory header (PK\x01\x02)
            appendU32(&central, 0x0201_4B50)
            appendU16(&central, 20)  // version made by
            appendU16(&central, 20)  // version needed
            appendU16(&central, 0x0800)  // UTF-8 filename flag
            appendU16(&central, method)
            appendU16(&central, dosTime)
            appendU16(&central, dosDate)
            appendU32(&central, crc)
            appendU32(&central, UInt32(compressed.count))
            appendU32(&central, UInt32(raw.count))
            appendU16(&central, UInt16(nameData.count))
            appendU16(&central, 0)  // extra
            appendU16(&central, 0)  // comment
            appendU16(&central, 0)  // disk
            appendU16(&central, 0)  // internal attrs
            appendU32(&central, 0)  // external attrs
            appendU32(&central, localOffset)
            central.append(nameData)
        }

        let cdOffset = UInt32(out.count)
        out.append(central)

        // End of central directory record (PK\x05\x06)
        appendU32(&out, 0x0605_4B50)
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(entries.count))
        appendU16(&out, UInt16(entries.count))
        appendU32(&out, UInt32(central.count))
        appendU32(&out, cdOffset)
        appendU16(&out, 0)
        return out
    }

    private static func appendU16(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendU32(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func dosTimestamp(_ date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max(0, (c.year ?? 2026) - 1980), 127)
        let time = UInt16(((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2))
        let day = UInt16((year << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1))
        return (time, day)
    }
}

// MARK: - Diagnostic Snapshot & Collector

struct CanvasDiagSnapshot {
    var tileCount = 0
    var liveTileCount = 0
    var stackCount = 0
    var zoomPct = 100
    var inFocus = false
    var inSplit = false
    var inZen = false
    var inPiP = false
    var locks = "none"
    var audioActive = false
    var bridgeConnected = false
    var stageCount = 0
    var displayGateRemaining = 0.0
    var themeName = "Graphite"
    var worldVariant = 0
    var cachedWorldMB = 0.0
    var cachedWorldCount = 0
}

struct DiagnosticBundle {
    let tempDir: URL
    let zipURL: URL
    let zipSizeBytes: Int
    let summaryMarkdown: String
    let crashCount: Int
    let hasLogs: Bool
    let hasLayout: Bool
}

enum IssueReporter {
    static let tempPrefix = "chukki-diagnostics-"

    static func hardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return "Mac" }
        return String(cString: buf)
    }

    static func displaySummary() -> [[String: Any]] {
        NSScreen.screens.enumerated().map { idx, scr in
            let id = (scr.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return [
                "index": idx,
                "displayID": id,
                "points": "\(Int(scr.frame.width))x\(Int(scr.frame.height))",
                "scale": Double(scr.backingScaleFactor),
                "maxFPS": scr.maximumFramesPerSecond,
                "isMain": scr == NSScreen.main,
            ]
        }
    }

    static func nonDefaultSettings() -> [String: Any] {
        let s = Settings.shared
        let pairs: [(String, Any)] = [
            ("theme", s.theme.name),
            ("finish", s.finish.rawValue),
            ("glassStrength", s.string(.glassStrength)),
            ("glassTint", s.string(.glassTint)),
            ("seeThrough", s.bool(.seeThrough)),
            ("gridStyle", s.gridStyle.rawValue),
            ("bgVariant", s.bgVariantIndex),
            ("bgParallax", s.string(.bgParallax)),
            ("liveWindows", s.string(.liveWindows)),
            ("saverEvery", s.string(.saverEvery)),
            ("batterySaver", s.string(.batterySaver)),
            ("fullScreen", s.bool(.fullScreen)),
            ("motion", s.bool(.motion)),
            ("haptics", s.string(.haptics)),
            ("soundFX", s.string(.soundFX)),
            ("extensionBridge", s.bool(.extensionBridge)),
            ("autoRescueDRM", s.bool(.autoRescueDRM)),
            ("browserEngines", s.string(.browserEngines)),
            ("disabledBrowsers", s.string(.disabledBrowsers)),
            ("toolbarPlace", s.string(.toolbarPlace)),
            ("focusBackdrop", s.string(.focusBackdrop)),
        ]
        return Dictionary(uniqueKeysWithValues: pairs)
    }

    static func collectBundle(
        note: String,
        redact: Bool,
        canvasSnap: CanvasDiagSnapshot,
        existingDir: URL? = nil,
        displaysSnapshot: [[String: Any]]? = nil,
        settingsSnapshot: [String: Any]? = nil,
        runningBrowsersSnapshot: [String]? = nil
    ) -> DiagnosticBundle? {
        flushLog()
        let fm = FileManager.default
        let workDir: URL
        if let existingDir {
            workDir = existingDir
            if let old = try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil) {
                for u in old { try? fm.removeItem(at: u) }
            }
        } else {
            workDir = fm.temporaryDirectory.appendingPathComponent("\(tempPrefix)\(UUID().uuidString)")
        }
        try? fm.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)

        let energy = EnergyTracker.readProcess()
        let power = EnergyTracker.readSystemPower()
        let metalDev = MTLCreateSystemDefaultDevice()
        let metalName = metalDev?.name ?? "Unavailable"
        let metalFXReady = metalDev.map { MTLFXSpatialScalerDescriptor.supportsDevice($0) } ?? false
        let memMB = footprintMB()
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024 * 1024 * 1024)
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let screenGranted = CGPreflightScreenCaptureAccess()
        let axGranted = AXIsProcessTrusted()
        let displays = displaysSnapshot ?? displaySummary()
        let settings = settingsSnapshot ?? nonDefaultSettings()

        // Read recent logs & tail warnings/slow frames.
        var entries: [ZipArchiveBuilder.Entry] = []
        var warningTail: [String] = []
        var hasLogs = false
        for name in ["run.log", "run-prev.log"] {
            let url = outDir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
            hasLogs = true
            let rawText = String(decoding: data.suffix(512_000), as: UTF8.self)
            let cleaned = DiagnosticsRedactor.redact(rawText, enabled: redact)
            entries.append(.init(name: name, data: Data(cleaned.utf8)))
            if name == "run.log" {
                let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: true)
                warningTail = lines.filter { line in
                    let l = line.lowercased()
                    return l.contains("slow:") || l.contains("fail") || l.contains("error") || l.contains("warn")
                        || l.contains("crash") || l.contains("drm")
                }.suffix(20).map(String.init)
            }
        }

        // Sanitized layout & scenes JSON (+ .bak health).
        var hasLayout = false
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Chukki")
        var backupHealth: [String: Bool] = [:]
        if let appSupport {
            for (src, dst) in [
                ("layout.json", "layout-sanitized.json"),
                ("scenes.json", "scenes-sanitized.json"),
            ] {
                let u = appSupport.appendingPathComponent(src)
                let bak = appSupport.appendingPathComponent(src + ".bak")
                backupHealth[src + ".bak"] = fm.fileExists(atPath: bak.path)
                guard let data = try? Data(contentsOf: u) else { continue }
                hasLayout = true
                entries.append(.init(name: dst, data: DiagnosticsRedactor.sanitizeJSONData(data, enabled: redact)))
            }
        }

        // Recent crash reports (<= 7 days, max 3).
        var crashCount = 0
        let crashDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        if let items = try? fm.contentsOfDirectory(
            at: crashDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        {
            let cutoff = Date().addingTimeInterval(-7 * 86_400)
            let matched =
                items
                .filter {
                    let n = $0.lastPathComponent
                    return n.hasPrefix("Chukki") && (n.hasSuffix(".ips") || n.hasSuffix(".crash"))
                }
                .compactMap { u -> (URL, Date)? in
                    let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    guard let d, d >= cutoff else { return nil }
                    return (u, d)
                }
                .sorted { $0.1 > $1.1 }
                .prefix(3)
            for (u, _) in matched {
                guard let d = try? Data(contentsOf: u) else { continue }
                let text = DiagnosticsRedactor.redact(
                    String(decoding: d.prefix(400_000), as: UTF8.self), enabled: redact)
                entries.append(.init(name: "crashes/\(u.lastPathComponent)", data: Data(text.utf8)))
                crashCount += 1
            }
        }

        // Running browser count summary (no window titles).
        let knownBrowsers = Set(BrowserRegistry.shared.installedBrowsers().map(\.bundleID))
        let runningBrowsers =
            runningBrowsersSnapshot
            ?? NSWorkspace.shared.runningApplications
            .compactMap(\.bundleIdentifier)
            .filter { knownBrowsers.contains($0) }
            .sorted()

        let isoStamp = ISO8601DateFormatter().string(from: Date())
        let fileStamp = isoStamp.replacingOccurrences(of: ":", with: "-")
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayLines = displays.map { d in
            "- Display \(d["index"] ?? 0): \(d["points"] ?? "?") @\(d["scale"] ?? 1)x, \(d["maxFPS"] ?? 60) Hz"
                + ((d["isMain"] as? Bool) == true ? " (main)" : "")
        }.joined(separator: "\n")

        var md: [String] = [
            "# Chukki Diagnostic Report",
            "",
            "- Generated: \(isoStamp)",
            "- Version: \(Copy.Pref.versionDisplay)",
            "- macOS: \(osVer)",
            "- Hardware: \(hardwareModel()) (\(cpus) cores, \(String(format: "%.1f", ramGB)) GB RAM)",
            "- GPU: \(metalName) (MetalFX spatial scaler: \(metalFXReady ? "available" : "unavailable"))",
            "- Permissions: Screen Recording = \(screenGranted ? "granted" : "missing"), Accessibility = \(axGranted ? "granted" : "missing")",
            "- Redaction: \(redact ? "on (paths, titles, emails, URLs scrubbed)" : "off")",
            "",
        ]
        if !trimmedNote.isEmpty {
            md += ["## User Note", "", DiagnosticsRedactor.redact(trimmedNote, enabled: redact), ""]
        }
        md += [
            "## Displays & Stage",
            "",
            displayLines.isEmpty ? "- None reported" : displayLines,
            "- Hidden stage displays: \(canvasSnap.stageCount), DisplayGate remaining: \(String(format: "%.2f", canvasSnap.displayGateRemaining)) s",
            "",
            "## Resources & Power",
            "",
            "- Memory footprint: \(memMB >= 0 ? "\(memMB) MB" : "unknown")",
            "- World texture cache: \(String(format: "%.1f", canvasSnap.cachedWorldMB)) MB (\(canvasSnap.cachedWorldCount) active)",
            "- Thermal state: \(power.thermal), Low Power Mode: \(power.lowPower ? "on" : "off"), Power: \(power.onAC ? "AC" : "Battery")\(power.batteryPct.map { " (\($0)%)" } ?? "")",
            "- Process writes: \(energy.map { "\($0.logicalWritesBytes / 1024) KB" } ?? "unknown"), wakeups: \(energy.map { "\($0.pkgIdleWakeups)" } ?? "unknown")",
            "",
            "## Canvas & Browsers",
            "",
            "- Theme: \(canvasSnap.themeName) (variant \(canvasSnap.worldVariant + 1))",
            "- Tiles: \(canvasSnap.tileCount) total, \(canvasSnap.liveTileCount) live, \(canvasSnap.stackCount) stacks, zoom \(canvasSnap.zoomPct)%",
            "- Modes: focus=\(canvasSnap.inFocus), split=\(canvasSnap.inSplit), zen=\(canvasSnap.inZen), pip=\(canvasSnap.inPiP), locks=\(canvasSnap.locks)",
            "- Media active: \(canvasSnap.audioActive), ExtensionBridge connected: \(canvasSnap.bridgeConnected)",
            "- Running supported browsers: \(runningBrowsers.isEmpty ? "none" : runningBrowsers.joined(separator: ", "))",
            "- Crash reports attached: \(crashCount)",
            "",
            "## Settings Snapshot",
            "",
        ]
        for k in settings.keys.sorted() {
            md.append("- \(k): \(settings[k] ?? "")")
        }
        if !warningTail.isEmpty {
            md += ["", "## Recent Warnings / Slow Frames (run.log)", "", "```"]
            md.append(contentsOf: warningTail)
            md.append("```")
        }
        let summaryMD = md.joined(separator: "\n") + "\n"
        entries.insert(.init(name: "summary.md", data: Data(summaryMD.utf8)), at: 0)

        let diagDict: [String: Any] = [
            "generated": isoStamp,
            "version": Copy.Pref.versionDisplay,
            "os": osVer,
            "hardware": hardwareModel(),
            "cpuCores": cpus,
            "ramGB": round(ramGB * 10) / 10,
            "gpu": metalName,
            "metalFX": metalFXReady,
            "permissions": ["screenRecording": screenGranted, "accessibility": axGranted],
            "redacted": redact,
            "displays": displays,
            "stageCount": canvasSnap.stageCount,
            "displayGateRemaining": canvasSnap.displayGateRemaining,
            "memoryFootprintMB": memMB,
            "worldCacheMB": canvasSnap.cachedWorldMB,
            "thermal": power.thermal,
            "lowPower": power.lowPower,
            "onAC": power.onAC,
            "canvas": [
                "theme": canvasSnap.themeName,
                "variant": canvasSnap.worldVariant,
                "tiles": canvasSnap.tileCount,
                "liveTiles": canvasSnap.liveTileCount,
                "stacks": canvasSnap.stackCount,
                "zoomPct": canvasSnap.zoomPct,
                "inFocus": canvasSnap.inFocus,
                "inSplit": canvasSnap.inSplit,
                "inZen": canvasSnap.inZen,
                "inPiP": canvasSnap.inPiP,
                "locks": canvasSnap.locks,
                "audioActive": canvasSnap.audioActive,
                "bridgeConnected": canvasSnap.bridgeConnected,
            ],
            "runningBrowsers": runningBrowsers,
            "backupHealth": backupHealth,
            "settings": settings,
            "crashCount": crashCount,
        ]
        if let json = try? JSONSerialization.data(
            withJSONObject: diagDict, options: [.prettyPrinted, .sortedKeys])
        {
            entries.insert(.init(name: "diagnostics.json", data: json), at: 1)
        }

        let zipData = ZipArchiveBuilder.build(entries)
        let zipURL = workDir.appendingPathComponent("Chukki-Diagnostics-\(fileStamp).zip")
        do {
            try zipData.write(to: zipURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zipURL.path)
        } catch {
            if existingDir == nil { try? fm.removeItem(at: workDir) }
            log("diagnostics: failed to write zip: \(error.localizedDescription)")
            return nil
        }

        return DiagnosticBundle(
            tempDir: workDir, zipURL: zipURL, zipSizeBytes: zipData.count,
            summaryMarkdown: summaryMD, crashCount: crashCount, hasLogs: hasLogs, hasLayout: hasLayout)
    }

    static func formatBytes(_ n: Int) -> String {
        if n < 1024 { return "\(n) B" }
        if n < 1_048_576 { return "\(String(format: "%.1f", Double(n) / 1024.0)) KB" }
        return "\(String(format: "%.2f", Double(n) / 1_048_576.0)) MB"
    }

    static func githubIssueURL(summary: String) -> URL? {
        var comps = URLComponents(string: "https://github.com/ganapativs/chukki/issues/new")
        let shortBody =
            String(summary.prefix(1500))
            + "\n\n_(Attach the saved `Chukki-Diagnostics.zip` file here.)_"
        comps?.queryItems = [
            URLQueryItem(name: "title", value: "Issue report (Chukki \(Copy.Pref.versionNumber))"),
            URLQueryItem(name: "body", value: shortBody),
        ]
        return comps?.url
    }

    #if HOOKS
        static func selfCheck() {
            // 1. Privacy redaction removes home path, username, email, URL, quoted titles, bearer tokens, and long hex tokens.
            let sample =
                "user=/Users/alice/docs mail=alice@example.org url=https://private.test/secret title=\"My Bank\" tok=0123456789abcdef0123456789abcdef Authorization: Bearer secretjwt123 Bearer anotherjwt456"
            let clean = DiagnosticsRedactor.redact(sample, enabled: true)
            assert(
                !clean.contains("alice") && !clean.contains("private.test") && !clean.contains("My Bank")
                    && !clean.contains("0123456789abcdef") && !clean.contains("secretjwt123")
                    && !clean.contains("anotherjwt456"),
                "DiagnosticsRedactor strips personal info: \(clean)")
            assert(DiagnosticsRedactor.redact(sample, enabled: false) == sample, "redactor off preserves raw text")

            // 2. PKZIP structure & CRC32 check.
            let payload = Data(repeating: 0x41, count: 512)
            let zip = ZipArchiveBuilder.build([
                .init(name: "a.txt", data: payload), .init(name: "b.md", data: Data("ok".utf8)),
            ])
            assert(
                zip.count > 60 && zip[0] == 0x50 && zip[1] == 0x4B && zip[2] == 0x03 && zip[3] == 0x04,
                "PKZIP local header valid")
            let eocd = Data([0x50, 0x4B, 0x05, 0x06])
            assert(zip.range(of: eocd) != nil, "PKZIP EOCD record present")

            // 3. Collect bundle + verify guaranteed cleanup.
            let snap = CanvasDiagSnapshot(
                tileCount: 2, liveTileCount: 1, stackCount: 0, zoomPct: 100, themeName: "Graphite")
            guard let bundle = collectBundle(note: "test note", redact: true, canvasSnap: snap) else {
                assertionFailure("collectBundle returned nil")
                return
            }
            assert(
                FileManager.default.fileExists(atPath: bundle.zipURL.path) && bundle.zipSizeBytes > 100,
                "staged diagnostic zip exists")
            assert(
                bundle.summaryMarkdown.contains("Chukki Diagnostic Report")
                    && bundle.summaryMarkdown.contains("test note"), "summary.md populated")
            let session = IssueReportSession(canvasSnap: snap, existingBundle: bundle)
            session.cleanup()
            assert(
                !FileManager.default.fileExists(atPath: bundle.tempDir.path),
                "cleanup deletes staged temp dir and zip immediately")
        }
    #endif
}

// MARK: - Observable Session & Auto-Cleanup

final class IssueReportSession: ObservableObject {
    @Published var note = ""
    @Published var redactPersonalInfo = true
    @Published private(set) var bundle: DiagnosticBundle?
    @Published private(set) var preparing = true
    @Published private(set) var failed = false
    @Published var statusBadge: String?
    @Published var statusIsError = false

    let canvasSnap: CanvasDiagSnapshot
    private let stateLock = NSLock()
    private var tempDir: URL?
    private var stagedDirs: [URL] = []
    private var workItem: DispatchWorkItem?
    private var cleaned = false
    private var rebuildGen = 0
    private var madeRedacted = true
    /// The report to send. Not one with your names in it while the one without is still being made.
    var ready: DiagnosticBundle? { madeRedacted || !redactPersonalInfo ? bundle : nil }
    private let queue = DispatchQueue(label: "chukki.diagnostics", qos: .userInitiated)
    var onDismiss: (() -> Void)?

    init(canvasSnap: CanvasDiagSnapshot, existingBundle: DiagnosticBundle? = nil) {
        self.canvasSnap = canvasSnap
        if let existingBundle {
            self.bundle = existingBundle
            self.tempDir = existingBundle.tempDir
            self.preparing = false
        } else {
            Self.cleanupAllTempDirs(forceAll: false)
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(IssueReporter.tempPrefix)\(UUID().uuidString)")
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            self.tempDir = dir
            rebuild()
        }
    }

    deinit {
        cleanup(clearPublished: false)
    }

    func scheduleRebuild() {
        workItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.rebuild() }
        workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: item)
    }

    private func isCleaned() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cleaned
    }

    func rebuild() {
        guard !isCleaned() else { return }
        rebuildGen += 1
        let gen = rebuildGen
        let currentNote = note
        let currentRedact = redactPersonalInfo
        let snap = canvasSnap
        let displaysSnap = IssueReporter.displaySummary()
        let settingsSnap = IssueReporter.nonDefaultSettings()
        let knownBrowsers = Set(BrowserRegistry.shared.installedBrowsers().map(\.bundleID))
        let browsersSnap = NSWorkspace.shared.runningApplications
            .compactMap(\.bundleIdentifier)
            .filter { knownBrowsers.contains($0) }
            .sorted()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(IssueReporter.tempPrefix)\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        stateLock.lock()
        let isNowCleaned = cleaned
        if !isNowCleaned { stagedDirs.append(dir) }
        stateLock.unlock()
        guard !isNowCleaned else {
            try? FileManager.default.removeItem(at: dir)
            return
        }
        preparing = true
        failed = false
        queue.async { [weak self] in
            guard let self, !self.isCleaned() else {
                try? FileManager.default.removeItem(at: dir)
                return
            }
            let made = IssueReporter.collectBundle(
                note: currentNote, redact: currentRedact, canvasSnap: snap, existingDir: dir,
                displaysSnapshot: displaysSnap, settingsSnapshot: settingsSnap,
                runningBrowsersSnapshot: browsersSnap)
            if self.isCleaned() {
                try? FileManager.default.removeItem(at: made?.tempDir ?? dir)
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    if let d = made?.tempDir { try? FileManager.default.removeItem(at: d) }
                    return
                }
                if self.isCleaned() {
                    if let d = made?.tempDir { try? FileManager.default.removeItem(at: d) }
                    return
                }
                guard self.rebuildGen == gen else {
                    if let d = made?.tempDir, d != self.bundle?.tempDir {
                        try? FileManager.default.removeItem(at: d)
                    }
                    return
                }
                self.stateLock.lock()
                self.tempDir = made?.tempDir ?? self.tempDir
                self.stateLock.unlock()
                self.bundle = made
                self.madeRedacted = currentRedact
                self.failed = made == nil
                self.preparing = false
            }
        }
    }

    func copySummary() {
        guard let text = ready?.summaryMarkdown else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        haptic(.press)
        flashStatus(Copy.Issue.copied)
    }

    func saveZip() {
        guard let src = ready?.zipURL, let zipBytes = try? Data(contentsOf: src), !zipBytes.isEmpty else {
            flashStatus("Save failed", isError: true)
            return
        }
        let panel = NSSavePanel()
        panel.title = Copy.Issue.savePanelTitle
        panel.nameFieldStringValue = "Chukki-Diagnostics.zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, let dst = panel.url else { return }
            do {
                try zipBytes.write(to: dst, options: .atomic)
                haptic(.land)
                DispatchQueue.main.async { self?.flashStatus(Copy.Issue.saved) }
                log("diagnostics: saved zip (\(dst.lastPathComponent))")
            } catch {
                log("diagnostics: save failed: \(error.localizedDescription)")
                DispatchQueue.main.async { self?.flashStatus("Save failed", isError: true) }
            }
        }
        if let win = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: win, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    func openGitHubIssue() {
        guard let md = ready?.summaryMarkdown, let url = IssueReporter.githubIssueURL(summary: md) else { return }
        haptic(.press)
        NSWorkspace.shared.open(url)
    }

    func share(from anchor: NSView) {
        guard let b = ready else { return }
        haptic(.press)
        let picker = NSSharingServicePicker(items: [b.zipURL, b.summaryMarkdown])
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func cleanup(clearPublished: Bool = true) {
        stateLock.lock()
        guard !cleaned else {
            stateLock.unlock()
            return
        }
        cleaned = true
        let dir = tempDir
        let extras = stagedDirs
        tempDir = nil
        stagedDirs = []
        stateLock.unlock()
        workItem?.cancel()
        workItem = nil
        var removedAny = false
        for d in Set(([dir].compactMap { $0 }) + extras) {
            try? FileManager.default.removeItem(at: d)
            removedAny = true
        }
        if removedAny { log("diagnostics: cleaned temporary bundle") }
        if clearPublished && Thread.isMainThread { bundle = nil }
    }

    static func cleanupAllTempDirs(forceAll: Bool) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let cutoff = Date().addingTimeInterval(-3600)
        guard
            let items = try? fm.contentsOfDirectory(
                at: tmp, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return }
        for item in items where item.lastPathComponent.hasPrefix(IssueReporter.tempPrefix) {
            if !forceAll {
                let mod =
                    (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    ?? .distantPast
                guard mod < cutoff else { continue }
            }
            try? fm.removeItem(at: item)
        }
    }

    private func flashStatus(_ text: String, isError: Bool = false) {
        withAnimation(calm ? nil : .easeOut(duration: 0.14)) {
            statusBadge = text
            statusIsError = isError
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            if self?.statusBadge == text {
                withAnimation(calm ? nil : .easeOut(duration: 0.18)) {
                    self?.statusBadge = nil
                    self?.statusIsError = false
                }
            }
        }
    }
}

// MARK: - Operate-Mode Sheet UI (640 x 500 pt)

private struct ShareButtonBridge: NSViewRepresentable {
    let title: String
    let isEnabled: Bool
    let action: (NSView) -> Void

    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        b.bezelStyle = .rounded
        b.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        b.imagePosition = .imageLeading
        b.controlSize = .regular
        b.isEnabled = isEnabled
        // as its neighbours, which SwiftUI draws
        b.font = .systemFont(ofSize: 12, weight: .medium)
        b.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        if #available(macOS 26.0, *) { b.borderShape = .capsule }
        return b
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        nsView.title = title
        nsView.isEnabled = isEnabled
        context.coordinator.action = action
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: (NSView) -> Void
        init(action: @escaping (NSView) -> Void) { self.action = action }
        @objc func tap(_ sender: NSButton) { action(sender) }
    }
}

struct ReportIssueView: View {
    @ObservedObject var session: IssueReportSession
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "ladybug.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 34, height: 34)
                    .background(
                        Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(Copy.Issue.title)
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(-0.2)
                    Text(Copy.Issue.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button {
                    session.onDismiss?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .settingsCapsuleFocusRing()
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(Copy.Issue.close)
            }

            // Optional user note
            TextField("", text: $session.note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(2...3)
                .focused($noteFocused)
                .accessibilityLabel(Copy.Issue.notePlaceholder)
                .overlay(alignment: .topLeading) {  // the field's own hint is as bright as what you type
                    if session.note.isEmpty {
                        Text(Copy.Issue.notePlaceholder).font(.system(size: 12.5)).foregroundStyle(quiet)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            noteFocused ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.12),
                            lineWidth: noteFocused ? 1.5 : 1)
                )
                .onChange(of: session.note) { _, _ in session.scheduleRebuild() }

            // Included artifacts strip + privacy toggle on separate rows so crash badges never crowd 640 pt width.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let b = session.bundle {
                        if b.hasLogs { artifactPill(Copy.Issue.pillLogs, icon: "doc.text") }
                        artifactPill(Copy.Issue.pillSystem, icon: "display")
                        if b.hasLayout { artifactPill(Copy.Issue.pillLayout, icon: "square.grid.2x2") }
                        if b.crashCount > 0 {
                            artifactPill(
                                "\(Copy.Issue.pillCrashes) (\(b.crashCount))", icon: "exclamationmark.triangle")
                        }
                        Spacer(minLength: 4)
                        Text(IssueReporter.formatBytes(b.zipSizeBytes))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    } else if session.failed {
                        HStack(spacing: 6) {
                            Text("Could not prepare diagnostic bundle.")
                                .font(.system(size: 11))
                                .foregroundStyle(
                                    colorScheme == .light ? Color(red: 0.72, green: 0.25, blue: 0.05) : Color.orange)
                            Button("Retry") { session.rebuild() }
                                .font(.system(size: 11, weight: .medium))
                        }
                    } else {
                        Text(Copy.Issue.preparing)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(Copy.Issue.redactLabel, isOn: $session.redactPersonalInfo)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .onChange(of: session.redactPersonalInfo) { _, _ in
                        haptic(.change)
                        session.rebuild()
                    }
            }

            // Diagnostic summary preview
            ScrollView {
                Text(
                    session.bundle?.summaryMarkdown
                        ?? (session.failed
                            ? "Could not prepare the diagnostic bundle. Click Retry above to try again."
                            : Copy.Issue.preparing)
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.88))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.72),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
            )

            // Action bar
            HStack(spacing: 8) {
                Button {
                    session.openGitHubIssue()
                } label: {
                    Label(Copy.Issue.github, systemImage: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .medium))
                }
                .disabled(session.ready == nil)

                ShareButtonBridge(title: Copy.Issue.share, isEnabled: session.ready != nil) { anchor in
                    session.share(from: anchor)
                }
                .fixedSize()
                .disabled(session.ready == nil)

                Spacer()

                if let badge = session.statusBadge {
                    HStack(spacing: 4) {
                        Image(
                            systemName: session.statusIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        Text(badge)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(
                        session.statusIsError
                            ? SettingsSemanticColor.warning(colorScheme)
                            : SettingsSemanticColor.success(colorScheme)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                Button {
                    session.copySummary()
                } label: {
                    Label(Copy.Issue.copySummary, systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                }
                .disabled(session.ready == nil)

                Button {
                    session.saveZip()
                } label: {
                    Label(Copy.Issue.saveZip, systemImage: "arrow.down.doc")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.ready == nil)
            }
        }
        .padding(20)
        .onDisappear { session.cleanup() }
    }

    private func artifactPill(_ text: String, icon: String) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.065), in: Capsule())
    }
}

// MARK: - CanvasView Presenter

extension CanvasView {
    func currentDiagSnapshot() -> CanvasDiagSnapshot {
        let validTiles = tiles.values.filter { $0.window != nil }
        let liveCount = validTiles.filter { $0.stream != nil }.count
        let s = Settings.shared
        return CanvasDiagSnapshot(
            tileCount: validTiles.count,
            liveTileCount: liveCount,
            stackCount: piles.count,
            zoomPct: Int((cam.scale * 100).rounded()),
            inFocus: full != nil,
            inSplit: splitPair != nil,
            inZen: zenActive,
            inPiP: mini != nil,
            locks: lock.isEmpty ? "none" : "\(lock.rawValue)",
            audioActive: playBar != nil,
            bridgeConnected: ExtensionBridge.shared.isConnected,
            stageCount: stages.count,
            displayGateRemaining: DisplayGate.remaining(),
            themeName: s.theme.name,
            worldVariant: s.bgVariantIndex,
            cachedWorldMB: Double(Backgrounds.cachedBytes) / 1_048_576.0,
            cachedWorldCount: Backgrounds.cachedWorldCount)
    }

    func openIssueReporter() {
        if let old = issueSession {
            old.cleanup()
            issueSession = nil
        }
        let session = IssueReportSession(canvasSnap: currentDiagSnapshot())
        session.onDismiss = { [weak self] in
            self?.closeModal()
        }

        let size = NSSize(width: 640, height: 500)
        let (panel, content) = glass(size, radius: Tokens.Radius.tour)
        let host = NSHostingView(rootView: ReportIssueView(session: session).onGlass())
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)

        openModal(.issue, panel)
        // Assign after openModal so closing a previously open modal never tears down the new session.
        issueSession = session
        modal?.backdrop.onClick = { [weak self] in
            self?.closeModal()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(host)
        log("diagnostics: report issue sheet opened")
    }
}

extension IssueReporter {
    /// Renders `ReportIssueView` off-screen for visual verification and overlap checks.
    static func renderPreview(dark: Bool = true, size: CGSize = CGSize(width: 640, height: 500)) -> NSImage? {
        let snap = CanvasDiagSnapshot(
            tileCount: 8, liveTileCount: 2, stackCount: 2, zoomPct: 74,
            themeName: "Graphite", worldVariant: 0, cachedWorldMB: 0, cachedWorldCount: 0)
        let session = IssueReportSession(canvasSnap: snap)
        let deadline = Date().addingTimeInterval(2.0)
        while session.preparing && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        let root = ReportIssueView(session: session).onGlass()
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: Tokens.solid(light: !dark)))
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.appearance = host.appearance
        host.layoutSubtreeIfNeeded()
        defer {
            win.contentView = nil
            session.cleanup()
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return img
    }
}
