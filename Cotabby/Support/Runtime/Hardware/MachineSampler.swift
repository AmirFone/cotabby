import Darwin
import Foundation
import IOKit
import IOKit.ps

/// File overview:
/// Reads what the Mac and Cotabby are doing, for the inference profile. Every call here was timed on
/// an M3 Max before it was let in: the two per-run readings (`ProcessUsage.now`, `threadCPU`) take
/// about a microsecond, a whole `MachineSampler.read` under fifty, the battery (about ninety) is
/// asked every half minute.
///
/// Per-app GPU time is not here because macOS answers zero for it on Apple silicon
/// (`task_power_info_v2`, measured with a 48 ms GPU job); the profile times the wait for the GPU.

/// What Cotabby has used since it was launched; the difference of two is what a run cost.
nonisolated struct ProcessUsage: Equatable, Sendable {
    /// Nanoseconds.
    var cpu: UInt64 = 0
    var fastCoreCPU: UInt64 = 0
    /// Time its threads were running or ready to run. More than `cpu` means they waited for a core.
    var runnable: UInt64 = 0
    var pageIns: UInt64 = 0
    var diskBytesRead: UInt64 = 0
    var energyNanojoules: UInt64 = 0
    /// As it stands, not a total.
    var footprintBytes: UInt64 = 0
    /// Tells a process from a later one that was given the same number.
    var started: UInt64 = 0

    /// CPU time of the calling thread, in nanoseconds.
    static func threadCPU() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    /// The kernel counts these times in ticks of its own clock, 125/3 nanoseconds each on Apple
    /// silicon; the ratio is asked for once.
    private static let timebase: (numerator: UInt64, denominator: UInt64) = {
        var info = mach_timebase_info()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else { return (1, 1) }
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    /// Nil for a process of the system's or another user's, which macOS does not let an app read.
    static func now(of pid: pid_t = getpid()) -> ProcessUsage? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            // The C call takes "a pointer to some version of the struct"; the version is the second argument.
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard status == 0 else { return nil }
        func nanoseconds(_ ticks: UInt64) -> UInt64 { ticks * timebase.numerator / timebase.denominator }
        return ProcessUsage(
            cpu: nanoseconds(info.ri_user_time + info.ri_system_time),
            fastCoreCPU: nanoseconds(info.ri_user_ptime + info.ri_system_ptime),
            runnable: nanoseconds(info.ri_runnable_time), pageIns: info.ri_pageins,
            diskBytesRead: info.ri_diskio_bytesread, energyNanojoules: info.ri_energy_nj,
            footprintBytes: info.ri_phys_footprint, started: info.ri_proc_start_abstime
        )
    }
}

