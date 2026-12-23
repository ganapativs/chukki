// Hardware energy and resource telemetry for run.log: exact per-process CPU, kernel-billed sys time, package-idle
// wakeups, interrupt wakeups, memory footprint, disk writes, Mac total power draw (AppleSmartBattery), thermal state,
// and Low Power Mode.
import Foundation
import IOKit
import QuartzCore

/// Thread-safe system memory, thermal & contention pressure tracker (30 s decay after macOS memory warnings,
/// 15 s decay after sustained capture skips or frame-tick overruns) so non-focused background tiles shed capture
/// FPS and resolution under heavy unified-memory/GPU contention while keeping the focused/hovered tile locked
/// at 120 Hz / 1.0x Retina.
enum SystemPressure {
    static let cooldownSeconds: Double = 30.0
    static let contentionCooldownSeconds: Double = 15.0
    private static let lock = NSLock()
    private static var pressureUntil = 0.0
    private static var contentionUntil = 0.0
    private static var captureBadStreak = 0
    private static var lastCaptureAt = 0.0
    private static var tickBadStreak = 0
    private static var lastTickAt = 0.0

    static func noteMemoryPressure(now: Double = CACurrentMediaTime()) {
        lock.lock()
        pressureUntil = max(pressureUntil, now + cooldownSeconds)
        lock.unlock()
    }

    /// Feeds per-second focused fast-tile skipped-frame counts: > 6 skips/s for 2 consecutive seconds triggers
    /// 15 s of background-tile contention shedding while preserving the focused 120 Hz tile.
    static func recordCaptureHealth(focusedSkips: Int, now: Double = CACurrentMediaTime()) {
        lock.lock()
        if focusedSkips > 6 {
            captureBadStreak = (lastCaptureAt > 0 && now - lastCaptureAt <= 3.0) ? captureBadStreak + 1 : 1
            if captureBadStreak >= 2 {
                contentionUntil = max(contentionUntil, now + contentionCooldownSeconds)
            }
        } else {
            captureBadStreak = 0
        }
        lastCaptureAt = now
        lock.unlock()
    }

    /// Feeds per-second worst display-tick gap in ms: > 14 ms for 2 consecutive seconds triggers 15 s of
    /// background-tile contention shedding while preserving the focused 120 Hz tile.
    static func recordTickHealth(worstTickMs: Double, now: Double = CACurrentMediaTime()) {
        lock.lock()
        if worstTickMs.isFinite, worstTickMs > 14.0 {
            tickBadStreak = (lastTickAt > 0 && now - lastTickAt <= 3.0) ? tickBadStreak + 1 : 1
            if tickBadStreak >= 2 {
                contentionUntil = max(contentionUntil, now + contentionCooldownSeconds)
            }
        } else {
            tickBadStreak = 0
        }
        lastTickAt = now
        lock.unlock()
    }

    static func isActive(
        now: Double = CACurrentMediaTime(),
        thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) -> Bool {
        if thermal == .serious || thermal == .critical { return true }
        lock.lock()
        let active = now < pressureUntil || now < contentionUntil
        lock.unlock()
        return active
    }

    static func isContentionActive(now: Double = CACurrentMediaTime()) -> Bool {
        lock.lock()
        let active = now < contentionUntil
        lock.unlock()
        return active
    }

    static func shedFPS(_ fps: Int, focused: Bool, hovered: Bool, underPressure: Bool) -> Int {
        guard underPressure, !focused, !hovered else { return fps }
        return fps <= 1 ? fps : min(fps, 5)
    }

    static func shedRes(_ res: CGFloat, focused: Bool, hovered: Bool, underPressure: Bool) -> CGFloat {
        guard underPressure, !focused, !hovered else { return res }
        return min(res, 0.5)
    }

    static func resetForTesting() {
        lock.lock()
        pressureUntil = 0
        contentionUntil = 0
        captureBadStreak = 0
        lastCaptureAt = 0
        tickBadStreak = 0
        lastTickAt = 0
        lock.unlock()
    }
}

struct EnergySnapshot: Equatable {
    var time = 0.0
    var userTimeNs: UInt64 = 0
    var systemTimeNs: UInt64 = 0
    var billedSystemTimeNs: UInt64 = 0
    var pkgIdleWakeups: UInt64 = 0
    var interruptWakeups: UInt64 = 0
    var physFootprintBytes: UInt64 = 0
    var logicalWritesBytes: UInt64 = 0
}

struct EnergyDelta: Equatable {
    var cpuPct = 0.0
    var sysPct = 0.0
    var wakeupsPerSec = 0.0
    var interruptsPerSec = 0.0
    var memMB = 0
    var diskKBPerSec = 0.0
}

struct SystemPower {
    var macWatts: Double?
    var batteryPct: Int?
    var onAC = false
    var thermal = "nom"
    var lowPower = false
}

