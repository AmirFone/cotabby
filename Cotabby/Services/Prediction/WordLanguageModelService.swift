import Foundation
import Logging

/// File overview:
/// Runs the word language model (see `Support/Prediction/WordLanguageModel.swift`): for the text
/// before the word being typed, how likely is each dictionary word to come next.
///
/// `WordLanguageModelCore` does the work; this service is what the app holds. It keeps the core on
/// its own queue, answers the main thread from the last finished result, and calls `onReady` when a
/// newer one arrives.
///
/// Why the app never waits for it: a pass takes several milliseconds and the word strip is shown
/// within one. So the strip is drawn at once from the n-gram table and redrawn when the model's
/// answer lands. In practice the model is asked when a word is finished (the space), and its answer
/// is there before the first letter of the next word.

/// The app's handle on the word language model. Owned by `CotabbyAppEnvironment` for the life of
/// the app; with no model file installed it answers nil forever and the strip runs on the n-gram
/// table alone, so no caller handles "missing model" as a case.
@MainActor
final class WordLanguageModelService {
    /// Called on the main thread when a requested answer is ready, so the strip can be redrawn.
    var onReady: (() -> Void)?
    /// Called on the main thread with how long one pass of the model took, in milliseconds. The
    /// opt-in training record keeps the slowest per word: on a Mac short of memory a pass that
    /// takes 12 ms elsewhere takes many times that, and nothing in a recorded day used to say so.
    var onPassTimed: ((Int) -> Void)?
    /// The last few passes' durations in milliseconds, newest last, for `typicalPassMilliseconds`.
    private var recentPasses: [Int] = []
    private static let passesRemembered = 9

    private let worker: Worker
    private var latest: LanguageModelScores?
    /// True from the model's first answer until it fails to give one. Before that (still loading,
    /// or no model at all) nobody should wait for it.
    private var isAnswering = false
    /// The answer worked out ahead for the text as it will be once the current word is finished
    /// (`lookAheadKey`), and the text it was last asked for, so each is asked once.
    private var ahead: LanguageModelScores?
    private var aheadAsked: LanguageModelContext.Key?
    /// The answer `latest` took the place of. Backspace over the space that finished a word
    /// puts the caret back on that word, and its answer was worked out a moment ago: without
    /// this it was asked for again, and the strip was held back for an answer already known.
    private var earlier: LanguageModelScores?
    /// The text whose answer the strip is waiting for; an answer worked out ahead for it is used
    /// the moment it lands.
    private var awaited: LanguageModelContext.Key?
    /// The exact pass that has been asked for and not answered yet: the text and the letters typed
    /// it is for. While it is out, the order in hand for those letters is about to change
    /// (`isAnswerPending`).
    private var refinementAsked: RefinementRequest?
    /// The last exact pass the model could not give (it had moved on, or cannot take a piece
    /// back out of its memory). Not asked for again: every draw of the strip would wait for it.
    private var refinementDeclined: RefinementRequest?

    private struct RefinementRequest: Equatable {
        let key: LanguageModelContext.Key
        let prefix: String
    }

    /// What the writer finished lately, read by the model before the field's own text; nil reads
    /// the field alone.
    private let recentWriting: RecentWriting?
    /// The writer's word list, named to the model before everything it reads (`MyWords`).
    private let myWords: MyWords?

    /// - Parameters:
    ///   - wordListURLs: see `WordLanguageModelCore.init`. Empty means no model.
    ///   - profiler: told of every run of the model; nil records nothing.
    init(
        modelURL: URL?, wordListURLs: [URL], recentWriting: RecentWriting? = nil, myWords: MyWords? = nil,
        loadCore: @escaping @Sendable (URL, [URL]) -> WordLanguageModelCore? = { WordLanguageModelCore(modelURL: $0, wordListURLs: $1) },
        retryLoadAfter: TimeInterval = 30, profiler: InferenceProfiler? = nil
    ) {
        worker = Worker(
            modelURL: modelURL, wordListURLs: wordListURLs, loadCore: loadCore, retryLoadAfter: retryLoadAfter, profiler: profiler
        )
        self.recentWriting = recentWriting
        self.myWords = myWords
        worker.onPassTimed = { [weak self] milliseconds in self?.notePass(milliseconds) }
    }

