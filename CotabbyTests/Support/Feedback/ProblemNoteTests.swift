import XCTest
@testable import Cotabby

final class ProblemNoteTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    func test_recentActivity_countsOnlyWhatIsRecentAndTheSlowestOfEach() {
        // #given a slow strip a minute ago, and two since
        var activity = RecentActivity()
        activity.add(.strip(strip(read: 900)), at: 10 * second)
        activity.add(.strip(strip(read: 40)), at: 65 * second)
        activity.add(.strip(strip(read: 180)), at: 68 * second)
        activity.add(.note(TrainingNote(kind: "noStrip", how: "never drawn")), at: 69 * second)

        // #when the last half minute is summed up
        let summary = activity.summary(at: 70 * second)

        // #then the old one is not in it
        XCTAssertEqual(summary.strips, 2)
        XCTAssertEqual(summary.slowestRead, 180)
        XCTAssertEqual(summary.troubles, ["noStrip: never drawn"])
    }

    func test_recentActivity_justAfterTheMacStarted_doesNotUnderflow() {
        XCTAssertEqual(RecentActivity().summary(at: 5), .init())
    }

    func test_hint_showsOnlyForAWriterWhoWasJustTypingHere() {
        func shows(_ seconds: Double?, sameApp: Bool = true, panel: Bool = false, secure: Bool = false) -> Bool {
            FeedbackHint.shouldShow(
                secondsSinceLastLetter: seconds, isSameAppAsLastLetter: sameApp, isPanelUp: panel, isSecureField: secure
            )
        }
        XCTAssertTrue(shows(3))
        XCTAssertFalse(shows(nil))
        XCTAssertFalse(shows(90))
        XCTAssertFalse(shows(3, sameApp: false))
        XCTAssertFalse(shows(3, panel: true))
        XCTAssertFalse(shows(3, secure: true))
    }

    func test_moment_ofAPasswordField_holdsNoText() {
        // #given a password field Cotabby could read
        let context = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "hunter2", isSecure: true)
        let snapshot = FocusSnapshot(applicationName: "App", bundleIdentifier: "com.example.app",
                                     capability: .blocked("Secure field"), context: context)

        // #when a note is begun there
        let moment = ProblemNote.Moment(snapshot: snapshot, app: "com.example.app", shown: [], reason: nil, recent: .init())

        // #then only that it was one is kept
        XCTAssertNil(moment.before)
        XCTAssertNil(moment.after)
        XCTAssertNil(moment.textLength)
        XCTAssertEqual(moment.status, "Secure field")
    }

    func test_moment_belowALongPaste_keepsItsEndAndSaysHowMuchThereWas() {
        // #given the caret below twelve thousand characters
        let text = String(repeating: "{\"id\": 1},\n", count: 1_100) + "now I tpye"
        let context = CotabbyTestFixtures.focusedInputSnapshot(precedingText: text)
        let snapshot = FocusSnapshot(applicationName: "App", bundleIdentifier: "com.example.app", capability: .supported, context: context)

        let moment = ProblemNote.Moment(
            snapshot: snapshot, app: "com.example.app", shown: [], reason: "inside a code block", recent: .init()
        )

        // #then the end is kept, code and all
        XCTAssertEqual(moment.before?.count, ProblemNote.mostBefore)
        XCTAssertTrue(moment.before?.hasSuffix("now I tpye") ?? false)
        XCTAssertEqual(moment.textLength, text.count)
        XCTAssertEqual(moment.status, "inside a code block")
    }

    func test_export_putsTheNoteInARowOfItsOwn_andLeavesTheSentencesAlone() throws {
        // #given a note between two lines of the record
        let note = ProblemNote(kind: .noWords, text: " nothing came up ",
                               moment: .init(before: "a \"quoted\"\nline", app: "com.example.app"))
        let written = try JSONSerialization.data(withJSONObject: TrainingLogEvent.problem(note).json)
        let read = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let lines = [try XCTUnwrap(TrainingLogLine(json: read))]

        let examples = TrainingExampleBuilder.examples(fromLines: lines)

        // #then it comes out whole, trimmed, as a problem
        XCTAssertEqual(examples.count, 1)
        XCTAssertEqual(examples.first?.scope, "problem")
        XCTAssertEqual(examples.first?.problem, note)
        XCTAssertEqual(examples.first?.problem?.text, "nothing came up")
    }

    private func strip(read: Int) -> StripUse {
        var use = StripUse(before: "a ", word: "word", shownFirst: ["word"], shownLast: ["word"], lettersTyped: 4, pickedSlot: nil)
        use.draws = [.init(typed: "", shown: ["word"])]
        use.timing = .init(read: read)
        return use
    }

    func test_noteWrittenBeforeANoteCouldHaveSeveralKinds_readsBackWithItsOne() throws {
        // #given a note as the record kept it before there was a list of kinds
        let recent = #""recent":{"strips":0,"fixes":0,"offers":0,"slowestRead":0,"slowestStrip":0,"slowestModel":0,"troubles":[]}"#
        let line = #"{"id":"a","kind":"slow","text":"slow","moment":{"status":"","shown":[],"# + recent + "}}"

        // #when it is read
        let note = try JSONDecoder().decode(ProblemNote.self, from: Data(line.utf8))

        // #then its one kind is all it is about
        XCTAssertEqual(note.allKinds, [.slow])
    }
}
