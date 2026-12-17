import XCTest
@testable import Cotabby

/// A writer's day, end to end through the recent-words path: what `WordListLearner` lets into
/// `RecentWords`, and how `NextWordPredictor` then orders and spells the strip from it.
@MainActor
final class RecentWordsOrderingScenarioTests: XCTestCase {
    private struct Rig {
        let learner: WordListLearner
        let recent: RecentWords
        let memory: PersonalCorrectionMemory
        let myWords: MyWords
    }

    /// `typos`: what the system checker flags (as typed). `dictionary`: lowercased dictionary words.
    private func makeRig(typos: Set<String> = [], dictionary: Set<String> = []) -> Rig {
        let suiteName = "cotabby.test.recentordering.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let myWords = MyWords(defaults: defaults)
        let offer = MyWordsOfferPanelController(myWords: myWords)
        addTeardownBlock { offer.hide() }
        let recent = RecentWords(commonWords: ["the", "that", "this", "with"])
        myWords.recentWords = recent
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        let learner = WordListLearner(
            recentWords: recent, myWords: myWords, offer: offer, memory: memory,
            spelling: .init(isDictionaryWord: { dictionary.contains($0) }, isTypo: { typos.contains($0) })
        )
        memory.onCorrected = { learner.corrected($0) }
        return Rig(learner: learner, recent: recent, memory: memory, myWords: myWords)
    }

    private func decision(_ typed: String, _ action: String) -> SpellingDecisionRecord {
        SpellingDecisionRecord(typed: typed, action: action, candidates: [], confidence: nil, before: "")
    }

    private let model = NextWordModelFixture.make([
        "": (1000, [("the", 300), ("we", 100), ("go", 50)]),
        "<s>": (500, [("we", 200), ("the", 100)]),
        "want to": (200, [("go", 60), ("be", 40), ("get", 30), ("make", 20), ("take", 15), ("see", 12), ("find", 10), ("keep", 8)]),
    ])