    private func notePass(_ milliseconds: Int) {
        recentPasses.append(milliseconds)
        if recentPasses.count > Self.passesRemembered { recentPasses.removeFirst() }
        onPassTimed?(milliseconds)
    }

    /// How long one pass of the model takes on this Mac at the moment: the middle of the last few,
    /// so the pass that loaded the model, or one that re-read a long text, does not count for
    /// more than itself. Nil until three have been timed.
    var typicalPassMilliseconds: Int? {
        guard recentPasses.count >= 3 else { return nil }
        return recentPasses.sorted()[recentPasses.count / 2]
    }

    /// The longest the strip should hold a draw for this model's answer (`LanguageModelWait`).
    var waitLimit: TimeInterval {
        LanguageModelWait.limit(typicalPassMilliseconds: typicalPassMilliseconds)
    }

    /// The text the model is asked about for a field holding `text` before the caret.
    func textRead(forTextBefore text: String) -> String {
        (recentWriting?.preamble(for: text) ?? "") + text
    }

    /// What the model reads, cut for it: the word list first, never cut (see `LanguageModelContext.make`).
    private func modelContext(forTextBefore text: String) -> LanguageModelContext? {
        LanguageModelContext.make(textBefore: textRead(forTextBefore: text), preface: myWords?.modelLine ?? "")
    }

    /// The word lists in the app bundle, in the order the model reads them.
    static func bundledWordListURLs(in bundle: Bundle = .main) -> [URL] {
        ["frequency_dictionary_en_82_765", "prediction_words_en"].compactMap {
            bundle.url(forResource: $0, withExtension: "txt")
        } + [TechnicalVocabulary.stripListURL(in: bundle)].compactMap { $0 }
    }

    /// A model the app can use for this, best first. All are files the app already installs for
    /// other features, so this feature downloads nothing of its own.
    struct Candidate: Equatable {
        let fileName: String
        /// Macs with less memory than this skip the model: it would crowd out the writer's apps.
        let minimumMemoryBytes: UInt64
    }

    /// Measured on the held-back long test documents (`Tools/prediction/README.md`): first
    /// suggestion right while a word is being typed / right verb form first, and the time of one
    /// pass alone on an M3 Max.
    /// - Gemma 4 E2B (3.8 GB): 83% / 94%, 11 ms.
    /// - Qwen 3.5 2B base (1.3 GB): 79% / 90%, 8 ms.
    /// - Qwen 3.5 0.8B base (0.6 GB): 76% / 89%, 6 ms.
    /// - the sentence model's own file (already loaded): 69% / 84%, 5 ms. Always there in a release.
    ///
    /// Larger models were measured and left out: up to twice Gemma 4 E2B's size they add a point
    /// or less, and a 12B model adds about three points for two and a half times the time per word.
    static let ghostTextCandidates = [
        Candidate(fileName: "gemma-4-E2B.i1-Q6_K.gguf", minimumMemoryBytes: 16 << 30),
        Candidate(fileName: "Qwen3.5-2B-Base.i1-Q4_K_M.gguf", minimumMemoryBytes: 12 << 30),
        Candidate(fileName: "Qwen3.5-0.8B-Base.i1-Q6_K.gguf", minimumMemoryBytes: 0)
    ]

    /// The first candidate that is installed and fits in memory, in the folder of the ghost-text
    /// models; nil when none is.
    nonisolated static func bestCandidate(
        among candidates: [Candidate] = ghostTextCandidates,
        memoryBytes: UInt64,
        isInstalled: (String) -> Bool
    ) -> Candidate? {
        candidates.first { memoryBytes >= $0.minimumMemoryBytes && isInstalled($0.fileName) }
    }

    /// The model file to use: the best installed ghost-text model, otherwise the sentence model's.
    static func defaultModelURL(bundle: Bundle = .main) -> URL? {
        let folder = BundledRuntimeLocator.userRuntimeDirectoryURL(bundle: bundle)
        let best = bestCandidate(memoryBytes: ProcessInfo.processInfo.physicalMemory) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        if let best { return folder.appendingPathComponent(best.fileName) }
        let sentenceModel = SentenceModelService.defaultModelURL(bundle: bundle)
        return FileManager.default.fileExists(atPath: sentenceModel.path) ? sentenceModel : nil
    }

