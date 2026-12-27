// Procedural zero-bloat UI foley engine: synthesizes ultra-short (12 to 85 ms) tactile acoustic buffers in memory off
// the main thread so Chukki carries 0 KB of bundled audio files, triggers in under 2 ms, respects volume and system
// mute, and pauses CoreAudio automatically at rest for zero idle wakeups.
import AppKit
import AVFoundation
import AudioToolbox
import Foundation

enum SoundFX {
    static let sampleRate: Double = 48_000
    private static let queue = DispatchQueue(label: "chukki.soundfx", qos: .userInitiated)
    private static let cacheLock = NSLock()
    private static var cachedDevice = AudioDeviceID(kAudioObjectUnknown)
    private static var cachedMuted = false
    private static var cachedHasRoute = false
    private static var cacheValid = false
    private static var listeningSystem = false
    private static var listenedDevice = AudioDeviceID(kAudioObjectUnknown)
    private static var systemListener: AudioObjectPropertyListenerBlock?
    private static var deviceListener: AudioObjectPropertyListenerBlock?
    private static var deviceListenerAddrs: [AudioObjectPropertyAddress] = []
    private static var format: AVAudioFormat?
    private static var buffers: [Feel: AVAudioPCMBuffer] = [:]
    private static var engine: AVAudioEngine?
    private static var players: [AVAudioPlayerNode] = []
    private static var voiceIndex = 0
    private static var idleWork: DispatchWorkItem?
    private static var teardownWork: DispatchWorkItem?
    private static var observingConfig = false

    /// Duration in milliseconds for each tactile foley recipe (all strictly within 12...85 ms).
    static func durationMs(_ feel: Feel) -> Double {
        switch feel {
        case .pass: 14
        case .press: 18
        case .snap: 22
        case .change: 52
        case .limit: 48
        case .land: 82
        }
    }

    /// Plays `feel` when `soundFX` allows it, volume > 0, and the Mac's output is not muted.
    static func play(_ feel: Feel) {
        let mode = Settings.shared.string(.soundFX)
        guard mode != "Off", feel.plays(mode) else { return }
        emit(feel, volume: Settings.shared.soundVolumeLevel)
    }

    /// Auditions `feel` for interactive preview pads in Settings and the Tour unless Sound Effects are Off or muted.
    static func preview(_ feel: Feel) {
        let mode = Settings.shared.string(.soundFX)
        guard mode != "Off" else { return }
        emit(feel, volume: Settings.shared.soundVolumeLevel)
    }

    /// True when any PCM buffer, CoreAudio route listener, or audio engine has been initialized.
    static var isInitialized: Bool {
        queue.sync { !buffers.isEmpty || engine != nil || listeningSystem }
    }

    /// Pre-builds PCM buffers only when sound effects are enabled; zero init at launch or when Off.
    static func warm() {
        guard !isHeadlessRun, Settings.shared.string(.soundFX) != "Off" else { return }
        queue.async { ensureBuffers() }
    }

    private static var isHeadlessRun: Bool {
        CommandLine.arguments.contains("--selfcheck")
            || ProcessInfo.processInfo.environment["STACK_OUT"] != nil
    }

    private static func emit(_ feel: Feel, volume: Float) {
        guard !isHeadlessRun, volume > 0.001 else { return }
        let clamped = min(max(volume, 0), 1)
        queue.async {
            ensureRouteListeners()
            guard !isSystemOutputMuted(), hasValidOutputRoute() else { return }
            ensureBuffers()
            guard let buf = buffers[feel], ensureEngineRunning(), !players.isEmpty else { return }
            let node = players[voiceIndex % players.count]
            voiceIndex = (voiceIndex + 1) % players.count
            // Re-verify running engine and valid output format immediately before AVAudioPlayerNode playback.
            guard let eng = engine, eng.isRunning, node.engine === eng,
                eng.outputNode.outputFormat(forBus: 0).channelCount > 0,
                eng.outputNode.outputFormat(forBus: 0).sampleRate > 0,
                eng.mainMixerNode.outputFormat(forBus: 0).channelCount > 0
            else { return }
            node.volume = clamped
            let played = chukkiTryObjC {
                if !node.isPlaying { node.play() }
                if eng.isRunning, node.engine === eng {
                    node.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
                }
            }
            guard played else {
                teardownEngine()
                return
            }
            armIdlePause()
        }
    }

