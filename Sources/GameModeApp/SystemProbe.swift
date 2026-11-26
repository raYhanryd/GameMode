import AppKit
import Darwin
import Foundation
import GameModeCore

/// The syscalls. Sampled only while the menu is open (or during the one-shot Gaming Mode scan).
/// Everything it returns is a value type from `GameModeCore`, so the assembly of what the menu says
/// (`MenuReport.make`) is unit-tested without a screen.
enum SystemProbe {
    static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer, info.denom)
    }()

    // MARK: - Processes

    static func sampleProcesses() -> [ProcessSample] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 3, &processes, &size, nil, 0) == 0 else { return [] }
        let count = min(size / MemoryLayout<kinfo_proc>.stride, processes.count)

        var samples: [ProcessSample] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            let process = processes[index]
            let pid = process.kp_proc.p_pid
            guard pid > 0, let path = executablePath(pid) else { continue }
            let ticks = usage(pid)
            // argv is only needed to identify a Prism game JVM; reading it for every pid would
            // multiply the scan's cost for nothing.
            let argv = (path as NSString).lastPathComponent == "java" ? arguments(pid) : []
            samples.append(ProcessSample(
                pid: pid,
                path: path,
                argv: argv,
                translated: (process.kp_proc.p_flag & P_TRANSLATED) != 0,
                ticks: ticks.ticks,
                footprint: ticks.footprint,
                isRegularApp: isRegularApp(pid: pid, path: path),
                appName: appName(path),
                cpuSeconds: ProcUsage.ticksToSeconds(
                    ticks.ticks.user + ticks.ticks.system,
                    numer: timebase.numer,
                    denom: timebase.denom
                )
            ))
        }
        return samples
    }

    private static func executablePath(_ pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE (4 × MAXPATHLEN) is not exported to Swift.
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer[..<Int(length)].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func usage(_ pid: Int32) -> (ticks: CPUTicks, footprint: UInt64) {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return (CPUTicks(user: 0, system: 0), 0) }
        return (CPUTicks(user: info.ri_user_time, system: info.ri_system_time), info.ri_phys_footprint)
    }

    private static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }

        var argc: Int32 = 0
        withUnsafeMutableBytes(of: &argc) { destination in
            buffer.withUnsafeBytes { source in
                destination.copyBytes(from: UnsafeRawBufferPointer(rebasing: source[0..<4]))
            }
        }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }

        var result: [String] = []
        while index < size, result.count < Int(argc) {
            var end = index
            while end < size, buffer[end] != 0 { end += 1 }
            if let argument = String(bytes: buffer[index..<end], encoding: .utf8), !argument.isEmpty {
                result.append(argument)
            }
            index = end + 1
        }
        return result
    }

    /// A regular foreground app: a `.app` under /Applications or ~/Applications whose activation
    /// policy is `.regular`. Helpers (another bundle's Frameworks, XPC services, Firefox's
    /// plugin-container) live elsewhere or report `.prohibited`, so they never appear in the list.
    private static func isRegularApp(pid: Int32, path: String) -> Bool {
        guard path.contains(".app/Contents/MacOS/") else { return false }
        guard path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") else { return false }
        guard !path.contains("/Contents/Frameworks/"), !path.contains("/XPCServices/") else { return false }
        return NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }

    private static func appName(_ path: String) -> String {
        guard let appRange = path.range(of: ".app/", options: .backwards) else { return (path as NSString).lastPathComponent }
        let bundle = String(path[..<appRange.lowerBound])
        return (bundle as NSString).lastPathComponent
    }

    // MARK: - System

    static func systemLoad() -> CPULoad? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        return CPULoad(busy: busy, total: busy + idle)
    }

    static func memoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard result == 0 else { return MemoryPressure.from(sysctlLevel: nil) }
        return MemoryPressure.from(sysctlLevel: level)
    }

    static func thermalSummary() -> String {
        Thermal.summary(rawValue: ProcessInfo.processInfo.thermalState.rawValue)
    }

    /// A fact macOS reports, read with the rest of the report rather than polled for changes.
    static var lowPowerMode: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    // MARK: - Evidence

    /// Level 3: the instance's own log must end in a loaded world and have been written since this
    /// JVM started. The whole session log is streamed in 256 KB chunks — a long session's chat can
    /// push the join line out of any fixed tail (measured: 132 KB in half an hour) — and nothing is
    /// written inside the game's folder.
    static func worldLoaded(_ game: DetectedGame) -> Bool {
        guard let started = startDate(game.pid) else { return false }
        for path in game.logPaths {
            let url = URL(fileURLWithPath: path)
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  let handle = try? FileHandle(forReadingFrom: url)
            else { continue }
            defer { try? handle.close() }
            var scan = WorldLoadCheck.Scan()
            while true {
                guard let data = (try? handle.read(upToCount: 256 * 1024)) ?? nil, !data.isEmpty else { break }
                scan.feed(String(decoding: data, as: UTF8.self))
            }
            return WorldLoadCheck.evaluate(logModified: modified, jvmStarted: started, worldLoaded: scan.finish())
        }
        return false
    }

    private static func startDate(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard result > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
    }

}