    /// Loads the model ahead of the first word, so that word does not pay for the load.
    func warmUp() {
        request(LanguageModelContext.Key(text: myWords?.modelLine ?? "", isSpaced: false))
    }

    /// The model's answer for the text before the caret, when it is the one already worked out.
    /// Otherwise nil, and the answer is requested: `onReady` fires when it is there. With letters
    /// typed, the exact numbers for the words those letters single out are requested too, once.
    func scores(forTextBefore fieldText: String) -> LanguageModelScores? {
        let text = textRead(forTextBefore: fieldText)
        guard let context = modelContext(forTextBefore: fieldText) else { return nil }
        guard let latest, latest.key == context.key else {
            awaited = context.key
            // The model still reads the text itself (its memory has to move on to this word for
            // the refinements), but the strip does not wait for that when the look-ahead got here
            // first.
            request(context.key)
            guard let known = [ahead, earlier].compactMap({ $0 }).first(where: { $0.key == context.key }) else { return nil }
            replaceLatest(with: known)
            CotabbyLogger.suggestion.debug("Word language model: ready ahead in 0 ms")
            return known
        }
        let prefix = context.prefix.lowercased()
        let refinement = RefinementRequest(key: context.key, prefix: prefix)
        if refinement != refinementAsked, refinement != refinementDeclined, !latest.piecesWorthRefining(prefix: prefix).isEmpty {
            refinementAsked = refinement
            worker.request(.refinement(latest, prefix: prefix)) { [weak self] in
                self?.acceptRefinement($0, for: refinement) ?? .late
            }
        }
        if let next = Self.lookAheadKey(textBefore: text, context: context, scores: latest, preface: myWords?.modelLine ?? ""),
           next != aheadAsked {
            aheadAsked = next
            worker.request(.lookAhead(next)) { [weak self] in self?.acceptAhead($0) ?? .late }
        }
        return latest
    }

    /// The text the look-ahead answer in hand is for, if any. Tests wait on this instead of a fixed
    /// time, which a busy machine would not keep to.
    var lookAheadText: String? { ahead?.key.text }

    /// The text the model will be asked about next if the writer finishes the current word the
    /// likely way: the letters typed when they already spell a word (every word typed out in full
    /// passes through this just before its space), otherwise the first word of the strip, which
    /// is what a pick types. Nil before any letter, or when neither gives a word.
    nonisolated static func lookAheadKey(
        textBefore text: String, context: LanguageModelContext, scores: LanguageModelScores, preface: String = ""
    ) -> LanguageModelContext.Key? {
        let typed = context.prefix
        guard !typed.isEmpty else { return nil }
        let lowercased = typed.lowercased()
        let finished: String
        if scores.lexicon.index(of: lowercased) != nil {
            finished = typed
        } else if let best = scores.best(prefix: lowercased, limit: 1).first?.word {
            // A pick keeps the letters the writer typed and adds the rest of the word.
            finished = typed + best.dropFirst(lowercased.count)
        } else {
            return nil
        }
        // Appended to a copy: `dropLast(_:) + finished` counts every character of the field first,
        // and this runs on the main thread for every key.
        var next = text
        // As `dropLast` did, a cut longer than the text leaves nothing rather than trapping.
        next.removeSubrange((next.index(next.endIndex, offsetBy: -typed.count, limitedBy: next.startIndex) ?? next.startIndex)...)
        next += finished
        next += " "
        return LanguageModelContext.make(textBefore: next, preface: preface)?.key
    }

