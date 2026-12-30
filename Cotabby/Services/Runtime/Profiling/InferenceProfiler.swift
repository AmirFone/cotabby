import Foundation
import Logging

/// File overview:
/// The inference profile: every run of an on-device model, how long each part of it took, what it
/// cost and what the Mac was doing at the time, kept in one local file that goes out with the
/// training export.
///
/// Why this exists: "it feels slow" could be a cold model, a GPU another app is using, a Mac out of
/// memory reading the weights back from disk, two of Cotabby's own models running at once, or work
/// nobody waited for. The record had one number per word for all of these (`lag.model`). Here each
/// run says which it was, so what to make faster is read off and not guessed.
///
/// It is always on, unlike the training record beside it, because it holds no text: see
/// `InferenceProfile` for what a line may hold.
///
/// What it must never do is slow down what it measures:
/// - A run pays for two clock reads, two readings of the process's counters and a lock: a few
///   microseconds against several thousand (`InferenceProfilerTests` prints what it is).
/// - Everything else happens on `disk`: reading the Mac's state (at most once a second) and its
///   applications (every ten seconds, sooner after trouble), turning lines into JSON, and writing them,
///   many at a time.
///
/// Owned by `CotabbyAppEnvironment` for the life of the app and handed to each service that runs a
/// model. Safe to call from any thread, as those services each have a queue of their own.
nonisolated final class InferenceProfiler: @unchecked Sendable {
    /// This launch's name in the file and when it began. The training record is given the same one,
    /// so a slow word there and the model runs behind it here can be laid side by side.
    struct Launch: Sendable {
        let run: String
        let started: UInt64

        init(run: String = String(UUID().uuidString.prefix(8)).lowercased(), started: UInt64 = ModelWork.now()) {
            self.run = run
            self.started = started
        }

        func milliseconds(at time: UInt64 = ModelWork.now()) -> Int { Int((time &- started) / 1_000_000) }
    }

    /// About a week of heavy typing: a word is some five runs of the strip's model, three kilobytes in
    /// all with the readings. Past this the older half goes.
    static let maximumBytes = 40_000_000
    private static let machineReadingEvery: UInt64 = 1_000_000_000
    private static let appsReadingEvery: UInt64 = 10_000_000_000
    /// After something slow or wrong, how old a reading may be and still be about it.
    private static let appsReadingAfterTrouble: UInt64 = 2_000_000_000
    /// A run this long is one the writer sees, so the Mac is read again as it ends: what was in
    /// its way may have come after it started.
    private static let slowRun: UInt64 = 100_000_000

    let launch: Launch
    let fileURL: URL?
    private let version: String
    private let readMachine: () -> MachineState
    private let readApps: () -> AppUsageReading?
    private let disk = DispatchQueue(label: "com.cotabby.inference-profile", qos: .utility)
    private let secondsBetweenWrites: TimeInterval
    private let maximumBytes: Int

    /// Guards the seven below; held for a few assignments at a time.
    private let lock = NSLock()
    private var runs = 0
    private var running: [Int: (feature: InferenceFeature, alongside: Set<InferenceFeature>)] = [:]
    private var lastEnded: [String: UInt64] = [:]
    private var machineReading: Reading?
    private var appsReading: Reading?
    private var dayAt: (minute: Int, day: String)?
    /// The slowest spelling decision and strip choice since the last word was written down.
    private var slowest: [Stage: UInt64] = [:]

    /// A reading that was asked for: its number in the file, and when.
    private struct Reading {
        let number: Int
        let time: UInt64
    }

    /// Work on the main thread, between a key and what the writer sees; `spellingAhead` is done in the
    /// pause after a key, where only the next key can be waiting.
    enum Stage { case spelling, spellingAhead, choosing }

    /// Touched only on `disk`.
    private var waiting = Data()
    private var isWriteDue = false
    /// The launch line and the lines of the models loaded so far. They come first in a new file, and
    /// are written again after the file was deleted or cut, or the runs in it would belong to nothing.
    private var launchLine: Data?
    private var models: [Data] = []
    private var needsHeaders = true
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // Sorted, as the training record's lines are, so a marker such as `"event":"pass"` can be counted in the bytes.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// - Parameter fileURL: nil keeps nothing, which is how the tests' host app runs.
    init(
        fileURL: URL? = InferenceProfiler.defaultFileURL(), launch: Launch = Launch(),
        version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        secondsBetweenWrites: TimeInterval = 10, maximumBytes: Int = InferenceProfiler.maximumBytes,
        readMachine: (() -> MachineState)? = nil, readApps: (() -> AppUsageReading?)? = nil
    ) {
        self.fileURL = fileURL
        self.launch = launch
        self.version = version
        self.secondsBetweenWrites = secondsBetweenWrites
        self.maximumBytes = maximumBytes
        let sampler = MachineSampler()
        self.readMachine = readMachine ?? { sampler.read() }
        let appSampler = AppUsageSampler()
        self.readApps = readApps ?? { appSampler.read() }
    }

    nonisolated deinit {}

    static func defaultFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Cotabby", isDirectory: true)
            .appendingPathComponent("inference-profile.jsonl")
    }

    // MARK: - Recording

    /// Starts the record of one run. Call `finish` on what it returns when the model is done, and
    /// `close` once it is known what became of the answer.
    ///
    /// - Parameters:
    ///   - requestedAt: when the answer was asked for (`ModelWork.now`), if that was earlier.
    ///   - staysOnThread: false when the run hops threads (Apple's model), where one thread's CPU
    ///     time would say nothing.
    func begin(
        _ feature: InferenceFeature, _ kind: String, model: String, requestedAt: UInt64? = nil, staysOnThread: Bool = true
    ) -> InferenceRun {
        let now = ModelWork.now()
        lock.lock()
        runs += 1
        let number = runs
        let others = Set(running.values.map(\.feature))
        for key in running.keys { running[key]?.alongside.insert(feature) }
        running[number] = (feature, others)
        let idle = lastEnded[model].map { now &- $0 }
        lock.unlock()

        let machine = machineReading(noOlderThan: Self.machineReadingEvery, at: now)
        _ = appsReading(noOlderThan: Self.appsReadingEvery, at: now)
        var line = InferencePassLine(
            run: launch.run, number: number, at: launch.milliseconds(at: now), day: today(), feature: feature, kind: kind,
            model: model
        )
        line.waited = InferenceTime.milliseconds(now &- min(requestedAt ?? now, now))
        line.idle = idle.map(InferenceTime.milliseconds)
        line.machine = machine.number
        line.machineAge = InferenceTime.milliseconds(now &- min(machine.time, now))
        return InferenceRun(profiler: self, line: line, requestedAt: requestedAt ?? now, staysOnThread: staysOnThread)
    }

    /// A model was loaded: what it is, for reading its runs by.
    func noteModel(_ model: String, for feature: InferenceFeature, facts: ModelFacts) {
        let line = InferenceModelLine(run: launch.run, at: launch.milliseconds(), feature: feature, model: model, facts: facts)
        disk.async {
            guard let data = self.encoded(line) else { return }
            // They go out with the next line in any case; if they already have, this one goes now.
            self.models.append(data)
            if !self.needsHeaders { self.append(data) }
        }
    }

    /// Called by a run as it ends. Returns what else of Cotabby's ran meanwhile.
    fileprivate func ended(number: Int, model: String, at time: UInt64) -> Set<InferenceFeature> {
        lock.lock()
        defer { lock.unlock() }
        lastEnded[model] = time
        return running.removeValue(forKey: number)?.alongside ?? []
    }

    fileprivate func readingsAfterRun(lasting nanoseconds: UInt64, endedAt time: UInt64) -> (machine: Int?, apps: Int) {
        guard nanoseconds >= Self.slowRun else {
            return (nil, appsReading(noOlderThan: Self.appsReadingEvery, at: time).number)
        }
        return (
            machineReading(noOlderThan: Self.slowRun, at: time).number,
            appsReading(noOlderThan: Self.appsReadingAfterTrouble, at: time).number
        )
    }

    /// Runs `work`, one stage between a key and the screen, and keeps the slowest for the word.
    func timed<Result>(_ stage: Stage, _ work: () -> Result) -> Result {
        let started = ModelWork.now()
        let result = work()
        let took = ModelWork.now() - started
        lock.lock()
        slowest[stage] = max(slowest[stage] ?? 0, took)
        lock.unlock()
        return result
    }

    /// The writer finished a word or picked it. Called for every one, whether or not the training
    /// record is on; the word is only measured here.
    func noteWord(_ use: StripUse) {
        let now = ModelWork.now()
        lock.lock()
        let stages = slowest
        slowest = [:]
        lock.unlock()
        let word = use.word.lowercased()
        let listed = use.draws.first { draw in draw.shown.contains { $0.lowercased() == word } }
        var line = InferenceWordLine(
            run: launch.run, at: launch.milliseconds(at: now), day: today(), letters: use.lettersTyped,
            length: use.word.count, draws: use.draws.count
        )
        line.key = use.timing?.key
        line.strip = use.timing?.strip
        line.read = use.timing?.read
        line.model = use.timing?.model
        line.frozen = use.timing?.frozen
        line.missed = use.timing.flatMap { $0.missed > 0 ? $0.missed : nil }
        line.spelling = stages[.spelling].map(InferenceTime.milliseconds)
        line.spellingAhead = stages[.spellingAhead].map(InferenceTime.milliseconds)
        line.choosing = stages[.choosing].map(InferenceTime.milliseconds)
        line.picked = use.pickedSlot
        line.listedAt = listed?.typed.count
        line.listedSlot = listed?.shown.firstIndex { $0.lowercased() == word }
        let limit = InferenceTime.milliseconds(Self.slowRun)
        let measured: [(String, Double)] = [
            ("key", Double(line.key ?? 0)), ("strip", Double(line.strip ?? 0)), ("read", Double(line.read ?? 0)),
            ("model", Double(line.model ?? 0)), ("spelling", line.spelling ?? 0), ("choosing", line.choosing ?? 0)
        ]
        let slow = measured.filter { $0.1 >= limit }.map(\.0)
        line.slow = slow.isEmpty ? nil : slow
        line.machine = machineReading(noOlderThan: slow.isEmpty ? Self.machineReadingEvery : Self.slowRun, at: now).number
        line.apps = appsReading(noOlderThan: slow.isEmpty ? Self.appsReadingEvery : Self.appsReadingAfterTrouble, at: now).number
        write(line)
    }

    /// The kinds of `TrainingNote` that say something went wrong. Listed by name because the others
    /// are not trouble, and one (`token`) puts the outline of what was typed where these have a
    /// fixed reason.
    private static let troubles: Set<String> = ["pickMiss", "fixMiss", "tabPassed", "noStrip", "tap"]

    func noteTrouble(_ note: TrainingNote) {
        // An edit that landed is every pick; the others left something wrong in the text.
        guard Self.troubles.contains(note.kind) || (note.kind == "edit" && note.how != "landed") else { return }
        noteTrouble(kind: note.kind, how: note.how, what: note.what, left: note.left, keys: note.keys, after: note.after)
    }

    /// Something went wrong at this moment. The Mac is read again unless it was just now.
    func noteTrouble(kind: String, how: String, what: String? = nil, left: Int? = nil, keys: Int? = nil, after: Int? = nil) {
        let now = ModelWork.now()
        write(InferenceTroubleLine(
            run: launch.run, at: launch.milliseconds(at: now), day: today(), kind: kind, how: how, what: what, left: left,
            keys: keys, after: after, machine: machineReading(noOlderThan: Self.slowRun, at: now).number,
            apps: appsReading(noOlderThan: Self.appsReadingAfterTrouble, at: now).number
        ))
    }

    fileprivate func write(_ line: some Encodable & Sendable) {
        disk.async { self.encoded(line).map(self.append) }
    }

    /// The reading in force, after asking for a new one if it is older than `age`. The reading is
    /// taken on `disk`, raised for it to the priority of the run that asked: on a busy Mac a
    /// reading that waited its turn would describe a later moment.
    private func machineReading(noOlderThan age: UInt64, at now: UInt64) -> Reading {
        let (reading, isNew) = lock.withLock { Self.renew(&machineReading, ifOlderThan: age, at: now) }
        if isNew {
            disk.async(qos: .userInitiated, flags: .enforceQoS) {
                let state = self.readMachine()
                let line = InferenceMachineLine(run: self.launch.run, number: reading.number, at: self.launch.milliseconds(), state: state)
                self.encoded(line).map(self.append)
            }
        }
        return reading
    }

    private func appsReading(noOlderThan age: UInt64, at now: UInt64) -> Reading {
        let (reading, isNew) = lock.withLock { Self.renew(&appsReading, ifOlderThan: age, at: now) }
        if isNew {
            disk.async {
                guard let apps = self.readApps() else { return }
                let line = InferenceAppsLine(run: self.launch.run, number: reading.number, at: self.launch.milliseconds(), reading: apps)
                self.encoded(line).map(self.append)
            }
        }
        return reading
    }

    private static func renew(_ last: inout Reading?, ifOlderThan age: UInt64, at now: UInt64) -> (Reading, isNew: Bool) {
        if let last, now &- min(last.time, now) < age { return (last, false) }
        let next = Reading(number: (last?.number ?? 0) + 1, time: now)
        last = next
        return (next, true)
    }

    // MARK: - For the writer

    /// How many runs are in the file, counted on the bytes as `TrainingLog.sentenceCount` does.
    func runCount() -> Int {
        let data = contents()
        let marker = Data(#""event":"pass""#.utf8)
        var (count, from) = (0, data.startIndex)
        while let found = data.range(of: marker, in: from..<data.endIndex) {
            count += 1
            from = found.upperBound
        }
        return count
    }

    /// The whole profile as it goes into the export: one JSON object per line.
    func contents() -> Data {
        waitUntilWritten()
        return fileURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data()
    }

    func hasSavedData() -> Bool {
        waitUntilWritten()
        guard let fileURL, let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber else {
            return false
        }
        return size.intValue > 0
    }

    func clear() {
        disk.sync {
            waiting = Data()
            needsHeaders = true
            guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                CotabbyLogger.app.error("Could not delete the inference profile: \(error.localizedDescription)")
            }
        }
    }

    /// Returns once every line so far is in the file. Asked before the app quits and before the file is read.
    func waitUntilWritten() {
        disk.sync { writeWaiting() }
    }

    // MARK: - File (on `disk`)

    private func encoded(_ line: some Encodable) -> Data? {
        do {
            return try encoder.encode(line)
        } catch {
            CotabbyLogger.app.error("Could not encode a line of the inference profile: \(error.localizedDescription)")
            return nil
        }
    }

    /// Lines are written together, a few seconds' worth at a time: opening a file is slow on a Mac
    /// whose security software looks at every one, and a word is several runs.
    private func append(_ line: Data) {
        guard fileURL != nil else { return }
        if needsHeaders {
            needsHeaders = false
            waiting += headers()
        }
        waiting += line + Self.lineBreak
        guard !isWriteDue else { return }
        isWriteDue = true
        disk.asyncAfter(deadline: .now() + secondsBetweenWrites) { [weak self] in self?.writeWaiting() }
    }

    private static let lineBreak = Data("\n".utf8)

    private func headers() -> Data {
        if launchLine == nil {
            launchLine = encoded(InferenceLaunchLine(run: launch.run, day: today(), version: version, hardware: MachineSampler.hardware()))
        }
        return ([launchLine].compactMap { $0 } + models).reduce(into: Data()) { $0 += $1 + Self.lineBreak }
    }

    private func writeWaiting() {
        isWriteDue = false
        guard let fileURL, !waiting.isEmpty else { return }
        let data = waiting
        waiting = Data()
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                // Readable by this user only, like the training record.
                FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            if try handle.offset() > UInt64(maximumBytes) { try keepNewerHalf(of: fileURL) }
        } catch {
            CotabbyLogger.app.error("Could not write the inference profile: \(error.localizedDescription)")
        }
    }

    private func keepNewerHalf(of fileURL: URL) throws {
        let data = try Data(contentsOf: fileURL)
        guard let lineBreak = data[(data.startIndex + data.count / 2)...].firstIndex(of: UInt8(ascii: "\n")) else { return }
        // The lines that say which build, Mac and models these runs belong to went with the older half.
        try (headers() + data[data.index(after: lineBreak)...]).write(to: fileURL, options: .atomic)
        // Replacing the file gives it the folder's usual permissions; it stays the writer's own.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    // MARK: - Small things

    /// A calendar day (`2026-12-26`), as the training record keeps; never the time of day. Worked out once
    /// a minute, because the calendar takes longer to ask than everything else a run pays for.
    private func today() -> String {
        let minute = time(nil) / 60
        return lock.withLock {
            if let dayAt, dayAt.minute == minute { return dayAt.day }
            let day = Self.day(of: Date())
            dayAt = (minute, day)
            return day
        }
    }

    private static func day(of date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// One run being timed. Made by `InferenceProfiler.begin`, used by whoever runs the model, and gone
/// once closed. `finish` and `close` are apart because they happen on different threads: the model's
/// queue knows when the run ended, the main thread what became of its answer.
nonisolated final class InferenceRun: @unchecked Sendable {
    private let profiler: InferenceProfiler
    private var line: InferencePassLine
    private let requestedAt: UInt64
    private let started: UInt64
    private let usage: ProcessUsage?
    private let threadCPU: UInt64?
    private var endedAt: UInt64?

    fileprivate init(profiler: InferenceProfiler, line: InferencePassLine, requestedAt: UInt64, staysOnThread: Bool) {
        self.profiler = profiler
        self.line = line
        self.requestedAt = requestedAt
        usage = .now()
        threadCPU = staysOnThread ? ProcessUsage.threadCPU() : nil
        // Last, so the run is not charged for the readings above.
        started = ModelWork.now()
    }

    nonisolated deinit {}

    /// The model is done. Takes every reading now, so what happens to the answer afterwards is not
    /// counted as the model's.
    func finish(_ outcome: String = "ok", work: ModelWork = ModelWork(), dropped: [String: Int] = [:]) {
        guard endedAt == nil else { return }
        let ended = ModelWork.now()
        endedAt = ended
        if let threadCPU { line.cpu = InferenceTime.milliseconds(ProcessUsage.threadCPU() &- threadCPU) }
        line.outcome = outcome
        line.total = InferenceTime.milliseconds(ended &- started)
        if let usage, let now = ProcessUsage.now() { noteCost(from: usage, to: now) }
        note(work)
        line.dropped = dropped.isEmpty ? nil : dropped
        let alongside = profiler.ended(number: line.number, model: line.model, at: ended)
        line.alongside = alongside.isEmpty ? nil : alongside.sorted { $0.rawValue < $1.rawValue }
        let readings = profiler.readingsAfterRun(lasting: ended &- started, endedAt: ended)
        (line.machineAfter, line.apps) = (readings.machine, readings.apps)
    }

    /// The thread that wanted the answer has it: since `finish`, it was waiting for that thread.
    func answerArrived() {
        if let endedAt { line.handOver = InferenceTime.milliseconds(ModelWork.now() &- endedAt) }
    }

    /// Writes the run down.
    /// - Parameter fate: see `InferencePassLine.fate`.
    func close(fate: String? = nil) {
        if endedAt == nil { finish("failed") }
        line.fate = fate
        profiler.write(line)
    }

    /// `finish` and `close` for a run nobody else has a say about. A task that failed because it was
    /// cancelled did not fail.
    func end(_ outcome: String, work: ModelWork = ModelWork()) {
        finish(outcome == "failed" && Task.isCancelled ? "cancelled" : outcome, work: work)
        close()
    }

    private func noteCost(from before: ProcessUsage, to after: ProcessUsage) {
        let cpu = after.cpu &- before.cpu
        line.appCpu = InferenceTime.milliseconds(cpu)
        line.fastCores = cpu > 0 ? MachineSampler.rounded(min(Double(after.fastCoreCPU &- before.fastCoreCPU) / Double(cpu), 1)) : nil
        let runnable = after.runnable &- before.runnable
        line.cpuWait = InferenceTime.milliseconds(runnable > cpu ? runnable - cpu : 0)
        line.pageIns = Self.unlessZero(Int(after.pageIns &- before.pageIns))
        line.diskKB = Self.unlessZero(Int((after.diskBytesRead &- before.diskBytesRead) >> 10))
        line.energy = MachineSampler.rounded(Double(after.energyNanojoules &- before.energyNanojoules) / 1_000_000)
    }

    /// Zero means the engine does not tell, or there was none; either way there is nothing to write.
    private func note(_ work: ModelWork) {
        func share(_ nanoseconds: UInt64) -> Double? { nanoseconds > 0 ? InferenceTime.milliseconds(nanoseconds) : nil }
        line.firstToken = work.firstResultAt.map { InferenceTime.milliseconds($0 &- min(requestedAt, $0)) }
        line.submit = share(work.submit)
        line.gpuWait = share(work.gpuWait)
        line.scoring = share(work.scoring)
        line.reading = share(work.reading)
        line.writing = share(work.writing)
        line.slowest = share(work.slowest)
        line.text = Self.unlessZero(work.text)
        line.reused = Self.unlessZero(work.reused)
        line.read = Self.unlessZero(work.read)
        line.written = Self.unlessZero(work.written)
        line.decodes = Self.unlessZero(work.decodes)
        line.branches = Self.unlessZero(work.branches)
    }

    private static func unlessZero(_ value: Int) -> Int? { value == 0 ? nil : value }
}
