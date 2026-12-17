import XCTest
@testable import Cotabby

/// Which finished words reach the recent list: slips the writer corrected or the spelling engine
/// flagged stay out, and the writer's own terms still go in.
@MainActor
final class WordListLearnerTests: XCTestCase {
    private struct Rig {
        let learner: WordListLearner
        let recent: RecentWords
        let memory: PersonalCorrectionMemory
    }

    /// `typos`: what the system checker flags. `dictionary`: what the spelling dictionary holds.
    private func makeRig(typos: Set<String> = [], dictionary: Set<String> = []) -> Rig {
        let suiteName = "cotabby.test.wordlistlearner.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let myWords = MyWords(defaults: defaults)
        let offer = MyWordsOfferPanelController(myWords: myWords)
        addTeardownBlock { offer.hide() }
        let recent = RecentWords(commonWords: ["the", "that"])
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        let learner = WordListLearner(
            recentWords: recent, myWords: myWords, offer: offer, memory: memory,
            spelling: .init(isDictionaryWord: { dictionary.contains($0) }, isTypo: { typos.contains($0) })
        )
        return Rig(learner: learner, recent: recent, memory: memory)
    }

    private func decision(_ typed: String, _ action: String) -> SpellingDecisionRecord {
        SpellingDecisionRecord(typed: typed, action: action, candidates: [], confidence: nil, before: "")
    }

    func test_finished_aWordTheEngineOfferedAFixFor_isNotLearned() {
        // #given the spelling bar offered a fix for a slip
        let rig = makeRig()
        rig.learner.spellingDecided(decision("definately", "offered"))

        // #when the slip is finished anyway
        rig.learner.finished("definately", before: "I am")

        // #then the recent list does not take it, so Tab cannot type it back
        XCTAssertEqual(rig.recent.words, [])
    }

    func test_spellingDecided_aFix_forgetsTheWordAlreadyLearned() {
        // #given a word learned before the engine flagged it
        let rig = makeRig()
        rig.learner.finished("definately", before: "I am")

        // #when the engine fixes it
        rig.learner.spellingDecided(decision("definately", "fixed"))

        // #then it leaves the list
        XCTAssertEqual(rig.recent.words, [])
    }

    func test_spellingDecided_aWrongWordOffer_leavesTheWordLearnable() {
        // #given a real word the sentence made doubtful
        let rig = makeRig(dictionary: ["weather"])
        rig.learner.spellingDecided(decision("weather", "offeredWrongWord"))

        // #when it is finished
        rig.learner.finished("weather", before: "I wonder")

        // #then it is learned: the word itself is spelled right
        XCTAssertEqual(rig.recent.words, ["weather"])
    }

    func test_corrected_forgetsTheTypedWord() {
        // #given a slip the checker missed, learned as finished
        let rig = makeRig()
        rig.learner.finished("recieve", before: "I")
        rig.memory.onCorrected = { rig.learner.corrected($0) }

        // #when the writer's correction of it is recorded
        rig.memory.recordAccepted(typo: "recieve", replacement: "receive")

        // #then it leaves the list
        XCTAssertEqual(rig.recent.words, [])
    }

    func test_finished_aSpellingCorrectedBefore_isNotLearned() {
        // #given a spelling the writer once corrected
        let rig = makeRig()
        rig.memory.recordAccepted(typo: "recieve", replacement: "receive")

        // #when it is finished again
        rig.learner.finished("recieve", before: "I")

        // #then it stays out
        XCTAssertEqual(rig.recent.words, [])
    }

    func test_finished_onceAWordTheCheckerFlags_isNotLearned() {
        // #given a word no dictionary has that the system checker calls a typo
        let rig = makeRig(typos: ["definately"])

        // #when it is finished once
        rig.learner.finished("definately", before: "I am")

        // #then it is taken for a slip
        XCTAssertEqual(rig.recent.words, [])
    }

    func test_finished_twiceATermTheCheckerFlags_isLearned_andLeads() {
        // #given the writer's own term, which the system checker flags
        let rig = makeRig(typos: ["kubectl"])

        // #when it is finished twice in one launch
        rig.learner.finished("kubectl", before: "run")
        rig.learner.finished("kubectl", before: "then run")

        // #then it is learned, and leads its letters
        XCTAssertEqual(rig.recent.newest(startingWith: "kub"), "kubectl")
    }

    func test_finished_aNameTheCheckerFlags_isLearned() {
        // #given a name in the middle of a sentence that no list has
        let rig = makeRig(typos: ["Rivera"])

        // #when it is finished once
        rig.learner.finished("Rivera", before: "I met")

        // #then a capital inside a sentence makes it a name, not a slip
        XCTAssertEqual(rig.recent.words, ["rivera"])
    }

    func test_finished_aDictionaryWord_isLearned() {
        // #given a dictionary word
        let rig = makeRig(dictionary: ["inventory"])

        // #when it is finished
        rig.learner.finished("inventory", before: "the")

        // #then it is learned
        XCTAssertEqual(rig.recent.words, ["inventory"])
    }

    func test_finished_aDictionaryWordWithACapitalAfterAComma_isNotCountedForTheAlwaysSuggestCard() {
        // #given a dictionary word that a greeting capitalizes after a comma
        let suiteName = "cotabby.test.wordlistlearner.uses.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let myWords = MyWords(defaults: defaults)
        let offer = MyWordsOfferPanelController(myWords: myWords)
        addTeardownBlock { offer.hide() }
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        let learner = WordListLearner(
            recentWords: RecentWords(commonWords: []), myWords: myWords, offer: offer, memory: memory,
            spelling: .init(isDictionaryWord: { $0 == "thanks" }, isTypo: { _ in false })
        )

        // #when it is finished
        learner.finished("Thanks", before: "Hi Sam,")

        // #then no use is counted towards asking about it
        let counted = defaults.dictionary(forKey: MyWords.usesKey) as? [String: Any] ?? [:]
        XCTAssertNil(counted["thanks"])
    }
}
