import Foundation

/// File overview:
/// The working half of the word language model: the llama.cpp model, the lexicon built from it, and
/// the one operation "how likely is each dictionary word after this text". Synchronous and not
/// thread-safe; `WordLanguageModelService` keeps it on a queue for the app, and the command-line
/// harness (`cotabby-spell --typing ... --lm`) calls it directly, which is why it is its own file
/// with no dependency on the app's services.
///
/// The model's memory of the text is kept between calls. Typing a word adds a piece or two to what
/// it has already read, so each call costs one short pass, not a re-read.

nonisolated final class WordLanguageModelCore {
    let lexicon: LanguageModelLexicon
    private let model: LlamaTokenModel
    /// The pieces in the model's memory, to find how much of a new text it has already read.
    private var memory: [Int32] = []
    /// The context those pieces are, when the memory holds exactly one; `refine` needs it there.
    private var memoryKey: LanguageModelContext.Key?
    /// 1 for every piece that cannot continue a word (it starts with a space, punctuation, a line
    /// break, or is a control piece), 0 for the rest. The probability that a word ends is the
    /// summed probability of these.
    private let endsWord: [Float]
    private var scratch: [Float]
    /// Whether the model can take pieces back out of its memory, which the exact pass and the
    /// look-ahead need (they read a piece or a word and then put the memory back). Some models keep
    /// a running state that cannot be wound back (Qwen 3.5). Asked once when the model loads, with
    /// two throwaway pieces, so the answer does not cost a real text its place in the memory; set
    /// false later too if the model ever refuses.
    private(set) var canRollBack: Bool
    /// The last few answers built, newest last. A text looked ahead to (or left by Backspace) is
    /// read again to move the memory on to it, and its answer need not be built again.
    private var recentAnswers: [LanguageModelScores] = []
    private static let answersRemembered = 8
    /// Texts read ahead that the model still holds beside the one in its memory, oldest first
    /// (`LlamaTokenModel.Branch.kept`). When the writer gets to one, the memory goes on to it with no
    /// pass at all. They hang on the text in memory and are let go before it changes.
    private var ahead: [Ahead] = []

    private struct Ahead {
        let key: LanguageModelContext.Key
        let pieces: [Int32]
        let place: Int
    }
    /// Whether the model reads several next pieces in one pass, each on a branch of the text
    /// (`LlamaTokenModel.scoresAfterEach`). Asked once at load, like `canRollBack`.
    let canBranch: Bool

    /// Nil when the model file cannot be loaded or no word list can be read.
    ///
    /// - Parameter wordListURLs: files of one "word count" pair per line. The first is the file the
    ///   spelling dictionary is built from; `prediction_words_en.txt` follows it with the everyday
    ///   words that dictionary lacks (`neighbor`, `favorite`, `you've`, `dataset`), because the
    ///   model can only put a word first that is in its list. A word listed twice takes the larger
    ///   count: the dictionary carries every contraction at one placeholder count (`that's` and
    ///   `don't` at 300,000), and the second file lists them again with their real ones.
    /// - Parameter readsPiecesInOnePass: false makes the exact pass read its pieces one at a time,
    ///   as a model that cannot branch does; the harness and the tests use it to compare the two.
    init?(modelURL: URL, wordListURLs: [URL], readsPiecesInOnePass: Bool = true) {
        guard let model = LlamaTokenModel(url: modelURL) else { return nil }
        let entries = Self.entries(in: wordListURLs)
        guard !entries.isEmpty else { return nil }
        self.model = model
        let start = model.startToken
        let couldRead = model.appendForNextPieceScores([start, start]) { _, _ in true } ?? false
        canRollBack = couldRead && model.rollBack(last: 1)
        canBranch = couldRead && readsPiecesInOnePass && model.scoresAfterEach(of: [start, start]) { _, _, _ in }
        model.reset()
        lexicon = LanguageModelLexicon(entries: entries) { model.tokens(for: $0, parsingSpecial: false) }
        endsWord = (0..<model.vocabularyCount).map { piece in
            guard let first = model.bytes(for: Int32(piece)).first else { return 1 }
            let isLetter = (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A)
            // A byte of 0x80 or more starts a non-ASCII letter far more often than anything else.
            return isLetter || first == 0x27 || first >= 0x80 ? 0 : 1
        }
        scratch = [Float](repeating: 0, count: model.vocabularyCount)
    }

    /// For the inference profile: what the model did since this was last asked, and what it is.
    func takeWork() -> ModelWork { model.takeWork() }
    var facts: ModelFacts { model.facts }

    /// The words of every list that can be read, each once, in the order first seen, with the
    /// largest count any list gives it.
    static func entries(in wordListURLs: [URL]) -> [(word: String, count: Double)] {
        var entries: [(word: String, count: Double)] = []
        var position: [String: Int] = [:]
        for url in wordListURLs {
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in contents.split(separator: "\n") {
                let fields = line.split(separator: " ")
                guard fields.count >= 2, let count = Double(fields[1]) else { continue }
                let word = String(fields[0])
                if let index = position[word] {
                    entries[index].count = max(entries[index].count, count)
                } else {
                    position[word] = entries.count
                    entries.append((word, count))
                }
            }
        }
        return entries
    }

    /// How likely each dictionary word is to follow `key.text`, or nil when the model could not run.
    func scores(for key: LanguageModelContext.Key) -> LanguageModelScores? {
        // Every text opens with the model's start piece, so an empty text still has something to
        // predict from.
        var pieces = [model.startToken] + model.tokens(for: key.text, parsingSpecial: false)
        // A text longer than the memory keeps its end; the start piece stays first.
        let limit = Int(LlamaTokenModel.contextSize) - 8
        if pieces.count > limit {
            pieces = [pieces[0]] + pieces.suffix(limit - 1)
        }
        if let known = moveMemory(to: pieces, for: key) { return known }
        letGoOfTextsAhead()
        var shared = 0
        while shared < min(memory.count, pieces.count), memory[shared] == pieces[shared] { shared += 1 }
        // The last piece is always run again: its prediction is the answer, and llama.cpp only
        // keeps the prediction of the most recent pass.
        var kept = min(shared, pieces.count - 1)
        // A model that cannot wind its memory back has emptied it instead; read the text afresh.
        if !model.rollBack(last: memory.count - kept) { kept = 0 }
        (model.work.text, model.work.reused) = (pieces.count, kept)
        let result = model.appendForNextPieceScores(Array(pieces[kept...])) { scores, normalizer in
            answer(for: key, scores: scores, normalizer: normalizer)
        }
        guard let result else {
            forgetEverything()
            return nil
        }
        memory = pieces
        memoryKey = key
        return result
    }

    /// Runs the model once for nothing, so the GPU has its weights at hand and its clock up when the
    /// next answer is asked for. What it has read stays.
    func wake() {
        if memory.isEmpty {
            _ = model.appendForNextPieceScores([model.startToken]) { _, _ in }
            model.reset()
        } else if canBranch {
            _ = model.scoresAfterEach(of: [model.startToken]) { _, _, _ in }
        }
    }

    /// The answer for `key` when it has been worked out and the model's memory can be put on its text
    /// without reading anything: a text read ahead, or one the writer has deleted back to.
    ///
    /// Two recorded days had 3,600 passes that did nothing but this. Their answer was on the strip
    /// already, and the next letter's work waited 29 ms behind each of them.
    private func moveMemory(to pieces: [Int32], for key: LanguageModelContext.Key) -> LanguageModelScores? {
        guard canRollBack, let known = recentAnswers.last(where: { $0.key == key }) else { return nil }
        if let next = ahead.first(where: { $0.key == key }), memory + next.pieces == pieces {
            model.goOn(toKept: next.place, adding: next.pieces.count)
            letGoOfTextsAhead()
        } else if !pieces.isEmpty, pieces.count <= memory.count, memory.starts(with: pieces) {
            letGoOfTextsAhead()
            guard model.rollBack(last: memory.count - pieces.count) else {
                forgetEverything()
                return nil
            }
        } else {
            return nil
        }
        (model.work.text, model.work.reused) = (pieces.count, pieces.count)
        memory = pieces
        memoryKey = key
        return known
    }

    private func letGoOfTextsAhead() {
        ahead.forEach { model.dropKept($0.place) }
        ahead = []
    }

    /// One pass's scores turned into an answer: every dictionary word, and the writer's own words
    /// found in the text. An answer depends on the key alone, so one already built for it is
    /// given again.
    private func answer(
        for key: LanguageModelContext.Key, scores: UnsafeBufferPointer<Float>, normalizer: Float
    ) -> LanguageModelScores {
        if let built = recentAnswers.first(where: { $0.key == key }) { return built }
        let built = LanguageModelScores(
            key: key,
            lexicon: lexicon,
            probabilities: lexicon.probabilities(scores: scores, normalizer: normalizer, isSpaced: key.isSpaced),
            textWords: textWords(for: key, scores: scores, normalizer: normalizer)
        )
        recentAnswers.append(built)
        if recentAnswers.count > Self.answersRemembered { recentAnswers.removeFirst() }
        return built
    }

    /// The writer's own words in the text (`TextVocabulary`) with the model's estimate for each.
    ///
    /// The estimate is the probability of the word's first piece, halved when the word has more
    /// pieces: the model has read this word in this very text and will most likely finish it the
    /// same way, and `refine` replaces the guess with the model's own number once the typed letters
    /// make the word a candidate. A word written in lowercase is also read capitalized, as it would
    /// stand at a sentence start.
    private func textWords(
        for key: LanguageModelContext.Key, scores: UnsafeBufferPointer<Float>, normalizer: Float
    ) -> [LanguageModelScores.TextWord] {
        let lead = key.isSpaced ? " " : ""
        func estimate(_ pieces: [Int32]) -> (first: Float, word: Float) {
            guard let first = pieces.first, Int(first) < scores.count else { return (-.infinity, -.infinity) }
            let logProbability = scores[Int(first)] - normalizer
            return (logProbability, logProbability + (pieces.count > 1 ? Self.unreadPiecesLogProbability : 0))
        }
        let listed = MyWords.listedWords(inTextRead: key.text)
        return TextVocabulary.read(key.text, isKnown: { lexicon.index(of: $0) != nil }, listed: listed).map { word in
            guard word.isNew else { return .init(display: word.display, lowercased: word.lowercased) }
            let pieces = self.pieces(ofWord: lead + word.display)
            let written = estimate(pieces)
            var logProbability = written.word
            let capitalized = LanguageModelLexicon.capitalized(word.display)
            if capitalized != word.display {
                let other = estimate(self.pieces(ofWord: lead + capitalized)).word
                let high = max(logProbability, other)
                if high > -.infinity { logProbability = high + log1p(exp(min(logProbability, other) - high)) }
            }
            return .init(
                display: word.display, lowercased: word.lowercased, logProbability: logProbability,
                pieces: pieces, firstPieceLogProbability: written.first
            )
        }
    }

    /// The writer's own words are cut into pieces for every answer, and they are the same few words all day.
    private func pieces(ofWord word: String) -> [Int32] {
        if let known = piecesOfWords[word] { return known }
        let pieces = model.tokens(for: word, parsingSpecial: false)
        if piecesOfWords.count >= Self.wordsRemembered { piecesOfWords.removeAll(keepingCapacity: true) }
        piecesOfWords[word] = pieces
        return pieces
    }

    private var piecesOfWords: [String: [Int32]] = [:]
    private static let wordsRemembered = 1_000

    /// log of what the pieces after the first are taken to be worth before an exact pass.
    private static let unreadPiecesLogProbability = Float(log(0.5))

    /// What can be got ready between two keys: exact numbers for the words that matter now that some
    /// letters have been typed, and the answers for texts the writer may be about to reach.
    struct Preparation {
        var refined: LanguageModelScores?
        var ahead: [LanguageModelScores] = []
    }

    /// The answer for a text the writer has not reached yet: the current text plus the word they
    /// are about to finish. Worked out while they type that word's last letters, so the next
    /// word's list is there the moment the space is pressed instead of one pass later. Nil
    /// when `key` does not continue the text in memory, or the model cannot take pieces back out.
    func lookAhead(to key: LanguageModelContext.Key) -> LanguageModelScores? {
        prepare(refining: nil, ahead: [key]).ahead.first
    }

    /// `scores` with the model's exact numbers for the words that matter now that `prefix` has
    /// been typed (see `LanguageModelLexicon`), or nil when there is nothing to gain or the model
    /// has moved on to another text.
    func refine(_ scores: LanguageModelScores, forPrefix prefix: String, among candidates: Int = 8) -> LanguageModelScores? {
        prepare(refining: (scores, prefix), ahead: [], among: candidates).refined
    }

    /// Both of the above in one pass, which costs little more than either (`LlamaTokenModel.scoresAfterEach`).
    /// The model's memory is left on the text it is on. A model that cannot branch reads the pieces
    /// one at a time instead: each is added to the text, read, and taken out of the memory again.
    func prepare(
        refining wanted: (scores: LanguageModelScores, prefix: String)?, ahead keys: [LanguageModelContext.Key], among candidates: Int = 8
    ) -> Preparation {
        var refinement: Refinement?
        if let wanted, canBranch || canRollBack, memoryKey == wanted.scores.key {
            let pieces = wanted.scores.piecesWorthRefining(
                prefix: wanted.prefix, among: candidates, limit: canBranch ? LlamaTokenModel.branchCapacity : 3
            )
            if !pieces.isEmpty { refinement = Refinement(of: wanted.scores, pieces: pieces) }
        }
        let texts = continuations(for: keys)
        guard refinement != nil || !texts.isEmpty else { return Preparation() }
        guard canBranch else { return prepareOneAtATime(refinement, texts) }

        let refining = refinement?.pieces ?? []
        var built = [LanguageModelScores?](repeating: nil, count: texts.count)
        makeRoomAhead(for: texts.count)
        let free = (0..<LlamaTokenModel.keptBranches).filter { place in !ahead.contains { $0.place == place } }
        let branches = refining.map { LlamaTokenModel.Branch(pieces: [$0]) }
            + zip(texts, free).map { LlamaTokenModel.Branch(pieces: $0.pieces, kept: $1) }
        if let first = texts.first { (model.work.text, model.work.reused) = (memory.count + first.pieces.count, memory.count) }
        let ran = model.scoresAfterEach(of: branches) { index, scores, normalizer in
            if index < refining.count {
                take(refining[index], scores, normalizer, into: &refinement)
            } else {
                built[index - refining.count] = answer(for: texts[index - refining.count].key, scores: scores, normalizer: normalizer)
            }
        }
        guard ran else {
            forgetEverything()
            return Preparation()
        }
        ahead += zip(texts, free).map { Ahead(key: $0.key, pieces: $0.pieces, place: $1) }
        return Preparation(refined: refinement.map(finished), ahead: built.compactMap { $0 })
    }

    /// An exact pass being put together.
    private struct Refinement {
        let earlier: LanguageModelScores
        let pieces: [Int32]
        var probabilities: LanguageModelLexicon.Probabilities
        var textWords: [LanguageModelScores.TextWord]
        var refined: Set<Int32>

        init(of scores: LanguageModelScores, pieces: [Int32]) {
            earlier = scores
            self.pieces = pieces
            (probabilities, textWords, refined) = (scores.probabilities, scores.textWords, scores.refinedPieces)
        }

        /// In here, so the numbers are changed where they stand and not in a copy.
        mutating func refine(with lexicon: LanguageModelLexicon, piece: Int32, after: LanguageModelLexicon.PieceContinuation) {
            lexicon.refine(&probabilities, piece: piece, isSpaced: earlier.key.isSpaced, after: after)
            refined.insert(piece)
        }
    }

    private func finished(_ refinement: Refinement) -> LanguageModelScores {
        LanguageModelScores(
            key: refinement.earlier.key, lexicon: lexicon, probabilities: refinement.probabilities,
            refinedPieces: refinement.refined, textWords: refinement.textWords
        )
    }

    private func take(
        _ piece: Int32, _ continuation: UnsafeBufferPointer<Float>, _ normalizer: Float, into refinement: inout Refinement?
    ) {
        guard refinement != nil else { return }
        let logEnd = logEndProbability(continuation, normalizer: normalizer)
        // The writer's own words starting with this piece get the model's number too.
        for index in refinement?.textWords.indices ?? 0..<0 {
            guard let word = refinement?.textWords[index], word.pieces.first == piece, word.logProbability != nil else { continue }
            if word.pieces.count == 1 {
                refinement?.textWords[index].logProbability = word.firstPieceLogProbability + logEnd
            } else if Int(word.pieces[1]) < continuation.count {
                refinement?.textWords[index].logProbability = word.firstPieceLogProbability
                    + continuation[Int(word.pieces[1])] - normalizer
                    + (word.pieces.count > 2 ? Self.unreadPiecesLogProbability : 0)
            }
        }
        refinement?.refine(with: lexicon, piece: piece, after: .init(scores: continuation, normalizer: normalizer, logEnd: logEnd))
    }

    /// The texts of `keys` that go on from the one in memory and are not read yet, with the pieces each adds.
    private func continuations(for keys: [LanguageModelContext.Key]) -> [(key: LanguageModelContext.Key, pieces: [Int32])] {
        guard canRollBack, memoryKey != nil else { return [] }
        var texts: [(key: LanguageModelContext.Key, pieces: [Int32])] = []
        for key in keys.prefix(LlamaTokenModel.keptBranches)
        where key != memoryKey && !ahead.contains(where: { $0.key == key }) && !texts.contains(where: { $0.key == key }) {
            let pieces = [model.startToken] + model.tokens(for: key.text, parsingSpecial: false)
            guard pieces.count > memory.count, pieces.count < Int(LlamaTokenModel.contextSize) - 128,
                  pieces.starts(with: memory) else { continue }
            texts.append((key, Array(pieces[memory.count...])))
        }
        return texts
    }

    private func makeRoomAhead(for count: Int) {
        while ahead.count + count > LlamaTokenModel.keptBranches, !ahead.isEmpty { model.dropKept(ahead.removeFirst().place) }
    }

    private func prepareOneAtATime(
        _ wanted: Refinement?, _ texts: [(key: LanguageModelContext.Key, pieces: [Int32])]
    ) -> Preparation {
        var refinement = wanted, preparation = Preparation()
        /// Reads `pieces` and takes them out of the memory again. A model that cannot do that has lost its
        /// memory of the text (the next answer re-reads it) and is not asked again.
        func read(_ pieces: [Int32], _ use: (UnsafeBufferPointer<Float>, Float) -> Void) -> Bool {
            guard model.appendForNextPieceScores(pieces, use) != nil else {
                forgetEverything()
                return false
            }
            guard model.rollBack(last: pieces.count) else {
                canRollBack = false
                forgetEverything()
                return false
            }
            return true
        }
        for text in texts {
            (model.work.text, model.work.reused) = (memory.count + text.pieces.count, memory.count)
            var built: LanguageModelScores?
            guard read(text.pieces, { built = answer(for: text.key, scores: $0, normalizer: $1) }) else { return preparation }
            if let built { preparation.ahead.append(built) }
        }
        for piece in refinement?.pieces ?? [] {
            guard read([piece], { take(piece, $0, $1, into: &refinement) }) else { return preparation }
        }
        preparation.refined = refinement.map(finished)
        return preparation
    }

    /// log of the summed probability of the pieces that end a word.
    private func logEndProbability(_ scores: UnsafeBufferPointer<Float>, normalizer: Float) -> Float {
        var total: Float = 0
        for piece in 0..<min(scores.count, endsWord.count) where endsWord[piece] > 0 {
            scratch[piece] = scores[piece] - normalizer
            // Pieces far below one in a million cannot move the sum; skipping them skips most of
            // the 150,000 exponentials.
            if scratch[piece] > -16 { total += exp(scratch[piece]) }
        }
        return log(max(total, 1e-9))
    }

    private func forgetEverything() {
        ahead = []
        model.reset()
        memory = []
        memoryKey = nil
    }
}
