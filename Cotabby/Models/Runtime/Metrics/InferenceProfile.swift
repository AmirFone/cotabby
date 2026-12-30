import Foundation

/// File overview:
/// The lines of the inference profile (`Services/Runtime/Profiling/InferenceProfiler.swift` writes
/// them): one per run of an on-device model, one per reading of the Mac's state, one per launch and
/// one per model loaded.
///
/// And one for each word finished and each thing that went wrong, so the moments the word selection
/// struggled can be picked out first and what was behind them looked up after.
///
/// What a line may hold, and must stay true of it: numbers, fixed words, and the names of features,
/// model files and the applications using the Mac most. **Never text the writer typed or a model
/// wrote**, not even one word, and not which app it was typed in. That is what lets the profile
/// always be on while the training record (`TrainingLog`), which holds sentences, is off until the
/// writer switches it on.
///
/// Every line carries `scope: "inference"`, the field the training export's own lines are told apart
/// by, so the profile goes into the export as it stands.
///
/// Times are milliseconds. `at` counts from the launch, on a clock that stops while the Mac sleeps.

nonisolated enum InferenceTime {
    static func milliseconds(_ nanoseconds: UInt64) -> Double { (Double(nanoseconds) / 10_000).rounded() / 100 }
}

nonisolated enum InferenceFeature: String, Codable, Sendable {
    /// The word strip's language model.
    case strip
    /// The sentence model behind the sentence check.
    case sentence
    /// Ghost text, by llama.cpp or Apple Intelligence.
    case ghostText
    /// Reading the screen for ghost text's context.
    case screenText
}

/// One run of a model.
nonisolated struct InferencePassLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "pass"
    let run: String
    /// Its place among this launch's runs.
    let number: Int
    let at: Int
    let day: String
    let feature: InferenceFeature
    /// `load`, `warmUp`, `answer`, `refinement`, `lookAhead`, `refineAndLookAhead` (both in one pass),
    /// `wake`, `correct`, `generate`, `prefill`, `ocr`.
    let kind: String
    let model: String
    /// `ok`, `known` (the answer was in hand and no pass was needed), `nothing` (it had no answer to
    /// give), `cancelled` or `failed`.
    var outcome = "ok"
    /// What became of the strip's answer: `drawn` (it redrew the strip), `known` (the strip already
    /// had it, from the look-ahead or a Backspace), `kept` (stored for the next key), `late` (the
    /// writer had typed on, so nobody read it), `warmUp`. Late answers are work for nothing.
    var fate: String?

    // Where the time went.
    /// From being asked for to starting: the queue behind the model's earlier runs.
    var waited: Double = 0
    var total: Double = 0
    /// From being asked for to the first token (or the only result).
    var firstToken: Double?
    var submit: Double?
    var gpuWait: Double?
    var scoring: Double?
    var reading: Double?
    var writing: Double?
    var slowest: Double?
    /// From the end of the run to the main thread having the answer: how busy the main thread was.
    var handOver: Double?

    // How much work it was.
    var text: Int?
    var reused: Int?
    var read: Int?
    var written: Int?
    var decodes: Int?
    var branches: Int?
    /// Requests that were replaced by a newer one before they ran, by kind, since the last run.
    var dropped: [String: Int]?

    // What it cost and what it had to share.
    /// CPU time of the thread that ran it.
    var cpu: Double?
    /// The rest is for the whole of Cotabby while the run lasted. `cpuWait` is time its threads were
    /// ready to run and had no core; `fastCores` the share of its CPU time on performance cores.
    var appCpu: Double?
    var fastCores: Double?
    var cpuWait: Double?
    /// Memory pages read back from disk: a model's weights are a mapped file, and a Mac short of
    /// memory throws them out first.
    var pageIns: Int?
    var diskKB: Int?
    var energy: Double?
    /// Since this model last ran. A GPU that has gone idle clocks down, and the next run pays.
    var idle: Double?
    /// Other models of Cotabby's that ran at the same time.
    var alongside: [InferenceFeature]?

    /// The reading of the Mac (`InferenceMachineLine.number`) this run started under, and how old it
    /// was; for a slow run, also one taken as it ended.
    var machine: Int?
    var machineAge: Double?
    var machineAfter: Int?
    /// The reading of the applications in force when it ended (`InferenceAppsLine.number`).
    var apps: Int?
}

