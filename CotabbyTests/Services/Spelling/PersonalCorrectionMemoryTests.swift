import XCTest
@preconcurrency @testable import Cotabby

/// Locks down how a word the writer keeps writing becomes theirs without the quoted slot on the
/// bar: left standing in three finished lines, and three more for each time they corrected it.
@MainActor
final class PersonalCorrectionMemoryTests: XCTestCase {
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "PersonalCorrectionMemoryTests.\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeMemory() -> PersonalCorrectionMemory {
        PersonalCorrectionMemory(userDefaults: UserDefaults(suiteName: suite) ?? .standard)
    }

    func test_storedOffTheMainThread_endsUpAsStoredAtOnce_andSoDoesAReset() throws {
        // #given two memories told the same things, one storing as the app does
        func stored(inBackground: Bool) throws -> (before: NSDictionary, after: NSDictionary) {
            let suiteName = "cotabby.test.memory.background.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
            let memory = PersonalCorrectionMemory(userDefaults: defaults, writesInBackground: inBackground)
            for _ in 0..<3 { memory.recordAccepted(typo: "becuase", replacement: "because") }
            memory.recordKept("wierd")
            memory.recordLeftStanding("zorbl")
            memory.demoteHabit(typo: "becuase", fix: "because")
            func contents() -> NSDictionary {
                PersonalDataDisk.waitUntilWritten()
                return (defaults.persistentDomain(forName: suiteName) ?? [:]) as NSDictionary
            }

            // #when everything handed over is stored, before and after forgetting it
            let before = contents()
            memory.reset()
            return (before, contents())
        }

        // #then both leave the same values behind
        let now = try stored(inBackground: false), app = try stored(inBackground: true)
        XCTAssertEqual(app.before.count, 4)
        XCTAssertEqual(app.before, now.before)
        XCTAssertEqual(app.after, now.after)
        XCTAssertEqual(app.after.count, 0)
    }

    func test_wordLeftStandingInThreeLines_isKept() {
        // #given a flagged word left standing in two finished lines
        let memory = makeMemory()
        XCTAssertFalse(memory.recordLeftStanding("zorvex"))
        XCTAssertFalse(memory.recordLeftStanding("Zorvex"))
        XCTAssertFalse(memory.isKept("zorvex"))

        // #when it stands in a third
        let promoted = memory.recordLeftStanding("zorvex")

        // #then it is the writer's own word from now on
        XCTAssertTrue(promoted)
        XCTAssertTrue(memory.isKept("Zorvex"))
    }

    func test_tallySurvivesARelaunch() {
        // #given two lines counted before the app quit
        let first = makeMemory()
        first.recordLeftStanding("zorvex")
        first.recordLeftStanding("zorvex")

        // #when the third comes after a relaunch
        let second = makeMemory()

        // #then it still makes the word kept
        XCTAssertTrue(second.recordLeftStanding("zorvex"))
    }

    func test_wordTheWriterHasCorrected_isNotKeptByAFewMoreLines() {
        // #given a slip the writer once accepted a fix for
        let memory = makeMemory()
        memory.recordAccepted(typo: "becuase", replacement: "because")

        // #when it is left standing again and again
        let promotions = (0..<5).map { _ in memory.recordLeftStanding("becuase") }

        // #then it stays a slip
        XCTAssertEqual(promotions, [false, false, false, false, false])
        XCTAssertFalse(memory.isKept("becuase"))
    }

    /// The writer's record: a product name, once fixed to `enter` from the bar, was then written
    /// and left standing line after line, with the same wrong fixes offered every time.
    func test_wordCorrectedOnce_isKeptOnceTheWriterLeavesItStandingInSixLines() {
        // #given one accepted fix, then five lines that leave the word as typed
        let memory = makeMemory()
        memory.recordAccepted(typo: "entra", replacement: "enter")
        let promotions = (0..<5).map { _ in memory.recordLeftStanding("Entra") }
        XCTAssertEqual(promotions, [false, false, false, false, false])

        // #when it stands in a sixth
        let promoted = memory.recordLeftStanding("entra")

        // #then it is the writer's own word, and no longer flagged
        XCTAssertTrue(promoted)
        XCTAssertTrue(memory.isKept("Entra"))
    }

    func test_eachFixOnRecord_asksForThreeMoreLines() {
        // #given a word corrected twice
        let memory = makeMemory()
        memory.recordAccepted(typo: "zorvex", replacement: "vortex")
        memory.recordAccepted(typo: "zorvex", replacement: "vortex")

        // #when it is left standing in eight lines, then a ninth
        let early = (0..<8).map { _ in memory.recordLeftStanding("zorvex") }
        let ninth = memory.recordLeftStanding("zorvex")

        // #then only the ninth makes it kept
        XCTAssertFalse(early.contains(true))
        XCTAssertTrue(ninth)
    }

    func test_correctingAWordAfterTwoLines_startsItsTallyOver() {
        // #given a word left standing twice, then corrected by the writer
        let memory = makeMemory()
        memory.recordLeftStanding("thier")
        memory.recordLeftStanding("thier")
        memory.recordAccepted(typo: "thier", replacement: "their")

        // #then one more line does not make it kept
        XCTAssertFalse(memory.recordLeftStanding("thier"))
        XCTAssertFalse(memory.isKept("thier"))
    }

    func test_correctingAKeptWord_takesItBackOut() {
        // #given a word that became kept by standing in three lines
        let memory = makeMemory()
        (0..<3).forEach { _ in memory.recordLeftStanding("thier") }
        XCTAssertTrue(memory.isKept("thier"))

        // #when the writer accepts a fix for it
        memory.recordAccepted(typo: "thier", replacement: "their")

        // #then it is flagged again
        XCTAssertFalse(memory.isKept("thier"))
    }

    func test_veryShortWords_areNotLearnedThisWay() {
        let memory = makeMemory()

        let promotions = (0..<4).map { _ in memory.recordLeftStanding("zq") }

        XCTAssertEqual(promotions, [false, false, false, false])
    }

    func test_reset_forgetsTheTally() {
        // #given two lines counted, then everything learned is cleared
        let memory = makeMemory()
        memory.recordLeftStanding("zorvex")
        memory.recordLeftStanding("zorvex")
        memory.reset()

        // #then the count starts from nothing
        XCTAssertFalse(memory.recordLeftStanding("zorvex"))
        XCTAssertFalse(makeMemory().recordLeftStanding("zorvex"))
    }

    // MARK: - An undo against a habit

    func test_undoOfAHabit_takesItDownAStep_andDoesNotKeepTheWord() {
        // #given a fix the writer has made five times, so it is made for them
        let memory = makeMemory()
        (0..<5).forEach { _ in memory.recordAccepted(typo: "wich", replacement: "which") }

        // #when it is undone once
        let wasHabit = memory.demoteHabit(typo: "wich", fix: "which")

        // #then it still leads (two uses on record), is not automatic, and the slip is still a slip
        XCTAssertTrue(wasHabit)
        XCTAssertEqual(memory.acceptedReplacements(for: "wich"), ["which": SpellingCandidateRanker.habitLeadCount])
        XCTAssertFalse(memory.isKept("wich"))
    }

    func test_habitUndoneOnce_isAutomaticAgainAfterOneMoreUse() {
        let memory = makeMemory()
        (0..<5).forEach { _ in memory.recordAccepted(typo: "wich", replacement: "which") }
        memory.demoteHabit(typo: "wich", fix: "which")

        memory.recordAccepted(typo: "wich", replacement: "which")

        XCTAssertEqual(memory.acceptedReplacements(for: "wich")["which"], SpellingCandidateRanker.habitAutoCount)
    }

    func test_oneUndoOfALongStandingHabit_leavesItAutomatic() {
        // #given a fix the writer has made fifty times
        let memory = makeMemory()
        (0..<50).forEach { _ in memory.recordAccepted(typo: "wich", replacement: "which") }

        // #when it is undone once
        memory.demoteHabit(typo: "wich", fix: "which")

        // #then half its uses stand, far more than a habit needs
        XCTAssertEqual(memory.acceptedReplacements(for: "wich")["which"], 25)
    }

    func test_threeUndosInARow_takeALongStandingHabitDown() {
        let memory = makeMemory()
        (0..<50).forEach { _ in memory.recordAccepted(typo: "wich", replacement: "which") }

        (0..<3).forEach { _ in memory.demoteHabit(typo: "wich", fix: "which") }

        XCTAssertEqual(memory.acceptedReplacements(for: "wich")["which"], SpellingCandidateRanker.habitLeadCount)
    }

    func test_threeUndosInARow_takeDownAHabitOfAnyAge() {
        // #given a fix made a hundred times: halved three times it would still be automatic
        let memory = makeMemory()
        (0..<100).forEach { _ in memory.recordAccepted(typo: "wich", replacement: "which") }

        // #when the writer undoes it three times running
        (0..<3).forEach { _ in memory.demoteHabit(typo: "wich", fix: "which") }

        // #then it is no longer made for them
        XCTAssertEqual(memory.acceptedReplacements(for: "wich")["which"], SpellingCandidateRanker.habitLeadCount)
    }

    func test_undoOfAFixThatIsNoHabit_isLeftToTheCaller() {
        // #given a fix made once
        let memory = makeMemory()
        memory.recordAccepted(typo: "wich", replacement: "which")

        // #then there is no habit to take down, and nothing changes
        XCTAssertFalse(memory.demoteHabit(typo: "wich", fix: "which"))
        XCTAssertFalse(memory.demoteHabit(typo: "wich", fix: "with"))
        XCTAssertEqual(memory.acceptedReplacements(for: "wich"), ["which": 1])
    }

    // MARK: - Words meant by a slipped start

    func test_twoSlipsThatBeganWithTheseLetters_nameTheWordMeant() {
        // #given two fixes of slips that both began `fis`, both into the same word
        let memory = makeMemory()
        memory.recordAccepted(typo: "fisical", replacement: "physical")
        memory.recordAccepted(typo: "fisicle", replacement: "physical")

        // #when the writer types those letters, or more of one of the slips
        // #then the word they meant then is named
        XCTAssertEqual(memory.wordMeant(byStart: "fis"), "physical")
        XCTAssertEqual(memory.wordMeant(byStart: "Fisic"), "physical")
    }

    func test_oneSlipOnly_namesNothingYet() {
        // #given one fix of a slip that began `fis`
        let memory = makeMemory()
        memory.recordAccepted(typo: "fisical", replacement: "physical")

        // #then once is not yet a habit
        XCTAssertNil(memory.wordMeant(byStart: "fis"))
    }

    func test_lettersThatBeginTheWordMeant_nameNothing() {
        // #given two fixes whose slip and fix begin with the same letters
        let memory = makeMemory()
        memory.recordAccepted(typo: "physcal", replacement: "physical")
        memory.recordAccepted(typo: "physicl", replacement: "physical")

        // #then letters the word begins with are the strip's own business, not a slipped start
        XCTAssertNil(memory.wordMeant(byStart: "phys"))
    }

    func test_twoWordsMeantByTheSameLetters_theOneFixedMoreOftenIsNamed() {
        // #given slips beginning `fis` fixed into two words, one of them more often
        let memory = makeMemory()
        memory.recordAccepted(typo: "fisics", replacement: "physics")
        memory.recordAccepted(typo: "fisiks", replacement: "physics")
        memory.recordAccepted(typo: "fisical", replacement: "physical")
        memory.recordAccepted(typo: "fisicle", replacement: "physical")
        memory.recordAccepted(typo: "fisicaly", replacement: "physical")

        // #then the word meant most often by these letters is named
        XCTAssertEqual(memory.wordMeant(byStart: "fisi"), "physical")
    }

    func test_fewerThanThreeLetters_orAFixOfTwoWords_nameNothing() {
        // #given slips fixed into a word, and slips fixed into two words with a space
        let memory = makeMemory()
        memory.recordAccepted(typo: "fisical", replacement: "physical")
        memory.recordAccepted(typo: "fisicle", replacement: "physical")
        memory.recordAccepted(typo: "alott", replacement: "a lot")
        memory.recordAccepted(typo: "alotte", replacement: "a lot")

        // #then two letters say too little, and the strip offers single words only
        XCTAssertNil(memory.wordMeant(byStart: "fi"))
        XCTAssertNil(memory.wordMeant(byStart: "alot"))
    }

    func test_wordsMeant_areForgottenWithEverythingLearned() {
        // #given a slipped start the writer has a habit for
        let memory = makeMemory()
        memory.recordAccepted(typo: "fisical", replacement: "physical")
        memory.recordAccepted(typo: "fisicle", replacement: "physical")
        XCTAssertEqual(memory.wordMeant(byStart: "fis"), "physical")

        // #when they clear what Cotabby learned
        memory.reset()

        // #then the habit is gone too
        XCTAssertNil(memory.wordMeant(byStart: "fis"))
    }
}
