import XCTest
@testable import Cotabby

/// The training record's notes (how Cotabby's own machinery behaved around a word) and the habit fields of a decision:
/// their JSON form, and where the export puts them.
@MainActor
final class TrainingNoteTests: XCTestCase {
    private let day = "2026-11-15"
    private var directory: URL!
    private var fileURL: URL { directory.appendingPathComponent("training-log.jsonl") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cotabby-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fullNote() -> TrainingNote {
        var note = TrainingNote(kind: "edit", how: "repaired")
        note.word = "the"
        note.before = "I saw"
        note.what = "fix"
        note.left = 1
        note.keys = 2
        note.after = 120
        note.uses = 4
        note.rival = 1
        return note
    }

    private func throughJSON(_ object: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func line(_ event: TrainingLogEvent, _ order: Int, ms: Int) -> TrainingLogLine {
        TrainingLogLine(event, stamp: .init(run: "a", order: order, milliseconds: ms, day: day, app: nil))
    }

    // MARK: - JSON form

    func test_noteJSON_holdsOnlyEventKindAndHow_whenNothingElseIsSet() {
        // #given a note with only a kind and a code
        let note = TrainingNote(kind: "tap", how: "timeout")

        // #when it is written as JSON
        let json = note.json

        // #then no key stands for an unset field
        XCTAssertEqual(Set(json.keys), ["event", "kind", "how"])
        XCTAssertEqual(json["event"] as? String, "note")
    }

    func test_noteJSON_holdsEveryFieldThatIsSet() {
        // #given a note with every field set
        let json = fullNote().json

        // #then every field has its key
        XCTAssertEqual(
            Set(json.keys),
            ["event", "kind", "how", "word", "before", "what", "left", "keys", "after", "uses", "rival"]
        )
    }

    func test_noteJSON_hasNoKeyForAClockTimeOrDate() {
        // #given a note with every field set
        let keys = Set(fullNote().json.keys)

        // #then nothing in it says when it happened
        XCTAssertTrue(keys.isDisjoint(with: ["day", "date", "time", "timestamp", "ms", "run", "n", "app"]))
    }

    func test_noteFromJSON_roundTripsEveryField() throws {
        // #given a note with every field set, written to JSON text and read back
        let note = fullNote()
        let object = try throughJSON(note.json)

        // #when it is read
        let read = TrainingNote(json: object)

        // #then it is the same note
        XCTAssertEqual(read, note)
    }

    func test_noteFromJSON_isNil_withoutKind() {
        XCTAssertNil(TrainingNote(json: ["event": "note", "how": "landed"]))
    }

    func test_noteFromJSON_isNil_withoutHow() {
        XCTAssertNil(TrainingNote(json: ["event": "note", "kind": "edit"]))
    }

    func test_noteEvent_isSkipped_withoutKindOrHow() {
        XCTAssertNil(TrainingLogEvent(json: ["event": "note", "how": "landed"]))
    }

    func test_logEvent_roundTripsANoteThroughItsJSONForm() throws {
        // #given a note event
        let event = TrainingLogEvent.note(fullNote())

        // #when it is written and read as an event
        let read = TrainingLogEvent(json: try throughJSON(event.json))

        // #then it is the same event
        XCTAssertEqual(read, event)
    }

    func test_logLine_keepsTheStampOfANoteLine() throws {
        // #given a note line with a place in the stream
        let original = TrainingLogLine(
            .note(TrainingNote(kind: "pickMiss", how: "wordGone")),
            stamp: .init(run: "run1", order: 7, milliseconds: 450, day: day, app: "com.example.notes")
        )

        // #when it is written and read back
        let read = TrainingLogLine(json: try throughJSON(original.json))

        // #then the stamp is kept
        XCTAssertEqual(read?.stamp, original.stamp)
        XCTAssertEqual(read, original)
    }

    func test_unknownEventName_isStillSkipped() {
        XCTAssertNil(TrainingLogEvent(json: ["event": "somethingNewer", "kind": "edit", "how": "landed"]))
        XCTAssertNil(TrainingLogLine(json: ["event": "somethingNewer", "run": "a", "n": 1, "ms": 0]))
    }

    // MARK: - Export

    func test_editAndPickMissNotes_areStepsOfTheirSentence_inOrder() throws {
        // #given two notes recorded while a sentence was typed, then the sentence
        var edit = TrainingNote(kind: "edit", how: "repaired")
        edit.word = "go"
        edit.before = "I want to"
        edit.what = "pick"
        edit.left = 1
        edit.keys = 2
        edit.after = 80
        var miss = TrainingNote(kind: "pickMiss", how: "fieldChanged")
        miss.word = "now"
        miss.before = "I want to go home"
        let lines = [
            line(.note(edit), 1, ms: 100),
            line(.note(miss), 2, ms: 400),
            line(.sentence(text: "I want to go home now.", day: day), 3, ms: 900)
        ]

        // #when the examples are built
        let examples = TrainingExampleBuilder.examples(fromLines: lines)
        let steps = try XCTUnwrap(examples.first?.steps)

        // #then one sentence holds both, in order, timed from the first
        XCTAssertEqual(examples.count, 1)
        XCTAssertEqual(steps.map(\.kind), ["edit", "pickMiss"])
        XCTAssertEqual(steps.map(\.ms), [0, 300])
        XCTAssertEqual(steps[0].how, "repaired")
        XCTAssertEqual(steps[0].what, "pick")
        XCTAssertEqual(steps[0].left, 1)
        XCTAssertEqual(steps[0].keys, 2)
        XCTAssertEqual(steps[0].after, 80)
        XCTAssertEqual(steps[0].word, "go")
        XCTAssertEqual(steps[0].before, "I want to")
        XCTAssertEqual(steps[1].how, "fieldChanged")
        XCTAssertEqual(steps[1].word, "now")
        XCTAssertEqual(steps[1].before, "I want to go home")
    }

    func test_noteStep_leavesOutAnEmptyWordAndBefore() throws {
        // #given a note with a word but no sentence so far, placed by its word
        var note = TrainingNote(kind: "myWords", how: "offered")
        note.word = "home"
        let lines = [
            line(.note(note), 1, ms: 0),
            line(.sentence(text: "Home is where I go.", day: day), 2, ms: 500)
        ]

        // #when the examples are built
        let step = try XCTUnwrap(TrainingExampleBuilder.examples(fromLines: lines).first?.steps?.first)

        // #then the step has no before, and the word
        XCTAssertNil(step.before)
        XCTAssertEqual(step.word, "home")
    }

    func test_noteWithNoWordAndNoBefore_isItsOwnExample_andLeavesTheSentenceAlone() throws {
        // #given a tap note with nothing to place it by, and a sentence
        let lines = [
            line(.note(TrainingNote(kind: "tap", how: "timeout")), 1, ms: 0),
            line(.sentence(text: "I want to go home now.", day: day), 2, ms: 500)
        ]

        // #when the examples are built
        let examples = TrainingExampleBuilder.examples(fromLines: lines)

        // #then the sentence has no steps and the note stands alone
        XCTAssertEqual(examples.count, 2)
        let sentence = try XCTUnwrap(examples.first { $0.scope == "sentence" })
        XCTAssertNil(sentence.steps)
        let note = try XCTUnwrap(examples.first { $0.scope == "note" })
        XCTAssertEqual(note.steps?.map(\.kind), ["tap"])
        XCTAssertEqual(note.steps?.first?.how, "timeout")
    }

    func test_noteWithNoSentenceAtAll_doesNotMakeTheExportFail() {
        // #given only a myWords note
        let lines = [line(.note(TrainingNote(kind: "myWords", how: "declined")), 1, ms: 0)]

        // #when the examples are built
        let examples = TrainingExampleBuilder.examples(fromLines: lines)

        // #then it is one example of its own
        XCTAssertEqual(examples.map(\.scope), ["note"])
        XCTAssertEqual(examples.first?.steps?.first?.kind, "myWords")
    }

    // MARK: - Decision habit fields

    private func decisionWithHabit() -> SpellingDecisionRecord {
        var record = SpellingDecisionRecord(
            typed: "teh", action: "fixed", candidates: [.init(term: "the", score: 1.5)], confidence: 0.9, before: "I want"
        )
        record.habit = "settled"
        record.uses = 4
        record.rival = 1
        record.midWord = true
        return record
    }

    func test_decisionWithHabit_roundTripsThroughJSON() throws {
        // #given a decision with the habit fields set
        let event = TrainingLogEvent.decision(decisionWithHabit())

        // #when it is written and read back
        let read = TrainingLogEvent(json: try throughJSON(event.json))

        // #then nothing is lost
        XCTAssertEqual(read, event)
    }

    func test_decisionJSON_leavesOutMidWord_whenFalse() {
        // #given a decision judged at the space
        var record = decisionWithHabit()
        record.midWord = false

        // #then there is no midWord key, and the habit keys stay
        let json = TrainingLogEvent.decision(record).json
        XCTAssertNil(json["midWord"])
        XCTAssertEqual(json["habit"] as? String, "settled")
    }

    func test_decision_keepsHowWellTheFixFitTheSentence() throws {
        // #given a decision the sentence was asked about
        var record = SpellingDecisionRecord(typed: "tvble", action: "fixed", candidates: [], confidence: 0.8, before: "for that")
        record.fit = 0.997

        // #when it is written and read back
        let data = try JSONSerialization.data(withJSONObject: TrainingLogEvent.decision(record).json)
        let read = try XCTUnwrap(TrainingLogEvent(json: try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])))

        // #then the number is there
        XCTAssertEqual(read, .decision(record))
    }

