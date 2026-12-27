import Darwin
import Foundation
import IOKit

/// File overview:
/// Which applications are using the Mac, for the inference profile: a slow word next to "a video call
/// had three quarters of the GPU" is a different problem from the same word on a quiet Mac, and the
/// totals in `MachineState` cannot tell whose load it is.
///
/// Read from the kernel's own counters, with no window, title or document looked at: a name and
/// what it used. Two sweeps over about a thousand processes cost four milliseconds on an M3 Max,
/// so it is asked for every ten seconds and when something went wrong, never per run.

/// What one application used, all of its processes taken together (a browser is dozens).
nonisolated struct AppUsage: Codable, Equatable, Sendable {
    let name: String
    /// Cores kept busy, on average, since the reading before.
    var cores: Double = 0
    var megabytes = 0
    /// Share of the time the GPU worked for it.
    var gpu: Double?
    var diskMB: Double?
}

nonisolated struct AppUsageReading: Codable, Equatable, Sendable {
    /// Milliseconds since the reading before, which everything but memory is counted over.
    var over: Double
    /// The heaviest by processor, memory and GPU, most processor time first.
    var apps: [AppUsage]
    /// Cores kept busy by processes macOS does not let an app look at: the system's own and those
    /// of other users, which on a managed Mac includes its security software.
    var hiddenCores: Double?
    /// Those by name, when they were busy enough to be worth asking for.
    var hidden: [AppUsage]?
}

