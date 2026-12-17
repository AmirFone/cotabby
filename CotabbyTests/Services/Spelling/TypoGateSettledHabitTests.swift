import XCTest
@testable import Cotabby

/// How a slip the writer has settled on one fix reaches the spelling gate: what `habit(for:)` reports
/// for the training record, and that the last three outcomes outvote the lifetime counts when the gate
/// decides whether to make the fix for the writer.
@MainActor
final class TypoGateSettledHabitTests: XCTestCase {
    private var rigs: [CoordinatorRig] = []
    private var defaultsSuites: [String] = []
    private static var sharedCorrector: SymSpellCorrector?
    private static var sharedBigrams: BigramContextModel?

    override func tearDown() {
        rigs.forEach { $0.coordinator.cancelPredictionWork() }
        rigs.removeAll()
        defaultsSuites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        defaultsSuites.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private static func resource(_ name: String) throws -> String {
        let url = Bundle.main.url(forResource: name, withExtension: "txt")
            ?? Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Resources")
        return try String(contentsOf: try XCTUnwrap(url, "\(name).txt is not in the app bundle"), encoding: .utf8)
    }

    private static func appCorrector() throws -> SymSpellCorrector {
        if let sharedCorrector { return sharedCorrector }
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(
            contents: try resource("frequency_dictionary_en_82_765") + "\n" + SymSpellCorrector.englishOverrides()
                + "\n" + SymSpellCorrector.englishSupplement() + "\n" + TechnicalVocabulary.spellingLines()
        )
        sharedCorrector = corrector
        return corrector
    }

    private static func bigrams() throws -> BigramContextModel {
        if let sharedBigrams { return sharedBigrams }
        let model = BigramContextModel(contents: try resource("frequency_bigramdictionary_en_243_342"))
        sharedBigrams = model
        return model
    }

    private func makeMemory() -> PersonalCorrectionMemory {
        let suite = "TypoGateSettledHabitTests.\(UUID().uuidString)"
        defaultsSuites.append(suite)
        return PersonalCorrectionMemory(userDefaults: UserDefaults(suiteName: suite) ?? .standard)
    }

    /// A coordinator set up like the app, holding `memory`.
    private func makeRig(text: String, memory: PersonalCorrectionMemory) throws -> CoordinatorRig {
        let rig = makeCoordinatorRig(
            snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: text),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                debounceMilliseconds: 1,
                suppressCompletionsOnTypo: true,
                offerTypoCorrections: true,
                automaticallyFixTypos: true
            ),
            symSpellCorrector: try Self.appCorrector()
        )
        rig.coordinator.bigramContextModel = try Self.bigrams()
        rig.coordinator.nextWordModel = try XCTUnwrap(NextWordModel.bundled())
        rig.coordinator.autoFixModel = try XCTUnwrap(AutoFixFeatures.bundledModel())
        rig.coordinator.wrongWordModel = try XCTUnwrap(WrongWordDetector.bundledModel())
        rig.coordinator.americanSpellings = try XCTUnwrap(AmericanSpellings.preferredOnThisMac(region: "US"))
        rig.coordinator.technicalTerms = TechnicalVocabulary.spellingTerms()
        rig.coordinator.personalCorrectionMemory = memory
        rigs.append(rig)
        return rig
    }

    private func makeInputs(text: String, memory: PersonalCorrectionMemory) throws -> (TypoGateInputs, CoordinatorRig) {
        let rig = try makeRig(text: text, memory: memory)
        let inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: text, textAfter: "")
        return (inputs, rig)
    }

    private func decision(for text: String, memory: PersonalCorrectionMemory) throws -> TypoGateDecision {
        let (inputs, rig) = try makeInputs(text: text, memory: memory)
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.autoApplyMinimumConfidence = rig.coordinator.autoFixModel?.threshold
        return inputs.decide(settings: settings)
    }

    private func appliedFix(_ decision: TypoGateDecision) -> String? {
        if case let .applyCorrection(_, fix) = decision { return fix }
        return nil
    }

    private func record(_ memory: PersonalCorrectionMemory, typo: String, fix: String, times: Int) {
        for _ in 0..<times { memory.recordAccepted(typo: typo, replacement: fix) }
    }

    private func habit(for slip: String, in memory: PersonalCorrectionMemory) throws -> TypoGateInputs.Habit? {
        try makeInputs(text: "Tell me \(slip) ", memory: memory).0.habit(for: slip)
    }

    // MARK: - habit(for:)

    func test_habit_isNil_whenTheSlipWasNeverFixed() throws {
        // #given a writer with no history for the slip
        let memory = makeMemory()

        // #when the gate is asked where their history stands
        let habit = try habit(for: "wich", in: memory)

        // #then there is nothing to report
        XCTAssertNil(habit)
    }

    func test_habit_leads_afterTwoFixes() throws {
        // #given two fixes of the same slip to the same word
        let memory = makeMemory()
        record(memory, typo: "wich", fix: "which", times: 2)

        // #when the gate is asked
        let habit = try habit(for: "wich", in: memory)

        // #then the fix leads the bar and is not yet made for the writer
        XCTAssertEqual(habit, TypoGateInputs.Habit(how: "leads", uses: 2, rival: 0))
    }

    func test_habit_isLifetime_whenALongSlipWasFixedOftenWithNoRival() throws {
        // #given a slip too long to settle, fixed three times to one word
        let memory = makeMemory()
        record(memory, typo: "alwyas", fix: "always", times: 3)

        // #when the gate is asked
        let habit = try habit(for: "alwyas", in: memory)

        // #then it is made for the writer on the count of all their fixes
        XCTAssertEqual(habit, TypoGateInputs.Habit(how: "lifetime", uses: 3, rival: 0))
    }

    func test_habit_isSplit_whenTheWriterFixedTheSlipTwoWaysEqually() throws {
        // #given a slip fixed twice to each of two words
        let memory = makeMemory()
        for _ in 0..<2 {
            memory.recordAccepted(typo: "wich", replacement: "which")
            memory.recordAccepted(typo: "wich", replacement: "with")
        }

        // #when the gate is asked
        let habit = try habit(for: "wich", in: memory)

        // #then neither leads
        XCTAssertEqual(habit, TypoGateInputs.Habit(how: "split", uses: 2, rival: 2))
    }

    func test_habit_isSettled_afterThreeIdenticalOutcomes_withLifetimeCountsReported() throws {
        // #given a slip fixed to one word five times and then to another three times running
        let memory = makeMemory()
        record(memory, typo: "wich", fix: "which", times: 5)
        record(memory, typo: "wich", fix: "with", times: 3)

        // #when the gate is asked
        let habit = try habit(for: "wich", in: memory)

        // #then it is settled, and uses and rival come from the lifetime counts
        XCTAssertEqual(habit, TypoGateInputs.Habit(how: "settled", uses: 5, rival: 3))
    }

    // MARK: - decide(settings:)

    func test_slip_isNotAppliedAsTheNewerWord_whenOnlyTwoOutcomesAgree() throws {
        // #given lifetime counts that favour `which` and only two recent fixes to `with`
        let memory = makeMemory()
        record(memory, typo: "wich", fix: "which", times: 5)
        record(memory, typo: "wich", fix: "with", times: 2)

        // #when the slip is finished with a space
        let applied = appliedFix(try decision(for: "Tell me wich ", memory: memory))

        // #then `with` is not typed for the writer
        XCTAssertNotEqual(applied, "with")
    }

    func test_slip_isApplied_asTheWordOfTheLastThreeOutcomes_overLifetimeCounts() throws {
        // #given lifetime counts that favour `which` but the last three outcomes all `with`
        let memory = makeMemory()
        record(memory, typo: "wich", fix: "which", times: 5)
        record(memory, typo: "wich", fix: "with", times: 3)

        // #when the slip is finished with a space
        let applied = appliedFix(try decision(for: "Tell me wich ", memory: memory))

        // #then the newer word is typed
        XCTAssertEqual(applied, "with")
    }

    func test_settledSlip_isNoLongerApplied_afterOneDemotion() throws {
        // #given a settled slip whose automatic fix the writer then undid once
        let memory = makeMemory()
        record(memory, typo: "wich", fix: "which", times: 5)
        record(memory, typo: "wich", fix: "with", times: 3)
        memory.demoteHabit(typo: "wich", fix: "with")

        // #when the slip is finished with a space
        let applied = appliedFix(try decision(for: "Tell me wich ", memory: memory))

        // #then nothing is typed without asking
        XCTAssertNil(applied)
    }

    func test_habitOfAHundred_isNotMadeForTheWriter_afterThreeFixesInARowReplacedByTheWordTheyMeant() throws {
        // #given a slip fixed a hundred times to `which` and once to `with`
        let memory = makeMemory()
        record(memory, typo: "wich", fix: "which", times: 100)
        record(memory, typo: "wich", fix: "with", times: 1)
        XCTAssertEqual(appliedFix(try decision(for: "Tell me wich ", memory: memory)), "which")

        // #when three automatic fixes in a row are changed into `with`
        for _ in 0..<3 { memory.recordReplacedFix(typo: "wich", fix: "which", meant: "with") }

        // #then `which` is no longer typed without asking
        XCTAssertNotEqual(appliedFix(try decision(for: "Tell me wich ", memory: memory)), "which")
    }

    func test_certainMisspelling_withAHabitOfThirty_isStillFixedUntilTheWriterKeepsTheWord() throws {
        // #given `dont` made into `don't` thirty times
        let memory = makeMemory()
        record(memory, typo: "dont", fix: "don't", times: 30)

        // #when the writer undoes the fix once, as the coordinator settles it
        if !memory.demoteHabit(typo: "dont", fix: "don't") { memory.recordKept("dont") }

        // #then the next one is still fixed
        XCTAssertEqual(appliedFix(try decision(for: "We dont ", memory: memory)), "don't")

        // #when they undo it a second time
        if !memory.demoteHabit(typo: "dont", fix: "don't") { memory.recordKept("dont") }

        // #then the word is left as typed
        XCTAssertNil(appliedFix(try decision(for: "We dont ", memory: memory)))
    }

    func test_capitalizedSlip_midSentence_isNeverAppliedOnTheStrengthOfASettledHabit() throws {
        // #given a settled lowercase slip
        let memory = makeMemory()
        record(memory, typo: "wil", fix: "will", times: 3)

        // #when the name `Wil` is typed inside a sentence
        let applied = appliedFix(try decision(for: "my friend Wil ", memory: memory))

        // #then it is not rewritten
        XCTAssertNil(applied)
    }

    func test_sixLetterSlip_isNotSettled_andKeepsItsLifetimeHabit() throws {
        // #given a six-letter slip fixed to one word three times running
        let memory = makeMemory()
        record(memory, typo: "alwyas", fix: "always", times: 3)

        // #when the memory is asked for a settled fix
        let settled = memory.settledFix(for: "alwyas")

        // #then none is reported: only slips of five letters or fewer settle
        XCTAssertNil(settled)
    }
}