final class EnergyTracker {
    private var last: EnergySnapshot?
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        if info.denom == 0 { info.denom = 1 }
        return info
    }()

    private static func machToNs(_ ticks: UInt64) -> UInt64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(max(timebase.denom, 1))
        guard numer != denom else { return ticks }
        let (hi, lo) = ticks.multipliedFullWidth(by: numer)
        guard hi < denom else { return .max }
        return denom.dividingFullWidth((hi, lo)).quotient
    }

    static func readProcess(at time: Double = CACurrentMediaTime()) -> EnergySnapshot? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard ok == 0 else { return nil }
        return EnergySnapshot(
            time: time, userTimeNs: machToNs(info.ri_user_time), systemTimeNs: machToNs(info.ri_system_time),
            billedSystemTimeNs: machToNs(info.ri_billed_system_time), pkgIdleWakeups: info.ri_pkg_idle_wkups,
            interruptWakeups: info.ri_interrupt_wkups, physFootprintBytes: info.ri_phys_footprint,
            logicalWritesBytes: info.ri_logical_writes)
    }

    static func delta(prev: EnergySnapshot, cur: EnergySnapshot, dt: Double) -> EnergyDelta {
        guard dt > 0, dt.isFinite else { return EnergyDelta(memMB: Int(cur.physFootprintBytes / 1_048_576)) }
        let userNs = cur.userTimeNs >= prev.userTimeNs ? cur.userTimeNs - prev.userTimeNs : 0
        let sysNs = cur.systemTimeNs >= prev.systemTimeNs ? cur.systemTimeNs - prev.systemTimeNs : 0
        let billedNs =
            cur.billedSystemTimeNs >= prev.billedSystemTimeNs ? cur.billedSystemTimeNs - prev.billedSystemTimeNs : 0
        let wkups = cur.pkgIdleWakeups >= prev.pkgIdleWakeups ? cur.pkgIdleWakeups - prev.pkgIdleWakeups : 0
        let intr = cur.interruptWakeups >= prev.interruptWakeups ? cur.interruptWakeups - prev.interruptWakeups : 0
        let writes =
            cur.logicalWritesBytes >= prev.logicalWritesBytes ? cur.logicalWritesBytes - prev.logicalWritesBytes : 0
        let dtNs = dt * 1e9
        return EnergyDelta(
            cpuPct: (Double(userNs) + Double(sysNs)) / dtNs * 100.0,
            sysPct: Double(billedNs) / dtNs * 100.0,
            wakeupsPerSec: Double(wkups) / dt,
            interruptsPerSec: Double(intr) / dt,
            memMB: Int(cur.physFootprintBytes / 1_048_576),
            diskKBPerSec: Double(writes) / 1024.0 / dt)
    }

    static func readSystemPower() -> SystemPower {
        let pInfo = ProcessInfo.processInfo
        let thermal: String
        switch pInfo.thermalState {
        case .nominal: thermal = "nom"
        case .fair: thermal = "fair"
        case .serious: thermal = "ser"
        case .critical: thermal = "crit"
        @unknown default: thermal = "unk"
        }
        var sp = SystemPower(thermal: thermal, lowPower: pInfo.isLowPowerModeEnabled)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return sp }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
            let dict = props?.takeRetainedValue() as? [String: Any]
        else { return sp }
        sp.batteryPct = dict["CurrentCapacity"] as? Int
        sp.onAC = (dict["ExternalConnected"] as? Bool) ?? false
        if let tel = dict["PowerTelemetryData"] as? [String: Any],
            let mw = (tel["SystemLoad"] as? NSNumber)?.doubleValue, mw.isFinite, mw > 0
        {
            sp.macWatts = mw / 1000.0
        } else if let amps = (dict["InstantAmperage"] as? NSNumber)?.doubleValue,
            let mv = (dict["Voltage"] as? NSNumber)?.doubleValue, amps.isFinite, mv.isFinite
        {
            sp.macWatts = abs(amps * mv) / 1_000_000.0
        }
        return sp
    }

    func sample(at time: Double = CACurrentMediaTime()) -> EnergyDelta? {
        guard let cur = EnergyTracker.readProcess(at: time) else { return nil }
        defer { last = cur }
        guard let prev = last else { return nil }
        return EnergyTracker.delta(prev: prev, cur: cur, dt: cur.time - prev.time)
    }

    static func formatLine(
        _ d: EnergyDelta, power: SystemPower, streams: Int, mpx: Int, linkOn: Bool
    ) -> String {
        let macW = power.macWatts.map { String(format: "%.1fW", $0) } ?? "-"
        let batt = power.batteryPct.map { "\($0)%(\(power.onAC ? "ac" : "dc"))" } ?? "-"
        return String(
            format:
                "energy: cpu=%.1f%% sys=%.1f%% wkups=%.0f/s intr=%.0f/s mem=%dMB streams=%d mpx=%d/s link=%@ macW=%@ batt=%@ thermal=%@ lpm=%d",
            d.cpuPct, d.sysPct, d.wakeupsPerSec, d.interruptsPerSec, d.memMB, streams, mpx,
            linkOn ? "on" : "off", macW, batt, power.thermal, power.lowPower ? 1 : 0)
    }
}
