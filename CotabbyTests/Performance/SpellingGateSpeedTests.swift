import XCTest
@testable import Cotabby

/// Prints what the spelling gate costs per key on the app's own engine. No timing assertions:
/// `HotPathTimingTests` and `PerKeyCostScenarioTests` hold the ceilings.
@MainActor
final class SpellingGateSpeedTests: XCTestCase {
    private static var sharedRig: CoordinatorRig?

    private static let ordinaryWords = [
        "weekend", "because", "through", "schedule", "meeting", "another", "yesterday", "tomorrow", "question", "problem",
        "service", "account", "message", "between", "without", "possible", "together", "important", "different", "following",
        "available", "information", "anything", "business", "customer", "database", "pipeline", "review", "release", "version",
        "checking", "working", "looking", "thinking", "started", "finished", "running", "building", "testing", "updated",
        "quarterly", "analysis", "dashboard", "migration", "production", "deployment", "throughput", "latency", "canonical", "mapping"
    ]
    private static let slips = [
        "recieve", "definately", "seperate", "becuase", "occured", "adress", "thier", "wich", "goverment", "enviroment",
        "Lindqvsit", "cononcial", "neccessary", "acheive", "beleive", "tommorow", "untill", "wierd", "freind", "calender"
    ]

    private static func dependencies() throws -> SpellingEngineDependencies {
        if let sharedRig { return sharedRig.coordinator.spellingEngineDependencies }
        func resource(_ name: String) throws -> String {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "txt"))
            return try String(contentsOf: url, encoding: .utf8)
        }
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(
            contents: try resource("frequency_dictionary_en_82_765") + "\n" + SymSpellCorrector.englishOverrides()
                + "\n" + SymSpellCorrector.englishSupplement() + "\n" + TechnicalVocabulary.spellingLines()
        )
        let rig = makeCoordinatorRig(
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                debounceMilliseconds: 1, suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true
            ),
            symSpellCorrector: corrector
        )
        rig.coordinator.bigramContextModel = BigramContextModel(contents: try resource("frequency_bigramdictionary_en_243_342"))
        rig.coordinator.nextWordModel = try XCTUnwrap(NextWordModel.bundled())
        rig.coordinator.autoFixModel = try XCTUnwrap(AutoFixFeatures.bundledModel())
        rig.coordinator.wrongWordModel = try XCTUnwrap(WrongWordDetector.bundledModel())
        rig.coordinator.americanSpellings = AmericanSpellings.preferredOnThisMac(region: "US")
        rig.coordinator.technicalTerms = TechnicalVocabulary.spellingTerms()
        sharedRig = rig
        return rig.coordinator.spellingEngineDependencies
    }

    private static let field: String = {
        let sentence = "We shipped the report on time and moved on to the next part of the plan. "
        return String(String(repeating: sentence, count: 6_000 / sentence.count + 1).suffix(6_000))
    }()

    private static let settings = TypoGate.Settings(
        suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true
    )

    private func milliseconds(_ work: () -> Void) -> Double {
        let duration = ContinuousClock().measure(work)
        return Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1_000
    }

    /// A spell checker with an empty memo, as for a word the writer has not typed this session.
    private func cold(_ dependencies: SpellingEngineDependencies) -> SpellingEngineDependencies {
        SpellingEngineDependencies(
            spellChecker: CurrentWordSpellChecker(), symSpellCorrector: dependencies.symSpellCorrector,
            languageResolver: dependencies.languageResolver, enabledLanguages: dependencies.enabledLanguages,
            memory: dependencies.memory, bigrams: dependencies.bigrams, refiner: dependencies.refiner,
            sentenceContextScore: dependencies.sentenceContextScore, sentenceContextScorer: dependencies.sentenceContextScorer,
            autoFixModel: dependencies.autoFixModel, wrongWordModel: dependencies.wrongWordModel,
            americanSpellings: dependencies.americanSpellings, technicalTerms: dependencies.technicalTerms
        )
    }

    private func typingSpeed(_ words: [String], name: String) throws {
        let dependencies = try Self.dependencies()
        // Loads the system checker's dictionary, which the first call of a process pays for.
        _ = TypoGateInputs(dependencies: cold(dependencies), precedingText: "warm qzxv", textAfter: "").decide(settings: Self.settings)
        var midWord: [Double] = [], space: [Double] = []
        for _ in 0..<3 {
            let engine = cold(dependencies)
            for word in words {
                for length in 1...word.count {
                    let text = Self.field + String(word.prefix(length))
                    midWord.append(milliseconds {
                        _ = TypoGateInputs(dependencies: engine, precedingText: text, textAfter: "").decide(settings: Self.settings)
                    })
                }
                let text = Self.field + word + " "
                space.append(milliseconds {
                    _ = TypoGateInputs(dependencies: engine, precedingText: text, textAfter: "").decide(settings: Self.settings)
                })
            }
        }
        print("SPEED \(name)-midword-key: \(midWord.reduce(0, +) / Double(midWord.count)) ms")
        print("SPEED \(name)-space-key: \(space.reduce(0, +) / Double(space.count)) ms")
    }

    func test_speed_typingOrdinaryWords() throws {
        try typingSpeed(Self.ordinaryWords, name: "ordinary")
    }

    func test_speed_typingSlips() throws {
        try typingSpeed(Self.slips, name: "slip")
    }

    /// Where a mid-word slip key spends its time, and what deciding the same finished slip again costs.
    func test_speed_slipParts() throws {
        let dependencies = try Self.dependencies()
        _ = CurrentWordSpellChecker().nativeCorrections(for: "qzxvbnm", language: "en")
        var guesses: [Double] = [], whole: [Double] = [], lookups: [Double] = [], first: [Double] = [], again: [Double] = []
        let corrector = dependencies.symSpellCorrector
        for _ in 0..<3 {
            let engine = cold(dependencies)
            for word in Self.slips {
                for length in 3...word.count {
                    let part = String(word.prefix(length))
                    let inputs = TypoGateInputs(dependencies: engine, precedingText: Self.field + part, textAfter: "")
                    guard inputs.isTypo(part), !inputs.isWordInProgress(part) else { continue }
                    if length >= 6 {
                        let checker = CurrentWordSpellChecker()
                        guesses.append(milliseconds { _ = checker.nativeCorrections(for: part, language: "en") })
                    }
                    lookups.append(milliseconds { _ = corrector.candidates(for: part, includePrefixMatches: true) })
                    whole.append(milliseconds { _ = inputs.candidates(part, isMidWord: true) })
                }
                let inputs = TypoGateInputs(dependencies: engine, precedingText: Self.field + word + " ", textAfter: "")
                var one = TypoGateDecision.proceed, two = TypoGateDecision.proceed
                first.append(milliseconds { one = inputs.decide(settings: Self.settings) })
                again.append(milliseconds { two = inputs.decide(settings: Self.settings) })
                XCTAssertEqual(one, two)
            }
        }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
        print("SPEED slip-rank-whole: \(mean(whole)) ms")
        print("SPEED slip-rank-symspell-lookups: \(mean(lookups)) ms")
        print("SPEED slip-native-guesses-6plus: \(mean(guesses)) ms")
        print("SPEED finished-slip-first-decide: \(mean(first)) ms")
        print("SPEED finished-slip-second-decide: \(mean(again)) ms")
    }

    /// The word strip is on: an unfinished slip is not ranked at the key. What is ranked at a
    /// pause, and what the space after it decides, are what ranking at every key gave.
    func test_speed_typingSlipsWithTheStripOn() throws {
        let dependencies = try Self.dependencies()
        var held = Self.settings
        held.holdsUnfinishedWords = true
        _ = CurrentWordSpellChecker().nativeCorrections(for: "qzxvbnm", language: "en")
        var midWord: [Double] = [], space: [Double] = []
        for _ in 0..<3 {
            let engine = cold(dependencies)
            for word in Self.slips {
                for length in 1...word.count {
                    let text = Self.field + String(word.prefix(length))
                    let inputs = TypoGateInputs(dependencies: engine, precedingText: text, textAfter: "")
                    var atKey = TypoGateDecision.proceed
                    midWord.append(milliseconds { atKey = inputs.decide(settings: held) })
                    let ranked = TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "")
                        .decide(settings: Self.settings)
                    XCTAssertEqual(atKey, ranked == .proceed ? .proceed : .suppress, String(word.prefix(length)))
                    if atKey != .proceed {
                        XCTAssertEqual(inputs.decideHeldWord(), ranked, String(word.prefix(length)))
                    }
                }
                let text = Self.field + word + " "
                var decision = TypoGateDecision.proceed
                space.append(milliseconds {
                    decision = TypoGateInputs(dependencies: engine, precedingText: text, textAfter: "").decide(settings: held)
                })
                XCTAssertEqual(
                    decision,
                    TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "").decide(settings: Self.settings)
                )
            }
        }
        print("SPEED slip-strip-on-midword-key: \(midWord.reduce(0, +) / Double(midWord.count)) ms")
        print("SPEED slip-strip-on-space-key: \(space.reduce(0, +) / Double(space.count)) ms")
    }

    func test_speed_listedWords() {
        let suiteName = "cotabby.test.speed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        let listedWords = (0..<200).map { "Zorb\(letters[$0 % 26])\(letters[$0 / 26])" }
        defaults.set(listedWords, forKey: MyWords.wordsKey)
        let words = MyWords(defaults: defaults)
        XCTAssertTrue(words.contains("zorbaa") && words.hasWord(startingWith: "zorbb"))
        XCTAssertFalse(words.contains("Because") || words.hasWord(startingWith: "becau"))
        words.add("Because")
        XCTAssertTrue(words.contains("because") && words.hasWord(startingWith: "becau"))
        words.remove("BECAUSE")
        XCTAssertFalse(words.contains("because") || words.hasWord(startingWith: "becau"))

        let listed = milliseconds {
            for _ in 0..<200 {
                _ = words.contains("because")
                _ = words.hasWord(startingWith: "becau")
            }
        }
        print("SPEED mywords-contains-and-hasWord-200: \(listed / 200) ms")
    }

    /// Where a finished slip's time goes: the letters on the way to it, the system checker's two
    /// questions, and the rest of the decision.
    func test_speed_partsOfAFinishedSlip() throws {
        let dependencies = try Self.dependencies()
        let slips = [
            "wiht", "jsut", "knwo", "waht", "soemthing", "realy", "langauge", "diffrent", "peopel", "sentance", "probaly", "intresting",
            "buisness", "comming", "dissapear", "embarass", "familar", "finaly", "gaurd", "happend", "immediatly", "knowlege"
        ]
        var letters: [Double] = [], check: [Double] = [], guesses: [Double] = [], rest: [Double] = []
        for slip in slips {
            for count in 1..<slip.count {
                let text = Self.field + slip.prefix(count)
                letters.append(milliseconds {
                    _ = TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "").decide(settings: Self.settings)
                })
            }
            check.append(milliseconds { _ = dependencies.spellChecker.isTypo(slip, language: "en") })
            guesses.append(milliseconds { _ = dependencies.spellChecker.nativeCorrections(for: slip, language: "en") })
            rest.append(milliseconds {
                _ = TypoGateInputs(dependencies: dependencies, precedingText: Self.field + slip + " ", textAfter: "").decide(settings: Self.settings)
            })
        }
        for (name, times) in [("a letter of it", letters), ("system check", check), ("system guesses", guesses), ("the rest", rest)] {
            let sorted = times.sorted()
            print("SPEED slip, \(name): median \(sorted[sorted.count / 2]) ms, nine in ten \(sorted[sorted.count * 9 / 10]) ms")
        }
    }
}