    /// Sources wired to the rig's real lists, the way `CotabbyAppEnvironment` wires them.
    private func sources(_ rig: Rig, completions: [String] = [], dictionary: Set<String> = []) -> NextWordPredictor.Sources {
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { prefix, limit in Array(completions.filter { $0.hasPrefix(prefix) }.prefix(limit)) },
            personal: { _ in nil }
        )
        sources.recentWords = { prefix in
            let recent = rig.recent.matches(startingWith: prefix)
            return recent.isEmpty ? rig.myWords.token(startingWith: prefix).map { [$0] } ?? [] : recent
        }
        sources.recentDisplay = { rig.recent.display(of: $0) }
        sources.isDictionaryWord = { dictionary.contains($0) }
        sources.isCommonWord = { rig.recent.isCommon($0) }
        sources.isNeverSuggested = { rig.myWords.isNeverSuggested($0) }
        return sources
    }

    // MARK: - What gets in

    func test_shiftHeldTooLongOnADictionaryWord_stripDoesNotOfferThatCasingBack() {
        // #given a fast typist who once held Shift a beat too long on a dictionary word
        let dictionary: Set<String> = ["inventory", "invite", "involved"]
        let rig = makeRig(dictionary: dictionary)
        rig.learner.finished("INventory", before: "We counted the")
        // In the app the spelling engine always decides about this shape at the same space: the
        // Shift-held slip of a dictionary word is fixed or offered by shape (`CaseSlip`), and that
        // decision reaches the learner beside the finished word.
        rig.learner.spellingDecided(decision("INventory", "fixed"))

        // #when they type its first letters in the next sentence
        let strip = NextWordPredictor.predict(
            textBefore: "Then we checked the inv",
            sources: sources(rig, completions: ["inventory", "invite", "involved"], dictionary: dictionary)
        )

        // #then the strip offers the word as English writes it, not the slip's capitals
        XCTAssertEqual(strip?.words.first { $0.lowercased() == "inventory" }, "inventory")
    }

    func test_slipTypedOnABulletLine_isNotLearnedOnItsFirstFinish() {
        // #given a bullet list in a notes app, and a slip the system checker flags
        let rig = makeRig(typos: ["Definately"])
        let before = StripUseTracker.sentenceSoFar("Plan for Monday:\n- ")

        // #when the first word of the bullet is that slip, capitalised as a line start
        rig.learner.finished("Definately", before: before)

        // #then it is taken for a slip like any sentence-start word, not for a name
        XCTAssertEqual(rig.recent.words, [])
    }

    func test_termKeptAfterUndoingAnAutomaticFix_isLearnedWhenTypedAgain() {
        // #given the engine changed the writer's term into another word, and the writer undid it
        let rig = makeRig(typos: ["finops"])
        rig.learner.finished("finops", before: "our")
        rig.learner.spellingDecided(decision("finops", "fixed"))
        rig.memory.record(changes: [(typed: "finops", fixed: "fines")], kept: false)

        // #when the writer keeps typing the term in the same sitting
        rig.learner.finished("finops", before: "the")
        rig.learner.finished("finops", before: "for")

        // #then the recent list takes it: the writer said it is meant as typed
        XCTAssertEqual(rig.recent.newest(startingWith: "fin"), "finops")
    }

    func test_termKeptOnTheBar_afterAnUnnoticedWrongFix_isLearnedWhenTypedAgain() {
        // #given a wrong automatic fix the writer typed past, and later "keep as typed" on the bar
        let rig = makeRig(typos: ["finops"])
        rig.memory.recordAccepted(typo: "finops", replacement: "fines")
        rig.memory.recordReviewChoice(typed: "finops", previous: nil, chosen: "finops", isRealWord: false)

        // #when the term is typed twice more
        rig.learner.finished("finops", before: "our")
        rig.learner.finished("finops", before: "the")

        // #then it reaches the recent list like any other term of the writer's
        XCTAssertEqual(rig.recent.newest(startingWith: "fin"), "finops")
    }

    func test_slipLearnedThenFixedByGoingBack_isNeverOfferedAgain() {
        // #given a slip typed twice in one sitting, so the list took it
        let dictionary: Set<String> = ["receive", "recent", "record"]
        let rig = makeRig(typos: ["recieve"], dictionary: dictionary)
        rig.learner.finished("recieve", before: "we")
        rig.learner.finished("recieve", before: "did you")

        // #when the writer goes back and retypes it correctly, then starts the word again
        rig.memory.recordAccepted(typo: "recieve", replacement: "receive")
        rig.learner.finished("recieve", before: "I will")
        let strip = NextWordPredictor.withRecentWordFirst(
            ["recent", "record", "receive"], prefix: "rec", written: nil, sources: sources(rig, dictionary: dictionary)
        )

        // #then Tab offers the model's word, never the slip
        XCTAssertEqual(strip, ["recent", "record", "receive"])
    }

    // MARK: - How the strip is ordered

    func test_olderRecentTerm_stillLeads_whenTheNewestMatchIsAnUnrankedDictionaryWord() {
        // #given the writer's term, typed twice, and a dictionary word with the same start just after
        let dictionary: Set<String> = ["financial", "fine", "final", "finished"]
        let rig = makeRig(typos: ["finops"], dictionary: dictionary)
        rig.learner.finished("finops", before: "the")
        rig.learner.finished("finops", before: "our")
        rig.learner.finished("financial", before: "the")

        // #when they type `fin` where the model did not rank `financial`
        let strip = NextWordPredictor.withRecentWordFirst(
            ["fine", "final", "finished"], prefix: "fin", written: nil, sources: sources(rig, dictionary: dictionary)
        )

        // #then the term the model cannot rank is still rescued, as with no newer word
        XCTAssertEqual(strip.first, "finops")
    }

    func test_studiedTypedEarlier_leavesTheModelsStudying_inTheTabSlot() {
        // #given `studied` written a sentence ago
        let dictionary: Set<String> = ["studied", "studying", "student", "studio"]
        let rig = makeRig(dictionary: dictionary)
        rig.learner.finished("studied", before: "She")

        // #when `She is still stud` is typed and the model leads with the right tense
        let strip = NextWordPredictor.withRecentWordFirst(
            ["studying", "student", "studied", "studio"], prefix: "stud", written: nil, sources: sources(rig, dictionary: dictionary)
        )

        // #then the model's tense keeps the slot, as `walking` does against `walked`
        XCTAssertEqual(strip.first, "studying")
    }

    func test_topicWordRankedSecond_comesForward_overAShorterWordItMerelyStartsWith() {
        // #given a paragraph about stock counts, `inventory` typed in it
        let dictionary: Set<String> = ["invent", "inventory", "invite"]
        let rig = makeRig(dictionary: dictionary)
        rig.learner.finished("inventory", before: "the")

        // #when the model leads `inv` with `invent` and ranks `inventory` second
        let strip = NextWordPredictor.withRecentWordFirst(
            ["invent", "inventory", "invite"], prefix: "inv", written: nil, sources: sources(rig, dictionary: dictionary)
        )

        // #then the topic word comes forward: `invent` is not another form of it
        XCTAssertEqual(strip.first, "inventory")
    }

    func test_innerCapitalTerm_typedOnceMidSentence_isOfferedAsWritten_fromLowercaseLetters() {
        // #given an identifier written mid-sentence
        let rig = makeRig(typos: ["GetPerson"])
        rig.learner.finished("GetPerson", before: "then call")

        // #when its start is typed in lowercase later
        let strip = NextWordPredictor.predict(textBefore: "we should getp", sources: sources(rig))

        // #then the strip shows it with the writer's capitals
        XCTAssertEqual(strip?.words.first, "GetPerson")
    }

    func test_wordMarkedNeverSuggest_leavesAFullStripOfFive() {
        // #given the writer told the strip never to offer its likeliest next word here
        let rig = makeRig()
        rig.learner.menuChoice(.neverSuggest, for: "go")

        // #when the strip is drawn after `I want to `
        let strip = NextWordPredictor.predict(textBefore: "I want to ", sources: sources(rig))

        // #then the word is gone and the next ranked word fills its place
        XCTAssertEqual(strip?.words.count, NextWordPredictor.maximumWords)
    }

    func test_recentTermTheDictionaryLacks_withAFullStrip_stillLeavesFiveWords() {
        // #given five completions of the letters typed and a recent term the dictionary lacks
        let rig = makeRig(typos: ["kubectl"])
        rig.learner.finished("kubectl", before: "we run")
        rig.learner.finished("kubectl", before: "then run")
        let completions = ["kubernetes", "kubrick", "kubota", "kubla", "kubit"]

        // #when its first letters are typed
        let strip = NextWordPredictor.predict(textBefore: "we ran kub", sources: sources(rig, completions: completions))

        // #then the term leads and the weakest word makes room: five digit keys, five words
        XCTAssertEqual(strip?.words.count, NextWordPredictor.maximumWords)
        XCTAssertEqual(strip?.words.first, "kubectl")
    }

    func test_dictionaryWordTypedOnceInCapitals_isOfferedInLowercaseLater() {
        // #given a dictionary word typed in capitals for emphasis in the middle of a sentence
        let dictionary: Set<String> = ["confirm", "confirmed", "conference", "conflict", "conform", "confuse"]
        let rig = makeRig(dictionary: dictionary)
        rig.learner.finished("CONFIRM", before: "please")

        // #when its first letters are typed in lowercase a sentence later
        let strip = NextWordPredictor.predict(
            textBefore: "We will con",
            sources: sources(rig, completions: ["conference", "confirmed", "confirm", "conflict", "conform"], dictionary: dictionary)
        )

        // #then the recent word leads in its ordinary spelling
        XCTAssertEqual(strip?.words.first, "confirm")
    }

    func test_acronymTheDictionaryLacks_typedInCapitals_isStillOfferedAsWritten() {
        // #given an acronym no dictionary has, typed mid-sentence
        let rig = makeRig(typos: ["ETL"])
        rig.learner.finished("ETL", before: "the nightly")

        // #then the list keeps its capitals
        XCTAssertEqual(rig.recent.display(of: "etl"), "ETL")
    }
}