    func test_oldDecisionLine_withoutHabitKeys_stillDecodes() {
        // #given a decision line written before the habit fields existed
        let json: [String: Any] = [
            "event": "decision", "typed": "teh", "action": "fixed", "before": "I want",
            "candidates": [["term": "the", "score": 1.5]]
        ]

        // #when it is read
        let event = TrainingLogEvent(json: json)

        // #then the habit fields are empty
        guard case let .decision(record)? = event else { return XCTFail("not a decision: \(String(describing: event))") }
        XCTAssertNil(record.habit)
        XCTAssertNil(record.uses)
        XCTAssertNil(record.rival)
        XCTAssertFalse(record.midWord)
    }

    func test_exportedDecisionStep_carriesHabitUsesRivalAndMidWord() throws {
        // #given a decision with the habit fields, then its sentence
        let lines = [
            line(.decision(decisionWithHabit()), 1, ms: 0),
            line(.sentence(text: "I want the cat.", day: day), 2, ms: 500)
        ]

        // #when the examples are built
        let step = try XCTUnwrap(TrainingExampleBuilder.examples(fromLines: lines).first?.steps?.first)

        // #then the step shows them
        XCTAssertEqual(step.kind, "decision")
        XCTAssertEqual(step.habit, "settled")
        XCTAssertEqual(step.uses, 4)
        XCTAssertEqual(step.rival, 1)
        XCTAssertEqual(step.midWord, true)
    }

