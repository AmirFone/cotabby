import XCTest
@testable import Cotabby

/// How long the word language model's own work takes, on the bundled word lists and a long field.
/// These print one `SPEED` line each and never fail on time.
@MainActor
final class LanguageModelSpeedTests: XCTestCase {
    private static let preface = "My words: canonical, rhythm.\n"

    /// A 6,000-character field of ordinary prose with the caret in the middle of a word.
    private static let field: String = {
        let sentence = "We moved the ingestion job to the new cluster and the latency went down a lot this week. "
        return String(String(repeating: sentence, count: 80).prefix(5_984)) + " and then we wal"
    }()

    /// The bundled words, each cut into "pieces" of its first four letters and the rest, so that
    /// words share first pieces about as often as they do in a real model's vocabulary.
    private static let lexicon: (lexicon: LanguageModelLexicon, scores: [Float]) = {
        let entries = WordLanguageModelCore.entries(in: WordLanguageModelService.bundledWordListURLs())
        var ids: [String: Int32] = [:]
        func id(_ text: String) -> Int32 {
            if let known = ids[text] { return known }
            ids[text] = Int32(ids.count)
            return Int32(ids.count - 1)
        }
        let lexicon = LanguageModelLexicon(entries: entries) { text in
            text.count <= 4 ? [id(text)] : [id(String(text.prefix(4))), id(String(text.dropFirst(4)))]
        }
        return (lexicon, (0..<ids.count).map { -Float($0 % 997) / 50 })
    }()

    private func report(_ name: String, total: Duration, calls: Int) {
        let components = total.components
        let milliseconds = Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
        print("SPEED \(name): \(String(format: "%.5f", milliseconds / Double(calls))) ms")
    }

    private func measureSpeed(_ name: String, calls: Int, _ body: () -> Void) {
        body()
        let total = ContinuousClock().measure { for _ in 0..<calls { body() } }
        report(name, total: total, calls: calls)
    }

    private func wordScores(isSpaced: Bool = true) -> LanguageModelScores {
        let (lexicon, raw) = Self.lexicon
        let probabilities = raw.withUnsafeBufferPointer { lexicon.probabilities(scores: $0, normalizer: 1, isSpaced: isSpaced) }
        return LanguageModelScores(key: .init(text: "x", isSpaced: isSpaced), lexicon: lexicon, probabilities: probabilities)
    }

    func test_speed_wordProbabilities() {
        let (lexicon, raw) = Self.lexicon
        var total: Float = 0
        measureSpeed("probabilities of every word", calls: 20) {
            raw.withUnsafeBufferPointer { total += lexicon.probabilities(scores: $0, normalizer: 1, isSpaced: true).lower[0] }
        }
        XCTAssertNotEqual(total, 0)
    }

    func test_speed_exactPassOverEightPieces() {
        let answer = wordScores()
        let raw = Self.lexicon.scores
        let pieces = answer.piecesWorthRefining(prefix: "s", among: 8, limit: 8)
        XCTAssertGreaterThan(pieces.count, 4)
        var total: Float = 0
        measureSpeed("exact pass, \(pieces.count) pieces", calls: 50) {
            var probabilities = answer.probabilities
            raw.withUnsafeBufferPointer { scores in
                for piece in pieces {
                    answer.lexicon.refine(
                        &probabilities, piece: piece, isSpaced: true, after: .init(scores: scores, normalizer: 1, logEnd: -1)
                    )
                }
            }
            total += probabilities.combined[0]
        }
        XCTAssertNotEqual(total, 0)
    }

    func test_speed_rangeOfPrefix() {
        let lexicon = Self.lexicon.lexicon
        let prefixes = ["s", "wa", "rec", "canon", "straigh", "zzz"]
        var total = 0
        measureSpeed("range of six prefixes", calls: 2_000) {
            for prefix in prefixes { total += lexicon.range(ofPrefix: prefix).count }
        }
        XCTAssertGreaterThan(total, 0)
    }

    func test_speed_lookAheadKey() throws {
        let scores = wordScores()
        let field = Self.field
        let context = try XCTUnwrap(LanguageModelContext.make(textBefore: field, preface: Self.preface))
        var total = 0
        measureSpeed("look-ahead key, 6,000 characters", calls: 500) {
            let key = WordLanguageModelService.lookAheadKey(
                textBefore: field, context: context, scores: scores, preface: Self.preface
            )
            total += key?.text.utf8.count ?? 0
        }
        XCTAssertGreaterThan(total, 0)
    }

    func test_speed_modelContext() {
        let field = Self.field
        var total = 0
        measureSpeed("one model context, 6,000 characters", calls: 1_000) {
            total += LanguageModelContext.make(textBefore: field, preface: Self.preface)?.prefix.count ?? 0
        }
        XCTAssertGreaterThan(total, 0)
    }

    /// What the service does on the main thread for one key in the middle of a word.
    func test_speed_serviceKeyMidWord() throws {
        let folder = try temporaryFolder()
        let model = folder.appendingPathComponent("tiny.gguf")
        try TinyModelFile.write(to: model)
        let suiteName = "cotabby.test.speed.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let myWords = MyWords(defaults: defaults)
        myWords.add("canonical")
        let service = WordLanguageModelService(
            modelURL: model, wordListURLs: WordLanguageModelService.bundledWordListURLs(), myWords: myWords
        )
        let field = Self.field
        let deadline = Date().addingTimeInterval(120)
        while service.scores(forTextBefore: field) == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertNotNil(service.scores(forTextBefore: field))
        // A new text for every call, as typing is: the word's first letter, two, then three.
        let keys = [String(field.dropLast(2)), String(field.dropLast()), field]
        var next = 0
        var total = 0
        measureSpeed("service, one key mid-word, 6,000 characters", calls: 3_000) {
            let typed = keys[next % keys.count]
            next += 1
            total += service.scores(forTextBefore: typed)?.textWords.count ?? 0
            total += service.isAnswerPending(forTextBefore: typed) ? 1 : 0
        }
        XCTAssertGreaterThanOrEqual(total, 0)
    }

    /// The answer pass for a text the model has just looked ahead to: what runs when a word typed
    /// out in full gets its space.
    func test_speed_answerAfterLookAhead() throws {
        let folder = try temporaryFolder()
        let model = folder.appendingPathComponent("tiny.gguf")
        try TinyModelFile.write(to: model)
        let core = try XCTUnwrap(WordLanguageModelCore(modelURL: model, wordListURLs: WordLanguageModelService.bundledWordListURLs()))
        let openings = ["She said that", "We moved the", "They will not", "I would like", "After the long", "Please send the"]
        let clock = ContinuousClock()
        var total = Duration.zero
        let calls = 18
        for call in 0..<calls {
            let opening = openings[call % openings.count]
            XCTAssertNotNil(core.scores(for: .init(text: opening, isSpaced: true)))
            let finished = LanguageModelContext.Key(text: opening + " canonical", isSpaced: true)
            XCTAssertNotNil(core.lookAhead(to: finished))
            // Asserted outside the clock: XCTest takes tens of milliseconds over an answer's arrays.
            var answer: LanguageModelScores?
            total += clock.measure { answer = core.scores(for: finished) }
            XCTAssertEqual(answer?.key, finished)
        }
        report("answer pass after its look-ahead", total: total, calls: calls)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