    private static func ensureBuffers() {
        guard buffers.isEmpty else { return }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        format = fmt
        let all: [Feel] = [.pass, .snap, .press, .change, .limit, .land]
        for f in all {
            let mono = synthesize(f, sampleRate: sampleRate)
            let count = AVAudioFrameCount(mono.count)
            guard let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: count),
                let ch = pcm.floatChannelData
            else { continue }
            pcm.frameLength = count
            let left = ch[0]
            let right = ch[1]
            // A 5-sample (~0.1 ms) Haas micro-offset gives natural desk presence without sounding panned.
            let lag = 5
            for i in 0..<mono.count {
                left[i] = mono[i]
                right[i] = i >= lag ? mono[i - lag] * 0.96 : 0
            }
            buffers[f] = pcm
        }
    }

    private static func teardownEngine() {
        idleWork?.cancel()
        idleWork = nil
        teardownWork?.cancel()
        teardownWork = nil
        players.forEach { $0.stop() }
        engine?.stop()
        engine?.reset()
        engine = nil
        players = []
    }

    /// Drops the CoreAudio HAL client immediately when Chukki goes out of sight while keeping synthesized PCM buffers warm.
    static func suspendForAway() {
        queue.async { teardownEngine() }
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func readHasOutputRoute(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var streamSize: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &streamAddr, 0, nil, &streamSize) == noErr && streamSize > 0
    }

    private static func readMuted(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return true }
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element)
            guard AudioObjectHasProperty(deviceID, &muteAddr) else { continue }
            var muted: UInt32 = 0
            var muteSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muted) == noErr {
                if muted != 0 { return true }
                if element == kAudioObjectPropertyElementMain { return false }
            }
        }
        return false
    }

    private static func refreshRouteCache() {
        let dev = defaultOutputDevice()
        let route = readHasOutputRoute(deviceID: dev)
        let muted = readMuted(deviceID: dev)
        if dev != listenedDevice {
            detachDeviceListeners()
            if dev != kAudioObjectUnknown {
                let block: AudioObjectPropertyListenerBlock = { _, _ in refreshRouteCache() }
                var addrs: [AudioObjectPropertyAddress] = [
                    AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyStreams,
                        mScope: kAudioDevicePropertyScopeOutput,
                        mElement: kAudioObjectPropertyElementMain)
                ]
                for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
                    var muteAddr = AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyMute,
                        mScope: kAudioDevicePropertyScopeOutput,
                        mElement: element)
                    if AudioObjectHasProperty(dev, &muteAddr) { addrs.append(muteAddr) }
                }
                for var a in addrs {
                    AudioObjectAddPropertyListenerBlock(dev, &a, queue, block)
                }
                listenedDevice = dev
                deviceListener = block
                deviceListenerAddrs = addrs
            }
        }
        cacheLock.lock()
        cachedDevice = dev
        cachedHasRoute = route
        cachedMuted = muted
        cacheValid = true
        cacheLock.unlock()
    }

    private static func detachDeviceListeners() {
        if let block = deviceListener, listenedDevice != kAudioObjectUnknown {
            for var a in deviceListenerAddrs {
                AudioObjectRemovePropertyListenerBlock(listenedDevice, &a, queue, block)
            }
        }
        listenedDevice = AudioDeviceID(kAudioObjectUnknown)
        deviceListener = nil
        deviceListenerAddrs.removeAll()
    }

    private static func ensureRouteListeners() {
        guard !listeningSystem else { return }
        listeningSystem = true
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in refreshRouteCache() }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block) == noErr {
            systemListener = block
        }
        refreshRouteCache()
    }

    private static func hasValidOutputRoute() -> Bool {
        cacheLock.lock()
        if cacheValid {
            let ok = cachedHasRoute
            cacheLock.unlock()
            return ok
        }
        cacheLock.unlock()
        return readHasOutputRoute(deviceID: defaultOutputDevice())
    }

    private static func ensureEngineRunning() -> Bool {
        guard let fmt = format else { return false }
        if !observingConfig {
            observingConfig = true
            NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
            ) { _ in
                queue.async { teardownEngine() }
            }
            for sleepName in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: sleepName, object: nil, queue: nil
                ) { _ in
                    queue.async { teardownEngine() }
                }
            }
        }
        if let eng = engine {
            let outFmt = eng.outputNode.outputFormat(forBus: 0)
            let mixFmt = eng.mainMixerNode.outputFormat(forBus: 0)
            if outFmt.channelCount == 0 || outFmt.sampleRate <= 0 || mixFmt.channelCount == 0 {
                // Bluetooth or HDMI route dropped mid-session: tear down and rebuild on the validated route.
                teardownEngine()
            }
        }
        if engine == nil {
            let eng = AVAudioEngine()
            let outFmt = eng.outputNode.outputFormat(forBus: 0)
            let mixFmt = eng.mainMixerNode.outputFormat(forBus: 0)
            guard outFmt.channelCount > 0, outFmt.sampleRate > 0, mixFmt.channelCount > 0 else { return false }
            var pool: [AVAudioPlayerNode] = []
            for _ in 0..<4 {
                let node = AVAudioPlayerNode()
                eng.attach(node)
                eng.connect(node, to: eng.mainMixerNode, format: fmt)
                pool.append(node)
            }
            eng.mainMixerNode.outputVolume = 1.0
            engine = eng
            players = pool
        }
        guard let eng = engine else { return false }
        if !eng.isRunning {
            do {
                try eng.start()
            } catch {
                teardownEngine()
                return false
            }
        }
        return true
    }

    /// Pauses AVAudioEngine after 8 seconds of silence and tears down the HAL client after 60 seconds so CoreAudio
    /// uses 0% CPU and 0 wakeups at rest while PCM buffers stay warm for < 2 ms rebuild on next cue.
    private static func armIdlePause() {
        idleWork?.cancel()
        teardownWork?.cancel()
        let pauseItem = DispatchWorkItem {
            players.forEach { $0.stop() }
            engine?.pause()
        }
        idleWork = pauseItem
        queue.asyncAfter(deadline: .now() + 8.0, execute: pauseItem)
        let stopItem = DispatchWorkItem {
            teardownEngine()
        }
        teardownWork = stopItem
        queue.asyncAfter(deadline: .now() + 60.0, execute: stopItem)
    }

    /// Queries CoreAudio's default output device mute flag (cached via property listeners when warmed) so foley
    /// never plays when the user muted their Mac.
    static func isSystemOutputMuted() -> Bool {
        cacheLock.lock()
        if cacheValid {
            let muted = cachedMuted
            cacheLock.unlock()
            return muted
        }
        cacheLock.unlock()
        return readMuted(deviceID: defaultOutputDevice())
    }

    /// Pure modal acoustic synthesis for each `Feel`. Deterministic, zero allocations outside the returned buffer,
    /// de-clicked with raised-cosine attack/release, and peak-clamped below 0.55.
    static func synthesize(_ feel: Feel, sampleRate: Double = 48_000) -> [Float] {
        let dur = durationMs(feel) / 1000.0
        let count = max(16, Int((dur * sampleRate).rounded()))
        var out = [Float](repeating: 0, count: count)
        // Deterministic xorshift32 for repeatable micro-transient contact texture.
        var rng: UInt32 = 0x6D2B_79F5 ^ UInt32(feel.rawValue &* 7919 + 17)
        func noise() -> Double {
            rng ^= rng << 13
            rng ^= rng >> 17
            rng ^= rng << 5
            return Double(Int32(bitPattern: rng)) / Double(Int32.max)
        }

        var lpState = 0.0
        var phase1 = 0.0
        var phase2 = 0.0
        var phase3 = 0.0

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let dt = 1.0 / sampleRate
            var sample = 0.0

            switch feel {
            case .pass:
                // Silk detent (14 ms): soft damped micro-impulse for stepping through switcher rows.
                let f1 = 1780.0 * (1.0 + 0.05 * exp(-t * 600))
                phase1 += 2.0 * .pi * f1 * dt
                let transient = noise() * exp(-t * 900) * 0.22
                sample = (sin(phase1) * exp(-t * 360) * 0.78 + transient) * 0.22

            case .press:
                // Glass micro-tap (18 ms): borosilicate contact click + two fast inharmonic glass modes.
                let drop = 1.0 + 0.045 * exp(-t * 700)
                phase1 += 2.0 * .pi * (2380.0 * drop) * dt
                phase2 += 2.0 * .pi * (3840.0 * drop) * dt
                phase3 += 2.0 * .pi * 620.0 * dt
                let click = noise() * exp(-t * 1400) * 0.28
                let body = sin(phase1) * exp(-t * 270) * 0.56 + sin(phase2) * exp(-t * 430) * 0.24
                let warmth = sin(phase3) * exp(-t * 310) * 0.22
                sample = (click + body + warmth) * 0.42

            case .snap:
                // Magnetic detent click (22 ms): crisp aluminum catch + tight low-mid seat.
                let settle = 1.0 + 0.08 * exp(-t * 850)
                phase1 += 2.0 * .pi * (1460.0 * settle) * dt
                phase2 += 2.0 * .pi * (2920.0 * settle) * dt
                phase3 += 2.0 * .pi * (320.0 * settle) * dt
                let transient = noise() * exp(-t * 1600) * 0.32
                let catchTone = sin(phase1) * exp(-t * 230) * 0.58 + sin(phase2) * exp(-t * 360) * 0.22
                let thud = sin(phase3) * exp(-t * 210) * 0.34
                sample = (transient + catchTone + thud) * 0.48

            case .change:
                // Soft harmonic air-glide (52 ms): gentle rising fifth with filtered breath envelope.
                let p = min(1.0, t / dur)
                let glide = 1.0 + 0.22 * (1.0 - pow(1.0 - p, 2.2))
                phase1 += 2.0 * .pi * (528.0 * glide) * dt
                phase2 += 2.0 * .pi * (792.0 * glide) * dt
                let rawAir = noise() * 0.16
                lpState += 0.18 * (rawAir - lpState)
                let bell = sin(.pi * pow(p, 0.72)) * exp(-t * 28)
                sample = ((sin(phase1) * 0.62 + sin(phase2) * 0.28) + lpState) * bell * 0.36

            case .limit:
                // Muted wood boundary stop (48 ms): dense walnut two-beat damped stop, warm low-pass roll-off.
                let pitchA = 205.0 + 55.0 * exp(-t * 420)
                phase1 += 2.0 * .pi * pitchA * dt
                phase2 += 2.0 * .pi * (pitchA * 1.58) * dt
                let beat1 = (sin(phase1) * 0.72 + sin(phase2) * 0.28) * exp(-t * 145)
                var beat2 = 0.0
                if t >= 0.023 {
                    let t2 = t - 0.023
                    let p2 = 182.0 + 38.0 * exp(-t2 * 460)
                    phase3 += 2.0 * .pi * p2 * dt
                    beat2 = sin(phase3) * exp(-t2 * 165) * 0.56
                }
                let raw = (beat1 + beat2 + noise() * exp(-t * 700) * 0.12) * 0.50
                lpState += 0.24 * (raw - lpState)
                sample = lpState

            case .land:
                // Warm dual-note dock (82 ms): ceramic/marimba A4 -> E5 arrival interval.
                phase1 += 2.0 * .pi * 440.0 * dt
                phase2 += 2.0 * .pi * 880.0 * dt
                let note1 = (sin(phase1) * 0.74 + sin(phase2) * 0.22) * exp(-t * 56)
                var note2 = 0.0
                if t >= 0.032 {
                    let t2 = t - 0.032
                    phase3 += 2.0 * .pi * 659.25 * dt
                    let shimmer = sin(phase3 * 2.0) * 0.18 * exp(-t2 * 95)
                    let attack2 = min(1.0, t2 / 0.002)
                    note2 = (sin(phase3) * 0.76 + shimmer) * exp(-t2 * 62) * attack2
                }
                sample = (note1 * 0.78 + note2 * 0.88) * 0.42
            }

            // Smooth raised-cosine micro-attack (0.9 ms) and tail fade (2.2 ms) prevent any DAC edge click.
            let attackSamples = max(4, Int(0.0009 * sampleRate))
            let releaseSamples = max(8, Int(0.0022 * sampleRate))
            var env = 1.0
            if i < attackSamples {
                env *= 0.5 * (1.0 - cos(.pi * Double(i) / Double(attackSamples)))
            }
            if i >= count - releaseSamples {
                let rem = Double(count - 1 - i) / Double(releaseSamples)
                env *= 0.5 * (1.0 - cos(.pi * max(0, rem)))
            }
            out[i] = Float(min(max(sample * env, -0.55), 0.55))
        }
        out[0] = 0
        out[count - 1] = 0
        return out
    }
}
