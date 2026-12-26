import Darwin
import Foundation
import os
import VitalsCore

public enum Sampler {
    // pti_total_user/system are Mach timebase ticks (125/3 ns on Apple Silicon), not nanoseconds.
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return (1, 1) }
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func machToNanos(_ ticks: UInt64) -> UInt64 {
        ticks &* timebase.numer / timebase.denom
    }

    private static let hostPort = mach_host_self()

    private static let cachedCoreCount: Int32? = {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.ncpu", &cores, &size, nil, 0) == 0 && cores > 0 ? cores : nil
    }()

    private static let cachedPageSize: UInt64? = {
        var pageSize: vm_size_t = 0
        return host_page_size(hostPort, &pageSize) == KERN_SUCCESS ? UInt64(pageSize) : nil
    }()

    private static let cachedTotalMemory: UInt64? = {
        var total: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname("hw.memsize", &total, &size, nil, 0) == 0 ? total : nil
    }()

    private struct PurgeableDiskCache {
        let monotonicNanos: UInt64
        let freeBytes: UInt64
        let purgeableBytes: UInt64?
    }

    private static let purgeableDiskTTL: UInt64 = 30_000_000_000
    private static let purgeableFreeShift: UInt64 = 64 * 1024 * 1024
    private static let purgeableDiskCache = OSAllocatedUnfairLock(initialState: [String: PurgeableDiskCache]())
    package static let purgeableDiskFetches = OSAllocatedUnfairLock(initialState: 0)
    private static let lastPidCapacity = OSAllocatedUnfairLock(initialState: 512)

    public static func capture(refreshPurgeableDisk: Bool = true, includeProcessFootprint: Bool = true) -> Result<Frame, MetricsError> {
        cpu().flatMap { cpuFrame in
            memory().flatMap { memoryFrame in
                disk("/System/Volumes/Data", refreshPurgeable: refreshPurgeableDisk).flatMap { diskFrame in
                    processes(includeFootprint: includeProcessFootprint).map { procs in
                        Frame(
                            monotonicNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                            cpu: cpuFrame,
                            memory: memoryFrame,
                            disk: diskFrame,
                            processes: procs
                        )
                    }
                }
            }
        }
    }

    package static func disk(_ path: String, refreshPurgeable: Bool = true) -> Result<DiskFrame, MetricsError> {
        var stats = statfs()
        guard statfs(path, &stats) == 0 else {
            return .failure(.syscall(name: "statfs(\(path))", code: errno))
        }
        let block = UInt64(stats.f_bsize)
        let freeBytes = UInt64(stats.f_bavail) * block
        let totalBytes = UInt64(stats.f_blocks) * block
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if !refreshPurgeable,
           let cached = purgeableDiskCache.withLock({ $0[path] }),
           now >= cached.monotonicNanos,
           now - cached.monotonicNanos < purgeableDiskTTL {
            let delta = freeBytes >= cached.freeBytes ? freeBytes - cached.freeBytes : cached.freeBytes - freeBytes
            if delta < purgeableFreeShift {
                let importantUsageBytes: UInt64? = cached.purgeableBytes.map { purgeable in
                    let (sum, overflow) = freeBytes.addingReportingOverflow(purgeable)
                    return overflow ? totalBytes : min(totalBytes, sum)
                }
                return .success(DiskFrame(
                    freeBytes: freeBytes,
                    importantUsageBytes: importantUsageBytes,
                    totalBytes: totalBytes
                ))
            }
        }
        purgeableDiskFetches.withLock { $0 += 1 }
        let resourceValues = try? URL(fileURLWithPath: path, isDirectory: true)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let importantUsageBytes = resourceValues?
            .volumeAvailableCapacityForImportantUsage
            .flatMap { $0 >= 0 ? UInt64($0) : nil }
        let frame = DiskFrame(
            freeBytes: freeBytes,
            importantUsageBytes: importantUsageBytes,
            totalBytes: totalBytes
        )
        purgeableDiskCache.withLock {
            $0[path] = PurgeableDiskCache(
                monotonicNanos: now,
                freeBytes: freeBytes,
                purgeableBytes: importantUsageBytes == nil ? nil : frame.purgeableBytes
            )
        }
        return .success(frame)
    }

    static func cpu() -> Result<CpuFrame, MetricsError> {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return .failure(.syscall(name: "host_statistics(HOST_CPU_LOAD_INFO)", code: result))
        }

        let cores: Int32
        if let cachedCoreCount {
            cores = cachedCoreCount
        } else {
            var queried: Int32 = 0
            var coresSize = MemoryLayout<Int32>.size
            guard sysctlbyname("hw.ncpu", &queried, &coresSize, nil, 0) == 0, queried > 0 else {
                return .failure(.syscall(name: "sysctlbyname(hw.ncpu)", code: errno))
            }
            cores = queried
        }

        return .success(CpuFrame(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3),
            cores: cores
        ))
    }

    static func memory() -> Result<MemoryFrame, MetricsError> {
        let pageSize: UInt64
        if let cachedPageSize {
            pageSize = cachedPageSize
        } else {
            var queried: vm_size_t = 0
            let pageResult = host_page_size(hostPort, &queried)
            guard pageResult == KERN_SUCCESS else {
                return .failure(.syscall(name: "host_page_size", code: pageResult))
            }
            pageSize = UInt64(queried)
        }

        let total: UInt64
        if let cachedTotalMemory {
            total = cachedTotalMemory
        } else {
            var queried: UInt64 = 0
            var totalSize = MemoryLayout<UInt64>.size
            guard sysctlbyname("hw.memsize", &queried, &totalSize, nil, 0) == 0 else {
                return .failure(.syscall(name: "sysctlbyname(hw.memsize)", code: errno))
            }
            total = queried
        }

        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(hostPort, HOST_VM_INFO64, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return .failure(.syscall(name: "host_statistics64(HOST_VM_INFO64)", code: result))
        }

        var pressureLevel: Int32 = 0
        var pressureSize = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLevel, &pressureSize, nil, 0) == 0 else {
            return .failure(.syscall(name: "sysctlbyname(kern.memorystatus_vm_pressure_level)", code: errno))
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 else {
            return .failure(.syscall(name: "sysctlbyname(vm.swapusage)", code: errno))
        }

        return .success(MemoryFrame(
            pageSize: UInt64(pageSize),
            total: total,
            freePages: UInt64(stats.free_count),
            activePages: UInt64(stats.active_count),
            inactivePages: UInt64(stats.inactive_count),
            wiredPages: UInt64(stats.wire_count),
            compressedPages: UInt64(stats.compressor_page_count),
            externalPages: UInt64(stats.external_page_count),
            purgeablePages: UInt64(stats.purgeable_count),
            internalPages: UInt64(stats.internal_page_count),
            swapins: UInt64(stats.swapins),
            swapouts: UInt64(stats.swapouts),
            swapUsed: swap.xsu_used,
            swapTotal: swap.xsu_total,
            pressureLevel: pressureLevel
        ))
    }

    static func processes(includeFootprint: Bool = true) -> Result<[ProcessFrame], MetricsError> {
        let stride = MemoryLayout<pid_t>.stride
        let guess = max(lastPidCapacity.withLock { $0 } + 64, 512)
        var pids = [pid_t](repeating: 0, count: guess)
        var bufferBytes = Int32(guess * stride)
        var written = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, bufferBytes)
        if written <= 0 || written >= bufferBytes {
            let needed = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
            guard needed > 0 else {
                return .failure(.syscall(name: "proc_listpids(size)", code: errno))
            }
            let capacity = Int(needed) / stride + 32
            pids = [pid_t](repeating: 0, count: capacity)
            bufferBytes = Int32(capacity * stride)
            written = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, bufferBytes)
            guard written > 0 else {
                return .failure(.syscall(name: "proc_listpids(fill)", code: errno))
            }
        }
        let count = Int(written) / stride
        lastPidCapacity.withLock { $0 = count }

        // O(1) dictionary snapshot avoids taking the lock once per PID.
        let cached = names.withLock { $0 }
        var frames: [ProcessFrame] = []
        frames.reserveCapacity(count)
        var misses: [(pid_t, Identity)] = []
        var fetchedCount = 0
        var cacheHits = 0
        var info = proc_taskallinfo()
        let infoSize = Int32(MemoryLayout<proc_taskallinfo>.stride)
        var nameBuffer = [UInt8](repeating: 0, count: 256)

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, infoSize) == infoSize else {
                continue
            }
            let started = info.pbsd.pbi_start_tvsec
            let command = CommandSignature(info.pbsd)
            let name: String
            if started != 0, let hit = cached[pid], hit.startSeconds == started, hit.command == command {
                name = hit.name
                cacheHits += 1
            } else {
                fetchedCount += 1
                name = readName(pid, buffer: &nameBuffer)
                if started != 0 {
                    misses.append((pid, Identity(startSeconds: started, command: command, name: name)))
                }
            }
            frames.append(ProcessFrame(
                pid: pid,
                ppid: Int32(bitPattern: info.pbsd.pbi_ppid),
                name: name,
                cpuNanos: machToNanos(info.ptinfo.pti_total_user &+ info.ptinfo.pti_total_system),
                residentBytes: info.ptinfo.pti_resident_size,
                footprintBytes: includeFootprint ? footprint(pid) : nil
            ))
        }
        if fetchedCount > 0 {
            let delta = fetchedCount
            nameFetches.withLock { $0 += delta }
        }
        let needsEviction = cacheHits != cached.count
        if !misses.isEmpty || needsEviction {
            var livePids: Set<pid_t> = []
            if needsEviction {
                livePids.reserveCapacity(frames.count)
                for frame in frames { livePids.insert(frame.pid) }
            }
            let liveSet = livePids
            let newEntries = misses
            names.withLock { cache in
                if needsEviction {
                    for pid in cache.keys where !liveSet.contains(pid) {
                        cache.removeValue(forKey: pid)
                    }
                }
                for (pid, identity) in newEntries {
                    cache[pid] = identity
                }
            }
        }
        return .success(frames)
    }

    private struct CommandSignature: Equatable {
        /// The 16 bytes of `pbi_comm` and 32 bytes of `pbi_name`, which come with every sample.
        let comm: UInt128
        let nameLow: UInt128
        let nameHigh: UInt128

        init(_ bsd: proc_bsdinfo) {
            comm = withUnsafeBytes(of: bsd.pbi_comm) { $0.loadUnaligned(as: UInt128.self) }
            (nameLow, nameHigh) = withUnsafeBytes(of: bsd.pbi_name) { raw in
                (raw.loadUnaligned(fromByteOffset: 0, as: UInt128.self),
                 raw.loadUnaligned(fromByteOffset: 16, as: UInt128.self))
            }
        }
    }

    private struct Identity {
        let startSeconds: UInt64
        let command: CommandSignature
        let name: String
    }

    // proc_name is a syscall plus a fresh String per call, so memoize by pid, start time
    // and command. The start time makes pid reuse safe; pbi_comm and pbi_name change when a
    // process runs another program with exec, which keeps its pid and start time (seen 2026-12-24).
    // Evicted in processes() once a pid disappears, so the cache is bounded by the live process count.
    private static let names = OSAllocatedUnfairLock(initialState: [pid_t: Identity]())

    // Test hook for the selftest target: proc_name fetches (cache misses) so far.
    package static let nameFetches = OSAllocatedUnfairLock(initialState: 0)

    /// A running process's parent and name, read now. The process sample is up to 5 s old.
    public static func process(_ pid: pid_t) -> (parent: pid_t, name: String)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 256)
        return (info.kp_eproc.e_ppid, readName(pid, buffer: &buffer))
    }

    private static func readName(_ pid: pid_t, buffer: inout [UInt8]) -> String {
        let length = buffer.withUnsafeMutableBytes { raw in
            proc_name(pid, raw.baseAddress, UInt32(raw.count))
        }
        let decoded = String(decoding: buffer.prefix(Int(max(length, 0))), as: UTF8.self)
        let kernelName = decoded.isEmpty ? "pid \(pid)" : decoded
        return ProcessName.isVersionNumber(kernelName)
            ? executablePath(pid).map { ProcessName.display(kernelName: kernelName, executablePath: $0) } ?? kernelName
            : kernelName
    }

    /// The executable's full path; nil when the process exited or belongs to
    /// another user.
    package static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBytes { raw in
            proc_pidpath(pid, raw.baseAddress, UInt32(raw.count))
        }
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// The folder a process runs in; nil when it exited or belongs to another user.
    public static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let infoSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, infoSize) == infoSize else {
            return nil
        }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    package static func footprint(_ pid: pid_t) -> UInt64? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return nil }
        return usage.ri_phys_footprint
    }
}