/// One word the writer finished with the strip on: how quick Cotabby was and whether the strip helped.
///
/// The word itself is in the training record, if that is on: `run` and `at` are the same in both.
nonisolated struct InferenceWordLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "word"
    let run: String
    let at: Int
    let day: String

    // The slowest moment of each kind while the word was typed, in milliseconds.
    /// A key reaching Cotabby, the strip appearing after its key, a read of the field, a pass of the
    /// strip's model (as in `StripUse.Timing`).
    var key: Int?
    var strip: Int?
    var read: Int?
    var model: Int?
    /// The spelling engine deciding, and the strip's words being put together: both on the main
    /// thread, where the writer's next key waits behind them.
    var spelling: Double?
    /// A fix worked out before its Space, in the pause after a letter.
    var spellingAhead: Double?
    var choosing: Double?
    /// Reads the app left unanswered.
    var missed: Int?
    /// How long the app in front had shown nothing new while the word was typed. The strip then goes by
    /// the keys alone, and stands where the caret is reckoned to be.
    var frozen: Int?
    /// Which of these took a tenth of a second or more; that is where a person starts to see it.
    var slow: [String]?

    // Whether the strip helped.
    var letters: Int
    /// How long the finished word was, and how many strips were drawn on the way.
    var length: Int
    var draws: Int
    /// The slot picked, from 0; nil when the writer typed the word out.
    var picked: Int?
    /// Letters typed when the finished word first stood in the strip, and its slot then; nil when it never did.
    var listedAt: Int?
    var listedSlot: Int?

    var machine: Int?
    var apps: Int?
}

/// Something went wrong around a word, or the writer said so: the notes the training record keeps
/// (`TrainingNote`), without the word.
nonisolated struct InferenceTroubleLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "trouble"
    let run: String
    let at: Int
    let day: String
    /// `pickMiss`, `fixMiss`, `edit`, `tabPassed`, `noStrip`, `tap` or `feedback`, and its fixed reason.
    let kind: String
    let how: String
    var what: String?
    var left: Int?
    var keys: Int?
    var after: Int?
    var machine: Int?
    var apps: Int?
}

/// Which applications were using the Mac most.
nonisolated struct InferenceAppsLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "apps"
    let run: String
    let number: Int
    let at: Int
    let reading: AppUsageReading
}

/// What the Mac was doing.
nonisolated struct InferenceMachineLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "machine"
    let run: String
    let number: Int
    let at: Int
    let state: MachineState
}

/// Gauges are as they stood; everything that counts something (`cpu`, `swapIns`…) is since the
/// reading before, `over` milliseconds earlier. A long `over` is an average that says little.
nonisolated struct MachineState: Codable, Equatable, Sendable {
    var over: Double?
    /// Share of all cores that was busy, 0...1, and of the performance and efficiency cores apart.
    var cpu: Double?
    var fastCores: Double?
    var slowCores: Double?
    /// Cores Cotabby itself kept busy.
    var appCores: Double?
    var load: Double?
    /// Share of memory still free by the system's own reckoning, and its verdict.
    var memoryFree: Double?
    /// `normal`, `warning` or `critical`.
    var pressure: String?
    var compressedMB: Int?
    var wiredMB: Int?
    var swapMB: Int?
    var swapInMB: Double?
    var swapOutMB: Double?
    var pageInMB: Double?
    var gpu: Double?
    var gpuMB: Int?
    /// Cotabby's own memory.
    var appMB: Int?
    /// `nominal`, `fair`, `serious` or `critical`.
    var thermal: String?
    var lowPower: Bool?
    var onBattery: Bool?
    var charge: Double?
}

/// Which build on which Mac.
nonisolated struct InferenceLaunchLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "launch"
    let run: String
    let day: String
    let version: String
    let hardware: MachineHardware
}

nonisolated struct MachineHardware: Codable, Equatable, Sendable {
    var system: String?
    var mac: String?
    var chip: String?
    var fastCores: Int?
    var slowCores: Int?
    var gpuCores: Int?
    var memoryGB: Int?
}

/// A model that was loaded.
nonisolated struct InferenceModelLine: Codable, Equatable, Sendable {
    var scope = "inference"
    var event = "model"
    let run: String
    let at: Int
    let feature: InferenceFeature
    let model: String
    var kind: String?
    var megabytes: Int?
    var parameters: UInt64?
    var layers: Int?
    var contextSize: Int?
    var gpuLayers: Int?
    var threads: Int?

    init(run: String, at: Int, feature: InferenceFeature, model: String, facts: ModelFacts) {
        self.run = run
        self.at = at
        self.feature = feature
        self.model = model
        kind = facts.kind
        megabytes = facts.bytes.map { Int($0 >> 20) }
        parameters = facts.parameters
        layers = facts.layers
        contextSize = facts.contextSize
        gpuLayers = facts.gpuLayers
        threads = facts.threads
    }
}
