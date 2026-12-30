import Foundation

/// File overview:
/// How long the models' memory stays ready for the GPU after their last run.
///
/// llama.cpp keeps a model's weights wired (held in memory, mapped for the GPU) for three minutes after
/// a run and then lets go of them. The next run has to wire three gigabytes again first, and what the Mac
/// has put away in the meantime comes back from the compressor or the disk. Two recorded days on a
/// 32 GB laptop show the step exactly there: rests of up to 180 seconds cost the first run after them
/// some 30 ms, longer ones 230 ms to 1.2 s, and three minutes is an ordinary pause between two messages.
///
/// Its own file because both llama.cpp users in the app (`LlamaTokenModel`, `LlamaRuntimeCore`) have to
/// ask for this before the first of them starts the engine.
nonisolated enum GPUMemoryRest {
    /// Long enough for the pauses of a working day, short enough that the memory is the other apps' again
    /// over lunch. What comes back later than this is met by `WordLanguageModelService.wake`.
    private static let seconds = 900

    /// Has to run before llama.cpp first touches the GPU, which reads the setting once. A value set from
    /// outside is left alone, for measuring.
    static func lengthen() { _ = isSet }

    private static let isSet = setenv("GGML_METAL_RESIDENCY_KEEP_ALIVE_S", String(seconds), 0) == 0
}