    /// True when the answer for this text's word has been asked for and is on its way: the strip
    /// holds its draw for a moment instead of showing the table's order and replacing it.
    ///
    /// Only the first answer for a word counts. The exact pass for the letters typed since is
    /// never waited for and never redraws a strip (`acceptRefinement`). 0.4.9 waited for it, on
    /// the strength of a Mac where a pass takes 11 ms. On a Mac where it takes 34 ms the strip
    /// came 40 ms later on every letter (median 52 ms after the key, from 12), and what the wait
    /// bought, measured on the test documents, was the first word right 69.0% of the time
    /// against 68.8% without it.
    func isAnswerPending(forTextBefore text: String) -> Bool {
        guard isAnswering, let context = modelContext(forTextBefore: text) else { return false }
        return latest?.key != context.key
    }

    /// The text whose answer was asked for last and has not come back.
    private var answerOnItsWay: LanguageModelContext.Key?

    private func request(_ key: LanguageModelContext.Key) {
        // The worker drops an exact pass that is still waiting when a new text is asked about, so
        // that pass will never report back.
        refinementAsked = nil
        refinementDeclined = nil
        // The strip asks again for the same text while the answer is being worked out (when its
        // wait for the model runs out, and on every redraw). Each of those used to queue the
        // same pass once more behind the one running, and the writer's next key then waited
        // for a pass nobody needed: on a slow Mac that is the difference between the model's
        // order arriving inside the strip's wait and the words swapping after they are drawn.
        guard key != answerOnItsWay else { return }
        answerOnItsWay = key
        // The worker also drops a look-ahead that is still waiting. One that never reported
        // back must be askable again, or the text it was for is never read ahead.
        if aheadAsked != ahead?.key { aheadAsked = nil }
        worker.request(.answer(key)) { [weak self] in self?.accept($0) ?? .late }
    }

    private func replaceLatest(with next: LanguageModelScores) {
        if let latest, latest.key != next.key { earlier = latest }
        latest = next
    }

    /// What became of an answer, for the inference profile (`InferencePassLine.fate`). It says how
    /// much of the model's work anybody read: a `late` answer cost a whole pass and was thrown away.
    enum Fate: String {
        case drawn, known, kept, late, warmUp, none
    }

    private func acceptAhead(_ scores: LanguageModelScores?) -> Fate {
        guard let scores else { return .none }
        ahead = scores
        // The writer got there before the look-ahead finished: the strip is waiting for this.
        guard awaited == scores.key, latest?.key != scores.key else { return .kept }
        replaceLatest(with: scores)
        onReady?()
        return .drawn
    }

    /// An exact pass came back. Its numbers replace the ones in hand and nobody is told: the
    /// strip on screen keeps the order it was drawn in, and the next key's strip is drawn from
    /// these. A strip that re-ordered itself a moment after it appeared is what this avoids; a
    /// recorded week had the first word change with no key in one word in six.
    private func acceptRefinement(_ scores: LanguageModelScores?, for request: RefinementRequest) -> Fate {
        if refinementAsked == request { refinementAsked = nil }
        guard let scores else {
            refinementDeclined = request
            return .none
        }
        // The writer has started another word since: these numbers are for a text nobody reads.
        guard latest?.key == scores.key else { return .late }
        latest = scores
        return .kept
    }

    private func accept(_ scores: LanguageModelScores?) -> Fate {
        isAnswering = scores != nil
        if scores == nil || scores?.key == answerOnItsWay { answerOnItsWay = nil }
        guard let scores else { return .none }
        // The same answer the strip already has (from the look-ahead, or kept from before a
        // Backspace): nothing new to draw. The one in hand may also carry exact numbers for
        // the letters typed (`acceptRefinement`), which this pass does not have; replacing it
        // drew the next strip in the rougher order.
        if let latest, latest.key == scores.key { return .known }
        replaceLatest(with: scores)
        // A pass that was already running when the writer typed on comes back for the word
        // before. Nobody is waiting for it, and telling the strip made it draw the strip it was
        // holding back in the table's order, then re-order it when the answer it was waiting for
        // landed a moment later: the first word changing with no key.
        guard scores.key == awaited else { return awaited == nil ? .warmUp : .late }
        onReady?()
        return .drawn
    }

    enum Job {
        case answer(LanguageModelContext.Key)
        case refinement(LanguageModelScores, prefix: String)
        case lookAhead(LanguageModelContext.Key)
    }

    /// How an answer gets back to the main thread, which says what it did with it.
    typealias Delivery = @MainActor (LanguageModelScores?) -> Fate

