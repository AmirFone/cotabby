import AppKit
import Combine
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
    /// The last few answers that are not `latest`, newest last: those worked out ahead for the texts
    /// the current word may end in (`textsAhead`), and those `latest` took the place of. Backspace
    /// over the space that finished a word puts the caret back on that word, and its answer was worked
    /// out a moment ago.
    private var known: [LanguageModelScores] = []
    private static let answersKept = 8
    /// The texts asked for ahead and not answered yet, so each is asked once.
    private var aheadAsked: Set<LanguageModelContext.Key> = []
    /// What to get ready while the writer types the next letter, put together by `scores` and by
    /// `prepare(forTextBefore:shown:)` and sent as one job.
    private var preparation = Preparation()

    private struct Preparation {
        var refinement: (request: RefinementRequest, scores: LanguageModelScores)?
        var ahead: [LanguageModelContext.Key] = []
        var isToBeSent = false
    }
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

    /// What a word becomes when its space is typed, where that is known without asking the spelling
    /// engine: a fix from the table of certain ones, one this writer always makes, or the capital that
    /// starts a sentence. Nil for a word that stays as typed. Set by `CotabbyAppEnvironment`.
    ///
    /// Half the words whose next strip was late in two recorded days had just been fixed: the answer had
    /// been worked out for the word as typed.
    var wordAfterItsSpace: ((_ typed: String, _ textBefore: String) -> String?)?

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
        recentWriting?.onAdded = { [weak self] in self?.getReadyAgain() }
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
        request(emptyText)
    }

    /// The writer is back (a click, another field, another app) and may be about to type. A model that has
    /// rested is run once for nothing, so its first real answer does not pay for the rest: 50 to 150 ms
    /// after a minute or two, and up to a second once its memory was let go (`GPUMemoryRest`).
    func wake() {
        guard isAnswering, ModelWork.now() &- lastAskedAt >= Self.restWorthWakingFrom else { return }
        lastAskedAt = ModelWork.now()
        worker.request(.wake) { _ in .warmUp }
    }

    /// Wakes the model with the Mac or its screen: a writer who comes back to a caret that never moved clicks
    /// nowhere before typing. However long the rest was by `ModelWork.now`, whose clock stands still while the
    /// Mac sleeps.
    func wakeWithTheMac(_ center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        let events = [
            NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification
        ]
        macWakes = Publishers.MergeMany(events.map { center.publisher(for: $0) })
            // They come together. One run is enough, and it is not worth waiting for the last of them.
            .throttle(for: .seconds(5), scheduler: DispatchQueue.main, latest: false)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.lastAskedAt = 0
                    self?.wake()
                }
            }
    }

    private var macWakes: AnyCancellable?

    private static let restWorthWakingFrom: UInt64 = 20_000_000_000
    private var lastAskedAt: UInt64 = 0

    /// The caret has come to rest in `fieldText` and nothing has been typed there yet. Its answer is worked
    /// out now: the first word in another field or message has the most to read, up to 200 ms of it, and
    /// used to start with the first letter.
    func getReady(forTextBefore fieldText: String) {
        lastAsked = (fieldText, false)
        guard isAnswering, let key = modelContext(forTextBefore: fieldText)?.key, latest?.key != key else { return }
        readiedFor = key
        request(key)
    }

    private var readiedFor: LanguageModelContext.Key?
    /// The field's text the model was last asked about, and whether a strip was waiting for the answer.
    private var lastAsked: (fieldText: String, isForTheStrip: Bool)?

    /// A finished text joined what the model reads before the field: the answer in hand is for the page
    /// without it, so the one for the page as it is now is worked out before the next letter asks.
    ///
    /// A message joins a quarter of a second after it is sent, when the empty box has been read already.
    /// The first letter of the next message then paid for reading the one before, 70 to 200 ms. Of the 83
    /// such waits of two recorded days 35 can be placed in the text, 23 of them at a message's first word.
    private func getReadyAgain() {
        guard isAnswering, let lastAsked, let key = modelContext(forTextBefore: lastAsked.fieldText)?.key,
              latest?.key != key else { return }
        // A strip still waiting for the old page's answer would draw for that, ask again and wait once more.
        if lastAsked.isForTheStrip, latest?.key != awaited { awaited = key } else { readiedFor = key }
        request(key)
    }

    /// The word being typed is a slip and will be fixed at its Space: the answer for the text with the fix
    /// is worked out ahead like one for a word on the strip.
    func getReady(forTextAfterFix text: String) {
        guard latest != nil, let key = modelContext(forTextBefore: text)?.key else { return }
        preparation.ahead.append(key)
        preparation.isToBeSent = true
        sendPreparation()
    }

    /// The writer finished `word`, as typed. One that no list has, but that begins a word in the list, is
    /// remembered, so that the text after it is read ahead the next time its letters are typed.
    ///
    /// Such short forms (`qa`, `hr`) are not told from the beginning of a longer word, and the strip after
    /// one was late 86 times in 94 on two recorded days. Few are used once: reading ahead for those used
    /// before has 57 in 100 ready, for one more text at every twentieth word. Not single letters, which
    /// begin too many words.
    func noteFinished(_ word: String) {
        let word = word.lowercased()
        guard word.count > 1, latest?.lexicon.index(of: word) == nil else { return }
        shortForms.removeAll { $0 == word }
        shortForms.append(word)
        if shortForms.count > Self.shortFormsKept { shortForms.removeFirst() }
    }

    /// In memory only, the newest last.
    private var shortForms: [String] = []
    private static let shortFormsKept = 50

    /// The model's answer for the text before the caret, when it is the one already worked out.
    /// Otherwise nil, and the answer is requested: `onReady` fires when it is there. With letters
    /// typed, the exact numbers for the words those letters single out are requested too, once.
    func scores(forTextBefore fieldText: String) -> LanguageModelScores? {
        let text = textRead(forTextBefore: fieldText)
        lastAsked = (fieldText, true)
        guard let context = modelContext(forTextBefore: fieldText) else { return nil }
        guard let latest, latest.key == context.key else {
            awaited = context.key
            // The model still has to move its memory on to this text for the refinements, but the strip
            // does not wait for that when the answer got here first.
            request(context.key)
            guard let answer = known.last(where: { $0.key == context.key }) else { return nil }
            replaceLatest(with: answer)
            CotabbyLogger.suggestion.debug("Word language model: ready ahead in 0 ms")
            return answer
        }
        let prefix = context.prefix.lowercased()
        let refinement = RefinementRequest(key: context.key, prefix: prefix)
        if refinement != refinementAsked, refinement != refinementDeclined, !latest.piecesWorthRefining(prefix: prefix).isEmpty {
            refinementAsked = refinement
            preparation.refinement = (refinement, latest)
        }
        preparation.ahead = Self.lookAheadKey(textBefore: text, context: context, scores: latest, preface: myWords?.modelLine ?? "")
            .map { [$0] } ?? []
        // Whoever draws the strip says in a moment what is on it (`prepare`), which makes for better
        // guesses. Sent without that when nobody does.
        if !preparation.isToBeSent {
            preparation.isToBeSent = true
            DispatchQueue.main.async { [weak self] in self?.sendPreparation() }
        }
        return latest
    }

    /// The model's natural logarithm of how likely each of `words` is right after `fieldText`, nil for a word it
    /// does not know. Nil altogether unless the answer for that text is already here: nothing is asked of
    /// the model, whose next run belongs to the strip.
    func likelihoodsInHand(of words: [String], afterText fieldText: String) -> [Double?]? {
        guard let key = modelContext(forTextBefore: fieldText)?.key,
              let scores = latest?.key == key ? latest : known.last(where: { $0.key == key }) else { return nil }
        return words.map { word in
            let lowercased = word.lowercased()
            let own = scores.textWords(prefix: lowercased).first { $0.word == lowercased }?.logProbability
            return [scores.logProbability(of: lowercased), own].compactMap { $0 }.max().map(Double.init)
        }
    }

    /// The strip for `fieldText` shows `words`. Gets the answers ready for the texts the writer may be
    /// about to reach: the word as typed (or as its space will leave it), and the first word of the
    /// strip, which is what Tab types.
    ///
    /// The guess used to be the model's own best word, which the strip often puts second (the writer's
    /// habits and their slips count there and not here). Over two recorded days these two would have
    /// had the next strip ready for 81 words in 100, where the one guess had it for 62.
    func prepare(forTextBefore fieldText: String, shown words: [String]) {
        // Behind a mark there are no letters to finish, only the Space to come.
        if let mark = fieldText.last, Self.marksBeforeASpace.contains(mark), fieldText.dropLast().last?.isLetter == true {
            return getReady(forTextAfterFix: fieldText + " ")
        }
        guard preparation.isToBeSent else { return }
        let text = textRead(forTextBefore: fieldText)
        if let latest, let context = modelContext(forTextBefore: fieldText), context.key == latest.key, !context.prefix.isEmpty {
            preparation.ahead = Self.textsAhead(
                textBefore: text, typed: context.prefix, shown: words, scores: latest, preface: myWords?.modelLine ?? "",
                wordAfterItsSpace: wordAfterItsSpace,
                isOwnWord: { [shortForms, isWritersOwnWord] in shortForms.contains($0.lowercased()) || isWritersOwnWord?($0) == true }
            )
        }
        sendPreparation()
    }

    private static let marksBeforeASpace: Set<Character> = [".", ",", "?", "!", ":", ";"]

    /// Whether a word that is in no list is one the writer uses: their names and work terms. Nil asks nobody.
    var isWritersOwnWord: ((String) -> Bool)?

    /// The texts to read ahead for `typed` at the end of `text`, likeliest first.
    ///
    /// The word as typed counts when it can be finished: it is in the list, it is the writer's own
    /// (`isOwnWord`), or no word in the list begins with it, so nothing else will come of it. Such names were
    /// left out, and after a word that never stood on the strip the next one was late in one of three.
    static func textsAhead(
        textBefore text: String, typed: String, shown words: [String], scores: LanguageModelScores, preface: String = "",
        wordAfterItsSpace: ((_ typed: String, _ textBefore: String) -> String?)? = nil, isOwnWord: ((String) -> Bool)? = nil
    ) -> [LanguageModelContext.Key] {
        let before = Self.text(text, withoutLast: typed), lowercased = typed.lowercased()
        var endings: [String] = []
        if let becomes = wordAfterItsSpace?(typed, before) {
            endings.append(becomes)
        } else if scores.lexicon.index(of: lowercased) != nil || scores.lexicon.range(ofPrefix: lowercased).isEmpty
            || isOwnWord?(typed) == true {
            endings.append(typed)
        }
        if let first = words.first { endings.append(first) }
        var keys: [LanguageModelContext.Key] = []
        for ending in endings {
            guard let key = LanguageModelContext.make(textBefore: before + ending + " ", preface: preface)?.key else { continue }
            if !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    private func sendPreparation() {
        guard preparation.isToBeSent else { return }
        let refinement = preparation.refinement
        let keys = preparation.ahead.filter { key in !aheadAsked.contains(key) && !known.contains { $0.key == key } }
        preparation = Preparation()
        guard refinement != nil || !keys.isEmpty else { return }
        aheadAsked.formUnion(keys)
        lastAskedAt = ModelWork.now()
        worker.request(.preparation(refining: refinement.map { ($0.scores, $0.request.prefix) }, ahead: keys)) { [weak self] result in
            guard let self else { return .late }
            self.aheadAsked.subtract(keys)
            let refined = refinement.map { self.acceptRefinement(result.refined, for: $0.request) }
            let ahead = result.ahead.map { self.acceptAhead($0) }
            return ahead.contains(.drawn) ? .drawn : refined ?? ahead.first ?? .none
        }
    }

    /// The text the last look-ahead answer in hand is for, if any. Tests wait on this instead of a fixed
    /// time, which a busy machine would not keep to.
    var lookAheadText: String? { lastAhead?.text }
    private var lastAhead: LanguageModelContext.Key?

    /// Whether the answer for `text` is in hand.
    func isReady(forTextBefore fieldText: String) -> Bool {
        guard let key = modelContext(forTextBefore: fieldText)?.key else { return false }
        return latest?.key == key || known.contains { $0.key == key }
    }

    /// The text the model will be asked about next if the writer finishes the current word the
    /// likely way: the letters typed when they already spell a word (every word typed out in full
    /// passes through this just before its space), otherwise the model's best word that begins with
    /// them. Nil before any letter, or when neither gives a word.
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
        return LanguageModelContext.make(textBefore: Self.text(text, withoutLast: typed) + finished + " ", preface: preface)?.key
    }

    /// Cut from a copy: `dropLast(_:)` and an addition count every character of the field first, and
    /// this runs on the main thread for every key.
    private nonisolated static func text(_ text: String, withoutLast typed: String) -> String {
        var cut = text
        // As `dropLast` did, a cut longer than the text leaves nothing rather than trapping.
        cut.removeSubrange((cut.index(cut.endIndex, offsetBy: -typed.count, limitedBy: cut.startIndex) ?? cut.startIndex)...)
        return cut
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
        // The worker drops work for the word before that is still waiting when a new text is asked about,
        // so it will never report back.
        refinementAsked = nil
        refinementDeclined = nil
        preparation.refinement = nil
        preparation.ahead = []
        // The strip asks again for the same text while the answer is being worked out (when its
        // wait for the model runs out, and on every redraw). Each of those used to queue the
        // same pass once more behind the one running, and the writer's next key then waited
        // for a pass nobody needed: on a slow Mac that is the difference between the model's
        // order arriving inside the strip's wait and the words swapping after they are drawn.
        guard key != answerOnItsWay else { return }
        answerOnItsWay = key
        lastAskedAt = ModelWork.now()
        // One that never reported back must be askable again, or its text is never read ahead.
        aheadAsked = []
        worker.request(.answer(key)) { [weak self] in self?.accept($0.answer) ?? .late }
    }

    private func replaceLatest(with next: LanguageModelScores) {
        if let latest, latest.key != next.key { keep(latest) }
        known.removeAll { $0.key == next.key }
        latest = next
    }

    private func keep(_ scores: LanguageModelScores) {
        known.removeAll { $0.key == scores.key }
        known.append(scores)
        while known.count > Self.answersKept, let oldest = known.firstIndex(where: { $0.key != emptyText }) { known.remove(at: oldest) }
    }

    /// What the model is asked in an empty box. Its answer is the same every time and is never let go:
    /// the first word of a message was late in one of three on two recorded days, while the model worked
    /// out again what it had said for the message before.
    private var emptyText: LanguageModelContext.Key { LanguageModelContext.Key(text: myWords?.modelLine ?? "", isSpaced: false) }

    /// What became of an answer, for the inference profile (`InferencePassLine.fate`). It says how
    /// much of the model's work anybody read: a `late` answer cost a whole pass and was thrown away.
    enum Fate: String {
        case drawn, known, kept, late, warmUp, none
    }

    private func acceptAhead(_ scores: LanguageModelScores) -> Fate {
        lastAhead = scores.key
        guard latest?.key != scores.key else { return .kept }
        // The writer got there before the look-ahead finished: the strip is waiting for this.
        guard awaited == scores.key else {
            keep(scores)
            return .kept
        }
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
        guard scores.key == awaited else { return awaited == nil || scores.key == readiedFor ? .warmUp : .late }
        onReady?()
        return .drawn
    }

    enum Job {
        case answer(LanguageModelContext.Key)
        case preparation(refining: (scores: LanguageModelScores, prefix: String)?, ahead: [LanguageModelContext.Key])
        case wake
    }

    /// What a job brought: `answer` for the text asked about, the other two for a preparation.
    struct JobResult {
        var answer: LanguageModelScores?
        var refined: LanguageModelScores?
        var ahead: [LanguageModelScores] = []
        /// How often the model ran for it: none when the answer was in hand.
        var passes = 0
    }

    /// How a result gets back to the main thread, which says what it did with it.
    typealias Delivery = @MainActor (JobResult) -> Fate

    /// A request waiting for its turn: what it needs, who gets the answer, and when it was made.
    private struct Wanted {
        let job: Job
        let deliver: Delivery
        let at = ModelWork.now()
    }

    /// The queue side. It keeps at most one answer and one preparation waiting.
    ///
    /// Only the newest answer request is worth working on: by the time an older one could finish,
    /// the writer has typed on and nobody will read it. Nothing takes an answer's place (it is
    /// what the strip is waiting for), and a new answer request drops a waiting preparation, which
    /// belonged to the word before.
    ///
    /// The exact pass for the letters typed and the look-ahead to the next word used to be two jobs, one
    /// behind the other. On a Mac where a pass takes 28 ms the second waited out the first at half the
    /// letters. They go through the model together now, for little more than the time of one.
    private final class Worker: @unchecked Sendable {
        private let modelURL: URL?
        private let wordListURLs: [URL]
        private let queue = DispatchQueue(label: "com.cotabby.word-language-model", qos: .userInitiated)
        private let lock = NSLock()
        private var wantedAnswer: Wanted?
        private var wantedPreparation: Wanted?
        private var wantedWake: Wanted?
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
            let wanted = Wanted(job: job, deliver: deliver)
            switch job {
            case .answer:
                if wantedAnswer != nil { dropped["answer", default: 0] += 1 }
                if wantedPreparation != nil { dropped["preparation", default: 0] += 1 }
                (wantedAnswer, wantedPreparation) = (wanted, nil)
            case .preparation:
                if wantedPreparation != nil { dropped["preparation", default: 0] += 1 }
                wantedPreparation = wanted
            case .wake:
                wantedWake = wanted
            }
            let shouldStart = !isRunning
            if shouldStart { isRunning = true }
            lock.unlock()
            if shouldStart { queue.async { self.drain() } }
        }

        /// With `lock` held. The next request to work on; the queue stops running when there is none.
        private func nextWanted() -> Wanted? {
            for place in [\Worker.wantedAnswer, \Worker.wantedPreparation, \Worker.wantedWake] {
                guard let wanted = self[keyPath: place] else { continue }
                self[keyPath: place] = nil
                return wanted
            }
            return nil
        }

        private func drain() {
            while true {
                lock.lock()
                let next = nextWanted()
                if next == nil { isRunning = false }
                let dropped = self.dropped
                self.dropped = [:]
                lock.unlock()
                guard let next else { return }

                let started = DispatchTime.now().uptimeNanoseconds
                let (result, run) = work(on: next, dropped: dropped)
                let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                let took = String(format: "%.1f", milliseconds)
                CotabbyLogger.suggestion.debug("Word language model: \(Self.name(of: next.job)) in \(took) ms")
                DispatchQueue.main.async { [weak self] in
                    // Only when the model ran: an answer that was in hand took no pass, and counted as one
                    // it made the strip's wait for the next too short.
                    if result.passes > 0 { self?.onPassTimed?(Int(milliseconds)) }
                    // The hand-over is timed before the answer is used: drawing the strip is not waiting.
                    run?.answerArrived()
                    // On a line of its own: inside `run?.close(…)` it would not be delivered at all
                    // when nothing is being profiled.
                    let fate = next.deliver(result)
                    run?.close(fate: fate.rawValue)
                }
            }
        }

        private static func name(of job: Job) -> String {
            switch job {
            case .answer: return "answer"
            case let .preparation(refining, ahead):
                return ahead.isEmpty ? "refinement" : refining == nil ? "lookAhead" : "refineAndLookAhead"
            case .wake: return "wake"
            }
        }

        /// Runs the model for `wanted` and records it. The load, when this is the run that needs it, has
        /// happened by then and has a record of its own.
        private func work(on wanted: Wanted, dropped: [String: Int]) -> (result: JobResult, run: InferenceRun?) {
            // A Mac whose model is not loaded has nothing to wake.
            if case .wake = wanted.job, core == nil { return (JobResult(), nil) }
            guard let core = loadedCore() else { return (JobResult(), nil) }
            let run = profiler?.begin(
                .strip, Self.name(of: wanted.job), model: modelURL?.lastPathComponent ?? "", requestedAt: wanted.at
            )
            var result = JobResult()
            switch wanted.job {
            case .answer(let key):
                result.answer = core.scores(for: key)
            case let .preparation(refining, ahead):
                let prepared = core.prepare(refining: refining, ahead: ahead)
                (result.refined, result.ahead) = (prepared.refined, prepared.ahead)
            case .wake:
                core.wake()
            }
            let done = core.takeWork()
            // `nothing`: asked for something it could not give without running the model (a text that does not
            // go on from the one in memory). `known`: it had the answer, and only its memory moved on.
            let outcome = done.decodes > 0 ? "ok" : result.answer == nil ? "nothing" : "known"
            run?.finish(outcome, work: done, dropped: dropped)
            result.passes = done.decodes
            return (result, run)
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
