import Foundation

/// File overview:
/// What an on-device model did in one run, counted by the code that drives it, and what the model
/// is. `LlamaTokenModel` and `LlamaRuntimeCore` fill these in as they work; `InferenceProfiler`
/// writes them down with what the Mac was doing at the time.
///
/// Its own file, with no dependency on the profiler, because the command-line harness
/// (`cotabby-spell`) compiles the model code without the app's services.

/// The work of one run. Times are nanoseconds, zero where the engine cannot tell them apart.
///
/// Why the time is split this way: "a pass took 40 ms" has four different cures. Time spent
/// building the pass (`submit`) is the CPU's, time waiting for its result (`gpuWait`) the GPU's,
/// time turning scores into probabilities (`scoring`) is our own arithmetic, and whatever is left of
/// the run is our own Swift around it.
nonisolated struct ModelWork: Equatable, Sendable {
    /// Pieces of text the run was about, and how many of them the model still had in memory.
    var text = 0
    var reused = 0
    /// Pieces the model read, and wrote, in this run.
    var read = 0
    var written = 0
    /// How often the model was run, and the most next pieces one of those runs tried at once.
    var decodes = 0
    var branches = 0

    var submit: UInt64 = 0
    var gpuWait: UInt64 = 0
    var scoring: UInt64 = 0
    /// Reading the prompt and writing the answer, for the ghost-text engine: its wrapper runs a
    /// whole step at a time, so its CPU and GPU shares cannot be told apart.
    var reading: UInt64 = 0
    var writing: UInt64 = 0
    /// The slowest single step.
    var slowest: UInt64 = 0
    /// When the first result was there (`ModelWork.now`), for the time to the first token.
    var firstResultAt: UInt64?

    /// The clock all of the above and the profiler read: it stands still while the Mac sleeps, so a
    /// run the lid was closed on does not count the night.
    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// A result is there. Only the first of a run counts.
    mutating func noteResult() {
        if firstResultAt == nil { firstResultAt = Self.now() }
    }

    /// Runs `body` and adds the time it took to `share`.
    mutating func timed<Result>(_ share: WritableKeyPath<ModelWork, UInt64>, _ body: () -> Result) -> Result {
        let started = Self.now()
        let result = body()
        self[keyPath: share] += Self.now() - started
        return result
    }
}

/// What a loaded model is: the numbers that explain why one is slower than another.
nonisolated struct ModelFacts: Equatable, Sendable {
    /// llama.cpp's own name for it, architecture and quantization (`qwen3 0.6B Q8_0`).
    var kind: String?
    var bytes: UInt64?
    var parameters: UInt64?
    var layers: Int?
    var contextSize: Int?
    var gpuLayers: Int?
    var threads: Int?
}