    func test_exportedDecisionStep_hasNoMidWord_whenItWasJudgedAtTheSpace() throws {
        // #given a decision judged at the space
        var record = decisionWithHabit()
        record.midWord = false
        let lines = [
            line(.decision(record), 1, ms: 0),
            line(.sentence(text: "I want the cat.", day: day), 2, ms: 500)
        ]

        // #when the examples are built
        let step = try XCTUnwrap(TrainingExampleBuilder.examples(fromLines: lines).first?.steps?.first)

        // #then midWord is absent, not false
        XCTAssertNil(step.midWord)
    }

    // MARK: - The file

    func test_logNote_writesALineThatReadsBackAsTheNote() throws {
        // #given a log that is on, against a temporary file
        let log = TrainingLog(
            fileURL: fileURL, isEnabled: { true }, today: { Date(timeIntervalSince1970: 1_794_700_800) }
        )
        var note = TrainingNote(kind: "edit", how: "landed")
        note.word = "go"
        note.before = "I want to"
        note.what = "pick"

        // #when the note is recorded
        log.note(note)

        // #then the file holds one line that reads back as the note
        let lines = try String(contentsOf: fileURL, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        XCTAssertEqual(TrainingLogLine(json: object)?.event, .note(note))
    }

    func test_logNote_writesNothing_whenSwitchedOff() {
        // #given a log that is off
        let log = TrainingLog(fileURL: fileURL, isEnabled: { false })

        // #when a note is recorded
        log.note(TrainingNote(kind: "tap", how: "timeout"))

        // #then no file exists
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }
}