    /// A request waiting for its turn: what it needs, who gets the answer, and when it was made.
    private struct Wanted<Need> {
        let need: Need
        let deliver: Delivery
        let at = ModelWork.now()
    }

    /// The queue side. It keeps at most one answer, one refinement and one look-ahead waiting.
    ///
    /// Only the newest answer request is worth working on: by the time an older one could finish,
    /// the writer has typed on and nobody will read it. Nothing takes an answer's place (it is
    /// what the strip is waiting for), and a new answer request drops a waiting refinement and
    /// look-ahead, which belonged to the word before.
    ///
    /// The look-ahead runs before the refinement. It used to run last, as "a guess about the word
    /// after this one". But it is what puts the next word's strip up the moment the space is
    /// pressed, and when it has not finished by then the strip waits a whole pass or shows the
    /// table's order first. The refinement sharpens an order that is not redrawn before the next
    /// key anyway. On a Mac where a pass takes 35 ms there is not always time for both between
    /// two keys, and then the look-ahead is the one to have.
    private final class Worker: @unchecked Sendable {
        private let modelURL: URL?
        private let wordListURLs: [URL]
        private let queue = DispatchQueue(label: "com.cotabby.word-language-model", qos: .userInitiated)
        private let lock = NSLock()
        private var wantedAnswer: Wanted<LanguageModelContext.Key>?
        private var wantedRefinement: Wanted<Job>?
        private var wantedLookAhead: Wanted<LanguageModelContext.Key>?
        /// Requests a newer one took the place of, by kind, since the last run; for the profile.
        private var dropped: [String: Int] = [:]
        private let profiler: InferenceProfiler?
        private var isRunning = false
        /// Set and read on the main thread only (it is called there).
        var onPassTimed: ((Int) -> Void)?
        /// Touched only on `queue`.
        private var core: WordLanguageModelCore?
        private var didTryLoading = false
        private var failedLoadAt: UInt64 = 0
        private let loadCore: @Sendable (URL, [URL]) -> WordLanguageModelCore?
        private let retryLoadAfterNanoseconds: UInt64

        init(
            modelURL: URL?, wordListURLs: [URL],
            loadCore: @escaping @Sendable (URL, [URL]) -> WordLanguageModelCore?, retryLoadAfter: TimeInterval,
            profiler: InferenceProfiler?
        ) {
            self.profiler = profiler
            self.modelURL = modelURL
            self.wordListURLs = wordListURLs
            self.loadCore = loadCore
            retryLoadAfterNanoseconds = UInt64(retryLoadAfter * 1_000_000_000)
        }

        func request(_ job: Job, deliver: @escaping Delivery) {
            lock.lock()
            switch job {
            case .answer(let key):
                noteDropped(answer: wantedAnswer != nil, refinement: wantedRefinement != nil, lookAhead: wantedLookAhead != nil)
                wantedAnswer = Wanted(need: key, deliver: deliver)
                wantedRefinement = nil
                wantedLookAhead = nil
            case .refinement:
                noteDropped(refinement: wantedRefinement != nil)
                wantedRefinement = Wanted(need: job, deliver: deliver)
            case .lookAhead(let key):
                noteDropped(lookAhead: wantedLookAhead != nil)
                wantedLookAhead = Wanted(need: key, deliver: deliver)
            }
            let shouldStart = !isRunning
            if shouldStart { isRunning = true }
            lock.unlock()
            if shouldStart { queue.async { self.drain() } }
        }

        /// With `lock` held.
        private func noteDropped(answer: Bool = false, refinement: Bool = false, lookAhead: Bool = false) {
            if answer { dropped["answer", default: 0] += 1 }
            if refinement { dropped["refinement", default: 0] += 1 }
            if lookAhead { dropped["lookAhead", default: 0] += 1 }
        }