/// Not thread-safe: it keeps the counters of its last reading, so its owner reads on one queue.
nonisolated final class MachineSampler {
    private struct Counters {
        let time: UInt64
        let cores: [(busy: UInt64, all: UInt64)]
        let memory: vm_statistics64?
        let app: ProcessUsage?
    }

    private var last: Counters?
    private var power = Power()
    private var powerReadAt: UInt64?
    private static let batteryIsGoodFor: UInt64 = 30_000_000_000
    /// Which cores are efficiency cores, by number, asked once.
    private lazy var slowCores = Self.efficiencyCores()

    nonisolated deinit {}

    /// After a pause the counters since the last reading would average the pause away, just when a
    /// cold start is being asked about. So a new pair is taken, this far apart.
    private static let staleAfter: UInt64 = 5_000_000_000
    private static let freshPairApart: useconds_t = 100_000

    func read() -> MachineState {
        if last.map({ ModelWork.now() - $0.time > Self.staleAfter }) ?? true {
            last = Counters(time: ModelWork.now(), cores: Self.coreTicks(), memory: Self.memoryStatistics(), app: .now())
            usleep(Self.freshPairApart)
        }
        let counters = Counters(time: ModelWork.now(), cores: Self.coreTicks(), memory: Self.memoryStatistics(), app: .now())
        defer { last = counters }
        var state = MachineState()
        readGauges(into: &state, counters: counters)
        if let last { readRates(into: &state, from: last, to: counters) }
        return state
    }

    private func readGauges(into state: inout MachineState, counters: Counters) {
        var load = [Double](repeating: 0, count: 1)
        if getloadavg(&load, 1) == 1 { state.load = Self.rounded(load[0]) }
        state.memoryFree = Self.integer("kern.memorystatus_level").map { Double($0) / 100 }
        state.pressure = Self.integer("kern.memorystatus_vm_pressure_level").map { $0 >= 4 ? "critical" : $0 >= 2 ? "warning" : "normal" }
        let pageBytes = UInt64(vm_kernel_page_size)
        if let memory = counters.memory {
            state.compressedMB = Int((UInt64(memory.compressor_page_count) * pageBytes) >> 20)
            state.wiredMB = Int((UInt64(memory.wire_count) * pageBytes) >> 20)
        }
        state.swapMB = Self.swapUsed().map { Int($0 >> 20) }
        state.appMB = counters.app.map { Int($0.footprintBytes >> 20) }
        if let graphics = Self.graphicsStatistics() {
            state.gpu = (graphics["Device Utilization %"] as? NSNumber).map { $0.doubleValue / 100 }
            state.gpuMB = (graphics["In use system memory"] as? NSNumber).map { Int($0.uint64Value >> 20) }
        }
        let process = ProcessInfo.processInfo
        state.thermal = Self.name(of: process.thermalState)
        state.lowPower = process.isLowPowerModeEnabled
        if powerReadAt.map({ counters.time - $0 >= Self.batteryIsGoodFor }) ?? true {
            power = Self.readPower()
            powerReadAt = counters.time
        }
        state.onBattery = power.onBattery
        state.charge = power.charge
    }

    private func readRates(into state: inout MachineState, from last: Counters, to now: Counters) {
        let nanoseconds = Double(now.time - last.time)
        guard nanoseconds > 0 else { return }
        state.over = Self.rounded(nanoseconds / 1_000_000)
        if last.cores.count == now.cores.count, !now.cores.isEmpty {
            func busy(_ belongs: (Int) -> Bool) -> Double? {
                var (busy, all) = (UInt64(0), UInt64(0))
                for index in now.cores.indices where belongs(index) {
                    // The kernel's counters are 32 bits wide and start again from zero.
                    busy += (now.cores[index].busy &- last.cores[index].busy) & 0xFFFF_FFFF
                    all += (now.cores[index].all &- last.cores[index].all) & 0xFFFF_FFFF
                }
                return all > 0 ? Self.rounded(min(Double(busy) / Double(all), 1)) : nil
            }
            state.cpu = busy { _ in true }
            if !slowCores.isEmpty {
                state.fastCores = busy { !slowCores.contains($0) }
                state.slowCores = busy { slowCores.contains($0) }
            }
        }
        if let before = last.app, let after = now.app {
            state.appCores = Self.rounded(Double(after.cpu &- before.cpu) / nanoseconds)
        }
        if let before = last.memory, let after = now.memory {
            func megabytes(_ pages: UInt64) -> Double { Self.rounded(Double(pages) * Double(vm_kernel_page_size) / 1_048_576) }
            state.swapInMB = megabytes(after.swapins &- before.swapins)
            state.swapOutMB = megabytes(after.swapouts &- before.swapouts)
            state.pageInMB = megabytes(after.pageins &- before.pageins)
        }
    }

    /// The Mac itself, for the launch line.
    static func hardware() -> MachineHardware {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let hasTwoKinds = (integer("hw.nperflevels") ?? 1) > 1
        return MachineHardware(
            system: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            mac: text("hw.model"), chip: text("machdep.cpu.brand_string"),
            fastCores: integer(hasTwoKinds ? "hw.perflevel0.logicalcpu" : "hw.logicalcpu"),
            slowCores: hasTwoKinds ? integer("hw.perflevel1.logicalcpu") : 0,
            gpuCores: (graphicsProperty("gpu-core-count") as? NSNumber)?.intValue,
            memoryGB: Int((ProcessInfo.processInfo.physicalMemory + (1 << 29)) >> 30)
        )
    }

    // MARK: - Asking the system

    static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    private static func name(of state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private static func integer(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        // Some of these are 32 bits wide; the rest of `value` is still zero then.
        return size == 4 ? Int(Int32(truncatingIfNeeded: value)) : Int(value)
    }

    private static func text(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
    }

    private static func swapUsed() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : nil
    }

    /// The port is asked for once: every call of `mach_host_self` hands out a right to it that
    /// would have to be given back.
    private static let host = mach_host_self()

    private static func memoryStatistics() -> vm_statistics64? {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        return status == KERN_SUCCESS ? statistics : nil
    }

    private static func coreTicks() -> [(busy: UInt64, all: UInt64)] {
        var cores: natural_t = 0
        var ticks: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &ticks, &count) == KERN_SUCCESS, let ticks else { return [] }
        // The kernel allocated the array in this process; it is ours to give back.
        let bytes = vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.size)
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: ticks), bytes) }
        return (0..<Int(cores)).map { core in
            let states = (0..<Int(CPU_STATE_MAX)).map { UInt64(UInt32(bitPattern: ticks[core * Int(CPU_STATE_MAX) + $0])) }
            let all = states.reduce(0, +)
            return (all - states[Int(CPU_STATE_IDLE)], all)
        }
    }

    /// Time all cores together have been busy, in nanoseconds; the kernel counts it in hundredths of a second.
    static func busyNanoseconds() -> UInt64? {
        let cores = coreTicks()
        return cores.isEmpty ? nil : cores.reduce(0) { $0 + $1.busy } * 10_000_000
    }

    private static func graphicsProperty(_ name: String) -> Any? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func graphicsStatistics() -> [String: Any]? {
        graphicsProperty("PerformanceStatistics") as? [String: Any]
    }

    /// Core numbers of the efficiency cores, from the registry's list of cores; empty on a Mac
    /// with one kind. Not guessed from the numbering: which kind comes first differs by chip.
    private static func efficiencyCores() -> Set<Int> {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPlatformDevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var found = Set<Int>()
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let kind = property("cluster-type") as? Data, kind.first == UInt8(ascii: "E"),
                  let number = property("logical-cpu-id") as? NSNumber else { continue }
            found.insert(number.intValue)
        }
        return found
    }

    private struct Power {
        var onBattery: Bool?
        var charge: Double?
    }

    private static func readPower() -> Power {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return Power() }
        let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onBattery = source.map { $0 == kIOPSBatteryPowerValue }
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef], let first = list.first,
              let details = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any],
              let now = details[kIOPSCurrentCapacityKey] as? Int, let full = details[kIOPSMaxCapacityKey] as? Int, full > 0
        else { return Power(onBattery: onBattery) }
        return Power(onBattery: onBattery, charge: rounded(Double(now) / Double(full)))
    }
}
