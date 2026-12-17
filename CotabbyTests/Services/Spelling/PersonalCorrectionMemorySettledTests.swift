import XCTest
@preconcurrency @testable import Cotabby

/// Locks down `settledFix(for:)`: the last three outcomes of a short slip all made the same fix,
/// and how undone fixes, relaunches and `reset()` interact with that memory.
@MainActor
final class PersonalCorrectionMemorySettledTests: XCTestCase {
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "PersonalCorrectionMemorySettledTests.\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeMemory() -> PersonalCorrectionMemory {
        PersonalCorrectionMemory(userDefaults: UserDefaults(suiteName: suite) ?? .standard)
    }

    private func accept(_ memory: PersonalCorrectionMemory, _ typo: String, as fix: String, times: Int) {
        for _ in 0..<times {
            memory.recordAccepted(typo: typo, replacement: fix)
        }
    }

    func test_settledFix_isNil_whenNothingIsRecorded() {
        // #given a memory that has seen no slips
        let memory = makeMemory()

        // #when the slip is asked about
        let fix = memory.settledFix(for: "teh")

        // #then nothing is settled
        XCTAssertNil(fix)
    }

    func test_settledFix_isNil_afterOneOrTwoOutcomes() {
        // #given a slip fixed once and a slip fixed twice
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 1)
        accept(memory, "adn", as: "and", times: 2)

        // #when both are asked about
        let once = memory.settledFix(for: "teh")
        let twice = memory.settledFix(for: "adn")

        // #then neither has the three outcomes it needs
        XCTAssertNil(once)
        XCTAssertNil(twice)
    }

    func test_settledFix_returnsTheFix_afterThreeIdenticalAccepts() {
        // #given a slip fixed to the same word three times
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 3)

        // #when it is asked about
        let fix = memory.settledFix(for: "teh")

        // #then that word is the settled fix
        XCTAssertEqual(fix, "the")
    }

    func test_settledFix_ignoresCase_onSlipAndFix() {
        // #given a slip recorded with mixed case
        let memory = makeMemory()
        memory.recordAccepted(typo: "Teh", replacement: "The")
        memory.recordAccepted(typo: "TEH", replacement: "the")
        memory.recordAccepted(typo: "teh", replacement: "THE")

        // #when it is asked about in yet another case
        let fix = memory.settledFix(for: "tEh")

        // #then the lowercased fix is settled
        XCTAssertEqual(fix, "the")
    }

    func test_settledFix_isNil_whenTheLastThreeDiffer() {
        // #given a slip fixed to one word twice and then to another
        let memory = makeMemory()
        accept(memory, "wich", as: "which", times: 2)
        accept(memory, "wich", as: "witch", times: 1)

        // #when it is asked about
        let fix = memory.settledFix(for: "wich")

        // #then it is not settled
        XCTAssertNil(fix)
    }

    func test_settledFix_settlesOnTheNewWord_whenTheLastThreeAgreeAgain() {
        // #given a slip fixed A, A, B, B, B
        let memory = makeMemory()
        accept(memory, "wich", as: "which", times: 2)
        accept(memory, "wich", as: "witch", times: 3)

        // #when it is asked about
        let fix = memory.settledFix(for: "wich")

        // #then the older word has dropped out of the window
        XCTAssertEqual(fix, "witch")
    }

    func test_settledFix_isNil_afterAnUndoneFix() {
        // #given a settled slip whose fix the writer then undoes
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 3)
        XCTAssertEqual(memory.settledFix(for: "teh"), "the")

        // #when the undo is reported
        let wasHabit = memory.demoteHabit(typo: "teh", fix: "the")

        // #then the slip is asked about again
        XCTAssertTrue(wasHabit)
        XCTAssertNil(memory.settledFix(for: "teh"))
    }

    func test_settledFix_settlesAgain_afterThreeMoreIdenticalFixesFollowingAnUndo() {
        // #given a slip settled, undone, then fixed to the same word three more times
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 3)
        memory.demoteHabit(typo: "teh", fix: "the")
        XCTAssertNil(memory.settledFix(for: "teh"))

        // #when the writer makes that fix three more times
        accept(memory, "teh", as: "the", times: 3)

        // #then it is settled again
        XCTAssertEqual(memory.settledFix(for: "teh"), "the")
    }

    func test_settledFix_afterAFixChangedIntoAnotherWord_settlesOnThatWordAtItsThirdUse() {
        // #given a slip fixed to A once, then that fix changed into B
        let memory = makeMemory()
        accept(memory, "wich", as: "which", times: 1)
        memory.demoteHabit(typo: "wich", fix: "which")
        accept(memory, "wich", as: "witch", times: 1)

        // #when B is chosen twice more
        accept(memory, "wich", as: "witch", times: 1)
        let afterTwoUses = memory.settledFix(for: "wich")
        accept(memory, "wich", as: "witch", times: 1)

        // #then B settles at its third use, not earlier
        XCTAssertNil(afterTwoUses)
        XCTAssertEqual(memory.settledFix(for: "wich"), "witch")
    }

    func test_settledFix_anUndoStaysInTheHistory_whenTheSameFixIsChosenNext() {
        // #given a slip fixed to A twice, the fix undone, then A chosen again
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 2)
        memory.demoteHabit(typo: "teh", fix: "the")

        // #when the undo is followed by A once, and then twice more
        accept(memory, "teh", as: "the", times: 1)
        let afterOne = memory.settledFix(for: "teh")
        accept(memory, "teh", as: "the", times: 2)

        // #then one pick does not erase the undo: the fix is made again after three running
        XCTAssertNil(afterOne)
        XCTAssertEqual(memory.settledFix(for: "teh"), "the")
    }

    func test_demoteHabit_returnsFalseAndAddsNothing_whenSlipHasNoFixesOnRecord() {
        // #given a slip with no fixes on record
        let memory = makeMemory()

        // #when a fix is reported undone
        let wasHabit = memory.demoteHabit(typo: "teh", fix: "the")

        // #then nothing is stored for it
        XCTAssertFalse(wasHabit)
        XCTAssertNil(UserDefaults(suiteName: suite)?.dictionary(forKey: PersonalCorrectionMemory.recentDefaultsKey))
    }

    func test_settledFix_needsThreeRealFixes_afterDemotingAnUnknownSlip() {
        // #given a demote on a slip with no history, then two real fixes
        let memory = makeMemory()
        memory.demoteHabit(typo: "teh", fix: "the")
        accept(memory, "teh", as: "the", times: 2)
        let afterTwo = memory.settledFix(for: "teh")

        // #when the third fix is made
        accept(memory, "teh", as: "the", times: 1)

        // #then the empty demote took no place in the window
        XCTAssertNil(afterTwo)
        XCTAssertEqual(memory.settledFix(for: "teh"), "the")
    }

    func test_settledFix_neverSettlesSlipsOfSixLettersOrMore() {
        // #given a six-letter slip fixed to the same word five times
        let memory = makeMemory()
        accept(memory, "freind", as: "friend", times: 5)

        // #when it is asked about
        let fix = memory.settledFix(for: "freind")

        // #then it stays unsettled
        XCTAssertNil(fix)
    }

    func test_settledFix_settlesSlipsOfFiveLetters() {
        // #given a five-letter slip fixed to the same word three times
        let memory = makeMemory()
        accept(memory, "thier", as: "their", times: 3)

        // #when it is asked about
        let fix = memory.settledFix(for: "thier")

        // #then it is settled
        XCTAssertEqual(fix, "their")
    }

    func test_settledFix_survivesARelaunch() {
        // #given a settled slip written by one memory
        let first = makeMemory()
        accept(first, "teh", as: "the", times: 3)

        // #when a second memory reads the same suite
        let second = makeMemory()

        // #then it gives the same answer
        XCTAssertEqual(second.settledFix(for: "teh"), "the")
    }

    func test_reset_clearsSettledFix() {
        // #given a settled slip
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 3)

        // #when memory is reset
        memory.reset()

        // #then the slip is no longer settled and nothing is stored
        XCTAssertNil(memory.settledFix(for: "teh"))
        XCTAssertNil(UserDefaults(suiteName: suite)?.dictionary(forKey: PersonalCorrectionMemory.recentDefaultsKey))
    }

    func test_reset_fromAFreshInstance_clearsSettledFixForOthersToo() {
        // #given a settled slip written earlier
        accept(makeMemory(), "teh", as: "the", times: 3)

        // #when a fresh instance resets
        let fresh = makeMemory()
        XCTAssertEqual(fresh.settledFix(for: "teh"), "the")
        fresh.reset()

        // #then a third instance sees nothing
        XCTAssertNil(makeMemory().settledFix(for: "teh"))
    }

    func test_acceptedReplacements_areUnchangedByTheOutcomeBookkeeping() {
        // #given a slip fixed to two words
        let memory = makeMemory()
        accept(memory, "wich", as: "which", times: 3)
        accept(memory, "wich", as: "witch", times: 1)

        // #when the lifetime counts are read
        let counts = memory.acceptedReplacements(for: "wich")

        // #then they are plain tallies of every accept
        XCTAssertEqual(counts, ["which": 3, "witch": 1])
    }

    func test_demoteHabit_halvesTheSlipsOtherReadingsToo() {
        // #given a fix made 64 times, and the slip's other readings used 6 times and once
        let memory = makeMemory()
        accept(memory, "wich", as: "which", times: 64)
        accept(memory, "wich", as: "witch", times: 6)
        accept(memory, "wich", as: "wick", times: 1)

        // #when one replacement is reported
        memory.demoteHabit(typo: "wich", fix: "which")

        // #then both sides are halved, so the fix leads by as much as before, and a single
        // use of another word is forgotten
        XCTAssertEqual(memory.acceptedReplacements(for: "wich"), ["which": 32, "witch": 3])
    }

    func test_demoteHabit_halvesACountOfTwentyOrMore() {
        // #given a fix made twenty times
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 20)

        // #when one undo is reported
        let wasHabit = memory.demoteHabit(typo: "teh", fix: "the")

        // #then its count is halved
        XCTAssertTrue(wasHabit)
        XCTAssertEqual(memory.acceptedReplacements(for: "teh")["the"], 10)
    }

    func test_demoteHabit_setsASmallerHabitToTheLeadCount() {
        // #given a fix made four times
        let memory = makeMemory()
        accept(memory, "teh", as: "the", times: 4)

        // #when one undo is reported
        let wasHabit = memory.demoteHabit(typo: "teh", fix: "the")

        // #then its count drops to the lead count
        XCTAssertTrue(wasHabit)
        XCTAssertEqual(memory.acceptedReplacements(for: "teh")["the"], SpellingCandidateRanker.habitLeadCount)
    }

    func test_recordAccepted_removesAKeptWord() {
        // #given a slip the writer chose to keep as typed
        let memory = makeMemory()
        memory.recordKept("teh")
        XCTAssertTrue(memory.isKept("teh"))

        // #when a fix is accepted for it
        memory.recordAccepted(typo: "teh", replacement: "the")

        // #then it is no longer kept
        XCTAssertFalse(memory.isKept("teh"))
    }

    func test_demoteHabit_isFalse_theSecondTimeAFixFromTheCertainMisspellingsTableIsUndone() {
        // #given `dont` made into `don't` thirty times
        let memory = makeMemory()
        accept(memory, "dont", as: "don't", times: 30)

        // #when the writer undoes it, and undoes it again
        let first = memory.demoteHabit(typo: "dont", fix: "don't")
        let second = memory.demoteHabit(typo: "dont", fix: "don't")

        // #then one undo may be a stray key; after two the word is to be kept, as the table would go on making the fix
        XCTAssertTrue(first)
        XCTAssertFalse(second)
    }

    func test_recordReplacedFix_threeTimesInARow_takesAHabitOfAHundredDown() {
        // #given a slip fixed a hundred times to `which` and once to `with`
        let memory = makeMemory()
        accept(memory, "wich", as: "which", times: 100)
        accept(memory, "wich", as: "with", times: 1)

        // #when the writer replaces the fix with `with` three times
        for _ in 0..<3 { memory.recordReplacedFix(typo: "wich", fix: "which", meant: "with") }

        // #then the habit has gone back to leading, and is no longer made for them
        let uses = memory.acceptedReplacements(for: "wich")
        XCTAssertLessThan(uses["which"] ?? 0, SpellingCandidateRanker.habitAutoCount)
    }
}