/// Not thread-safe: it keeps the counters of its last reading, so its owner reads on one queue.
nonisolated final class AppUsageSampler {
    private struct Process {
        let started: UInt64
        let app: String
        var cpu: UInt64
        var disk: UInt64
        var bytes: UInt64
    }

    /// What the processes of one application used between two readings, and hold now.
    private struct Used {
        var cpu: UInt64 = 0
        var bytes: UInt64 = 0
        var disk: UInt64 = 0
        var gpu: UInt64 = 0
    }

    private struct Counters {
        let time: UInt64
        var processes: [pid_t: Process]
        /// Nanoseconds of GPU time by process.
        let gpu: [pid_t: UInt64]
        let allCores: UInt64?
    }

    private var last: Counters?
    private var lastAskedForHidden: UInt64 = 0
    /// Past this a reading says what happened over a coffee, not over a word; a fresh pair is taken.
    private static let staleAfter: UInt64 = 20_000_000_000
    private static let freshPairApart: useconds_t = 300_000
    /// How many of the heaviest are named by each measure.
    private static let listed = 5
    /// Worth a tenth of a second of `ps` to put a name to, and no more often than this.
    private static let hiddenWorthNaming = 1.0
    private static let namesHiddenEvery: UInt64 = 60_000_000_000

    nonisolated deinit {}

    /// What each application used since the last reading; nil when the system tells nothing.
    func read() -> AppUsageReading? {
        if last.map({ ModelWork.now() - $0.time > Self.staleAfter }) ?? true {
            last = counters(knowing: last?.processes ?? [:])
            usleep(Self.freshPairApart)
        }
        guard let before = last else { return nil }
        let now = counters(knowing: before.processes)
        last = now
        return reading(from: before, to: now)
    }

    private func reading(from before: Counters, to now: Counters) -> AppUsageReading? {
        let nanoseconds = Double(now.time - before.time)
        guard nanoseconds > 0 else { return nil }
        var usage: [String: Used] = [:]
        var readable: UInt64 = 0
        for (pid, process) in now.processes {
            // A process that was not there before did all it ever did in between.
            let earlier = before.processes[pid].flatMap { $0.started == process.started ? $0 : nil }
            let cpu = process.cpu &- (earlier?.cpu ?? 0)
            readable += cpu
            var app = usage[process.app] ?? Used()
            app.cpu += cpu
            app.bytes += process.bytes
            app.disk += process.disk &- (earlier?.disk ?? 0)
            usage[process.app] = app
        }
        for (pid, time) in now.gpu {
            // Without an earlier count there is no telling how much of it is new.
            guard let earlier = before.gpu[pid], time > earlier else { continue }
            let name = now.processes[pid]?.app ?? Self.applicationName(of: pid)
            usage[name, default: Used()].gpu += time - earlier
        }
        let apps = usage.map { name, used in
            AppUsage(
                name: name, cores: MachineSampler.rounded(Double(used.cpu) / nanoseconds), megabytes: Int(used.bytes >> 20),
                gpu: used.gpu > 0 ? MachineSampler.rounded(Double(used.gpu) / nanoseconds) : nil,
                diskMB: used.disk >= 1 << 20 ? MachineSampler.rounded(Double(used.disk) / 1_048_576) : nil
            )
        }
        var reading = AppUsageReading(over: InferenceTime.milliseconds(UInt64(nanoseconds)), apps: Self.heaviest(of: apps))
        if let all = now.allCores, let earlier = before.allCores {
            let hidden = max(Double(all &- earlier) - Double(readable), 0) / nanoseconds
            reading.hiddenCores = MachineSampler.rounded(hidden)
            if hidden >= Self.hiddenWorthNaming, now.time - lastAskedForHidden >= Self.namesHiddenEvery {
                lastAskedForHidden = now.time
                reading.hidden = Self.hiddenProcesses(besides: Set(now.processes.keys))
            }
        }
        return reading
    }

    /// The heaviest by each measure, each once.
    static func heaviest(of apps: [AppUsage]) -> [AppUsage] {
        let byCPU = apps.filter { $0.cores >= 0.05 }.sorted { $0.cores > $1.cores }.prefix(listed)
        let byMemory = apps.sorted { $0.megabytes > $1.megabytes }.prefix(listed)
        let byGPU = apps.filter { ($0.gpu ?? 0) >= 0.01 }.sorted { ($0.gpu ?? 0) > ($1.gpu ?? 0) }.prefix(listed)
        var names = Set<String>()
        return (byCPU + byMemory + byGPU).filter { names.insert($0.name).inserted }
            .sorted { ($0.cores, $0.megabytes) > ($1.cores, $1.megabytes) }
    }

    // MARK: - Asking the system

    private func counters(knowing known: [pid_t: Process]) -> Counters {
        var processes: [pid_t: Process] = [:]
        for pid in Self.processIdentifiers() {
            guard let usage = ProcessUsage.now(of: pid) else { continue }
            // The name of a process never changes, and looking it up costs more than the rest.
            let app = known[pid].flatMap { $0.started == usage.started ? $0.app : nil } ?? Self.applicationName(of: pid)
            processes[pid] = Process(
                started: usage.started, app: app, cpu: usage.cpu, disk: usage.diskBytesRead, bytes: usage.footprintBytes
            )
        }
        return Counters(time: ModelWork.now(), processes: processes, gpu: Self.gpuTimes(), allCores: MachineSampler.busyNanoseconds())
    }

    private static func processIdentifiers() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        // A few more, for those started since the count.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(filled, 0))).filter { $0 > 0 }
    }

    private static func applicationName(of pid: pid_t) -> String {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
              let path = String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8) else { return "unknown" }
        return applicationName(ofPath: path)
    }

    /// The outermost app bundle in the path, so a browser's helpers count as the browser; the
    /// file's own name for everything else.
    static func applicationName(ofPath path: String) -> String {
        let parts = path.split(separator: "/")
        if let bundle = parts.first(where: { $0.hasSuffix(".app") }) { return String(bundle.dropLast(4)) }
        return parts.last.map(String.init) ?? "unknown"
    }

    /// GPU time by process, from the graphics driver's list of who has it open.
    private static func gpuTimes() -> [pid_t: UInt64] {
        let accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard accelerator != 0 else { return [:] }
        defer { IOObjectRelease(accelerator) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var times: [pid_t: UInt64] = [:]
        while case let client = IOIteratorNext(iterator), client != 0 {
            defer { IOObjectRelease(client) }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(client, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            // `pid 512, WindowServer`
            guard let creator = property("IOUserClientCreator") as? String, let pid = processIdentifier(inCreator: creator),
                  let usage = property("AppUsage") as? [[String: Any]] else { continue }
            times[pid, default: 0] += usage.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
        }
        return times
    }

    static func processIdentifier(inCreator creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        return pid_t(creator.dropFirst(4).prefix { $0.isNumber })
    }

    /// The busiest processes an app may not look at itself. `ps` may: it is the system's own tool,
    /// made for this. Starting it takes about a tenth of a second, hence `namesHiddenEvery`.
    private static func hiddenProcesses(besides readable: Set<pid_t>) -> [AppUsage]? {
        let process = Foundation.Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Aceo", "pid=,pcpu=,rss=,comm="]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return hiddenProcesses(inListing: String(bytes: data, encoding: .utf8) ?? "", besides: readable)
    }

    static func hiddenProcesses(inListing listing: String, besides readable: Set<pid_t>) -> [AppUsage] {
        let found = listing.split(separator: "\n").compactMap { line -> AppUsage? in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = pid_t(fields[0]), !readable.contains(pid),
                  let percent = Double(fields[1]), percent >= 5, let kilobytes = Int(fields[2]) else { return nil }
            let name = fields[3].trimmingCharacters(in: .whitespaces)
            return AppUsage(name: name, cores: MachineSampler.rounded(percent / 100), megabytes: kilobytes >> 10)
        }
        return Array(found.sorted { $0.cores > $1.cores }.prefix(listed))
    }
}