        /// Runs `work` on the model and records it. The load, when this is the run that needs it, has
        /// happened by then and has a record of its own.
        private func profiled(
            _ kind: String, askedAt: UInt64, dropped: [String: Int], _ work: (WordLanguageModelCore) -> LanguageModelScores?
        ) -> (scores: LanguageModelScores?, run: InferenceRun?) {
            guard let core = loadedCore() else { return (nil, nil) }
            let run = profiler?.begin(.strip, kind, model: modelURL?.lastPathComponent ?? "", requestedAt: askedAt)
            let scores = work(core)
            let done = core.takeWork()
            // Asked for something it could not give without running the model (a look-ahead that does
            // not continue the text, letters that single out no piece).
            run?.finish(scores == nil ? "nothing" : "ok", work: done, dropped: dropped)
            return (scores, run)
        }

        private func drain() {
            while true {
                lock.lock()
                let answer = wantedAnswer
                let lookAhead = answer == nil ? wantedLookAhead : nil
                let refinement = answer == nil && lookAhead == nil ? wantedRefinement : nil
                if answer != nil {
                    wantedAnswer = nil
                } else if lookAhead != nil {
                    wantedLookAhead = nil
                } else {
                    wantedRefinement = nil
                }
                if answer == nil, refinement == nil, lookAhead == nil { isRunning = false }
                let dropped = self.dropped
                self.dropped = [:]
                lock.unlock()

                let started = DispatchTime.now().uptimeNanoseconds
                let (scores, run): (LanguageModelScores?, InferenceRun?)
                let kind: String
                let deliver: Delivery
                if let answer {
                    (scores, run) = profiled("answer", askedAt: answer.at, dropped: dropped) { $0.scores(for: answer.need) }
                    (kind, deliver) = ("answer", answer.deliver)
                } else if let refinement, case .refinement(let earlier, let prefix) = refinement.need {
                    (scores, run) = profiled("refinement", askedAt: refinement.at, dropped: dropped) {
                        $0.refine(earlier, forPrefix: prefix)
                    }
                    (kind, deliver) = (scores == nil ? "nothing to refine" : "refinement", refinement.deliver)
                } else if let lookAhead {
                    (scores, run) = profiled("lookAhead", askedAt: lookAhead.at, dropped: dropped) { $0.lookAhead(to: lookAhead.need) }
                    (kind, deliver) = (scores == nil ? "no look-ahead" : "look-ahead", lookAhead.deliver)
                } else {
                    return
                }
                let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                CotabbyLogger.suggestion.debug("Word language model: \(kind) in \(String(format: "%.1f", milliseconds)) ms")
                DispatchQueue.main.async { [weak self] in
                    self?.onPassTimed?(Int(milliseconds))
                    // The hand-over is timed before the answer is used: drawing the strip is not waiting.
                    run?.answerArrived()
                    // On a line of its own: inside `run?.close(…)` it would not be delivered at all
                    // when nothing is being profiled.
                    let fate = deliver(scores)
                    run?.close(fate: fate.rawValue)
                }
            }
        }

        private func loadedCore() -> WordLanguageModelCore? {
            // A load that failed is tried again after a while: it fails when the Mac is short of
            // memory at launch, and that passes, where the strip would otherwise go without the
            // model until Cotabby was restarted.
            let mayRetry = didTryLoading && core == nil
                && DispatchTime.now().uptimeNanoseconds &- failedLoadAt >= retryLoadAfterNanoseconds
            if !didTryLoading || mayRetry {
                didTryLoading = true
                guard let modelURL, !wordListURLs.isEmpty else { return nil }
                let started = DispatchTime.now().uptimeNanoseconds
                let run = profiler?.begin(.strip, "load", model: modelURL.lastPathComponent)
                core = loadCore(modelURL, wordListURLs)
                run?.finish(core == nil ? "failed" : "ok", work: core?.takeWork() ?? ModelWork())
                run?.close()
                if let core { profiler?.noteModel(modelURL.lastPathComponent, for: .strip, facts: core.facts) }
                let milliseconds = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                if core == nil {
                    failedLoadAt = DispatchTime.now().uptimeNanoseconds
                    CotabbyLogger.runtime.error("Word language model: could not load \(modelURL.lastPathComponent)")
                } else {
                    CotabbyLogger.runtime.info("Word language model: loaded \(modelURL.lastPathComponent) in \(milliseconds) ms")
                }
            }
            return core
        }
    }
}
