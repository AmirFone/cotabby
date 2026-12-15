import XCTest
@testable import Cotabby

/// The opt-in training record's promises, as a writer meets them over a day of typing: off until
/// switched on, only finished sentences that were left standing, no clock times, and nothing of an
/// address or a username kept as prose. Each test drives the real pieces that feed the record
/// (`StripUseTracker`, `WordPredictionController`, `MyWords`, `MyWordsOfferPanelController`) into a
/// real `TrainingLog` on a temporary file, and reads back what reached the disk.
@MainActor
final class TrainingRecordPrivacyScenarioTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL { directory.appendingPathComponent("training-log.jsonl") }
    private var retained: [AnyObject] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cotabby-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        retained = []
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Off until switched on

    func test_recordNeverSwitchedOn_aDayOfTypingFixingAndPickingLeavesNoFile() {
        // #given a Mac where the writer never touched the training record's switch
        let suiteName = "cotabby.test.training-privacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let log = TrainingLog(fileURL: fileURL, isEnabled: { defaults.bool(forKey: TrainingLog.enabledDefaultsKey) })

        // #when every kind of event the typing path reports arrives
        log.noteSentence("I saw the cat today.", textBefore: "Morning all. I saw the cat today.", app: "com.test.chat")
        log.noteDecision(SpellingDecisionRecord(typed: "teh", action: "fixed", candidates: [], confidence: 0.9, before: "I saw"))
        log.noteStrip(StripUse(
            before: "I want to", word: "go", shownFirst: ["go", "be"], shownLast: ["go"], lettersTyped: 1, pickedSlot: 0
        ))
        log.note(TrainingNote(kind: "edit", how: "notLanded"))
        log.note(TrainingNote(kind: "myWords", how: "neverSuggest"))
        log.noteSentencePass("I saw teh cat.", words: [SentencePassWord(typed: "teh", written: "the", probability: 0.9, action: "fixed")])
        log.noteWord(.picked, typed: "abuot", final: "about", offered: nil, before: "Ask them")
        log.noteSentenceFix(original: "I saw teh cat.", corrected: "I saw the cat.", kept: true)

        // #then nothing reached the disk
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: - Addresses and usernames are never prose

    func test_writerTypesAWordWhileTheStripOffersTheirListedAddress_theAddressIsNotSaved() throws {
        // #given the writer's own address on their word list, which the strip offers from three letters
        let myWords = makeMyWords()
        myWords.add(sampleAddress)
        var sources = NextWordPredictor.Sources(
            model: NextWordModelFixture.make(["": (10, [("the", 5)])]), completions: { _, _ in [] }, personal: { _ in nil }
        )
        sources.recentWords = { myWords.token(startingWith: $0).map { [$0] } ?? [] }
        let shown = NextWordPredictor.withRecentWordFirst(["sample", "same"], prefix: "sam", written: nil, sources: sources)
        XCTAssertEqual(shown.first, sampleAddress, "precondition: the strip offers the listed address")
        let log = makeLog()

        // #when they type "sample" past it and the strip hears the word is finished
        var tracker = StripUseTracker()
        _ = tracker.shown(["here", "is"], for: "Here is a ")
        _ = tracker.shown(shown, for: "Here is a sam")
        let use = try XCTUnwrap(tracker.typed("Here is a sample "))
        log.noteStrip(use)

        // #then the strip line does not hold the address
        XCTAssertFalse(recorded().contains("example.com"), recorded())
    }

    /// The record's promise (FORK.md, "Training data"; `TrainingLog.isProse`) keeps out sentences
    /// with a web address, an email address or code, and every word recorded inside them. A
    /// username is none of those: it is a word of the sentence, saved as the sentence is.
    func test_writerPicksTheirListedUsernameFromTheStrip_theStripLineIsSavedLikeTheSentenceAroundIt() {
        // #given a username the writer put on their word list, offered first after three letters
        let log = makeLog()
        var tracker = StripUseTracker()
        _ = tracker.shown(["the", "a"], for: "Please send it to ")

        // #when they press Tab on it after "sam"
        let use = tracker.picked(slot: 0, word: "sam_rivera", shown: ["sam_rivera", "same"], textBefore: "Please send it to sam")
        log.noteStrip(use)

        // #then the pick is in the record, as `Please send it to sam_rivera.` would be
        XCTAssertTrue(recorded().contains(#""word":"sam_rivera""#), recorded())
    }

    func test_writerPicksTheirListedAddressFromTheStrip_nothingOfTheAddressIsSaved() {
        // #given the writer's address on their word list, offered first after three letters
        let log = makeLog()
        var tracker = StripUseTracker()
        _ = tracker.shown(["the", "a"], for: "Please send it to ")

        // #when they press Tab on it after "sam"
        let use = tracker.picked(slot: 0, word: sampleAddress, shown: [sampleAddress, "same"], textBefore: "Please send it to sam")
        log.noteStrip(use)

        // #then the line is kept out, like the sentence holding the address would be
        XCTAssertFalse(recorded().contains("example"), recorded())
    }

    func test_chatLineMentioningAColleaguesHandle_isSavedAsTheSentenceItIs() {
        // #given a record that is on, in a chat where a colleague is mentioned by handle
        let log = makeLog()

        // #when the line is finished and left standing
        log.noteSentence("Thanks @sam_rivera for the quick review today.", app: "com.test.chat")

        // #then it is saved: a handle without a dot is no address, and the record promises each
        // finished sentence but those with an address, a link or code
        XCTAssertTrue(recorded().contains("Thanks @sam_rivera for the quick review today."), recorded())
    }

    func test_chatLineMentioningAColleaguesAddress_isNotSaved() {
        // #given a record that is on
        let log = makeLog()

        // #when a line holding an email address is finished and left standing
        log.noteSentence("Thanks \(sampleAddress) for the quick review today.", app: "com.test.chat")

        // #then nothing of it is in the file
        XCTAssertFalse(recorded().contains("example"), recorded())
    }

    func test_barFixInsideAWebAddressThatTheSlowAppNeverApplied_leavesNothingInTheRecord() {
        // #given the spelling bar typed `receive ` over `recieve ` inside a path in a slow browser field
        let rig = makeController(precedingText: "Open example.com/docs/recieve ")
        let log = makeLog()
        rig.controller.onNote = { log.note($0) }
        rig.note("Open example.com/docs/recieve ")
        let edit = PickLeftover.Pick(stem: "Open example.com/docs/", prefix: "recieve ", typed: "receive ")
        rig.controller.notePickTyped(expectedText: "Open example.com/docs/receive ", addedSpace: false, edit: edit)
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))

        // #when the field is read and still shows the old word
        rig.note("Open example.com/docs/recieve ")

        // #then the `notLanded` note is kept out with the address it sits in
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), recorded())
    }

    /// The edit note carries the sentence so far, as the strip and decision lines do: a handle
    /// in it is kept like any word of a sentence the record would save (see the handle test above).
    func test_barFixRightAfterAHandleThatTheSlowAppNeverApplied_isRecordedWithTheSentenceSoFar() {
        // #given the spelling bar typed `about ` over `abuot ` right after a mention, in a slow chat app
        let rig = makeController(precedingText: "Ask @sam_rivera abuot ")
        let log = makeLog()
        rig.controller.onNote = { log.note($0) }
        rig.note("Ask @sam_rivera abuot ")
        let edit = PickLeftover.Pick(stem: "Ask @sam_rivera ", prefix: "abuot ", typed: "about ")
        rig.controller.notePickTyped(expectedText: "Ask @sam_rivera about ", addedSpace: false, edit: edit)
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))

        // #when the field is read and still shows the slip
        rig.note("Ask @sam_rivera abuot ")

        // #then the note of the edit is in the record, placed by the text before the word
        XCTAssertTrue(recorded().contains(#""before":"Ask @sam_rivera""#), recorded())
    }

    // MARK: - Word-list notes

    func test_offerToListAnAddressTypedOften_isRecordedByItsOutline() {
        // #given the word-list offer wired to the record, as the app wires it
        let offer = MyWordsOfferPanelController(myWords: makeMyWords(), secondsShown: 60)
        addTeardownBlock { offer.hide() }
        let log = makeLog()
        offer.onNote = { log.note($0) }

        // #when the writer types their address four times one day and once the next
        (0..<4).forEach { _ in offer.noteUse(of: sampleAddress, onDay: "2026-12-11", caretRect: nil) }
        offer.noteUse(of: sampleAddress, onDay: "2026-12-12", caretRect: nil)

        // #then the offer is in the record, by the outline its note was given
        XCTAssertTrue(recorded().contains(#""word":"a.a@a.a""#), "offer note missing: \(recorded())")
    }

    func test_dontSuggestOnAStripWord_recordsOnlyTheChoiceCode() throws {
        // #given a record that is on, with the app saved
        let log = makeLog()
        log.currentApp = { "com.test.notes" }

        // #when the writer takes a word off the strip with Don't Suggest (the note the app writes)
        log.note(TrainingNote(kind: "myWords", how: "neverSuggest"))

        // #then the line holds the fixed code and its stamp, and no word, text or clock time
        let line = try XCTUnwrap(recordedLines().first)
        XCTAssertEqual(Set(line.keys), ["event", "kind", "how", "run", "n", "ms", "day", "app"], "\(line)")
    }

    // MARK: - Finished sentences only

    func test_sentenceFixedByHandBeforeItSettled_isNeverSavedWithTheSlip() {
        // #given a sentence finished with a slip, the record listening for settled sentences
        let rig = makeController(precedingText: "", learnDelay: 0.2)
        let log = makeLog()
        rig.controller.onSentenceSettled = { log.noteSentence($0, textBefore: $1) }
        rig.focus.setPrecedingText("I saw teh cat today. ")
        rig.note("I saw teh cat today. ")

        // #when the writer goes back and fixes the word before the sentence settles
        rig.focus.setPrecedingText("I saw the cat today. ")
        rig.note("I saw the cat today. ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        // #then the sentence with the slip, no longer in the field, is not in the record
        XCTAssertFalse(recorded().contains("teh cat"), recorded())
    }

    func test_addressTypedInAChat_isRecordedOnlyAsItsOutlineAndLength() {
        // #given a record that is on
        let log = makeLog()

        // #when the writer finishes their address and the token note is written as the app writes it
        var note = TrainingNote(kind: "token", how: RecentWords.shape(of: sampleAddress))
        note.keys = sampleAddress.count
        log.note(note)

        // #then the outline is there and the address is not
        XCTAssertTrue(recorded().contains("a.a@a.a") && !recorded().contains("example"), recorded())
    }

    // MARK: - Helpers

    private func makeLog() -> TrainingLog {
        let log = TrainingLog(
            fileURL: fileURL, isEnabled: { true }, today: { Date(timeIntervalSince1970: 1_794_700_800) },
            savesContext: { true }, savesApp: { true }
        )
        retained.append(log)
        return log
    }

    private func makeMyWords() -> MyWords {
        let suiteName = "cotabby.test.training-privacy.words.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return MyWords(defaults: defaults)
    }

    private func recorded() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    private func recordedLines() -> [[String: Any]] {
        recorded().split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    private struct Rig {
        let controller: WordPredictionController
        let focus: StripFocus

        @MainActor
        func note(_ text: String) {
            controller.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1)
        }
    }

    private func makeController(precedingText: String, learnDelay: TimeInterval = 0) -> Rig {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)])
        ])
        let sources = NextWordPredictor.Sources(model: model, completions: { _, _ in [] }, personal: { _ in nil })
        let panel = RecordingStripPanel()
        let focus = StripFocus(precedingText: precedingText)
        let inserter = RigInserter()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { _ in },
            learnDelay: learnDelay,
            languageModelWait: 0.03,
            heldKeyQuiet: 0.04
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter] as [AnyObject])
        return Rig(controller: controller, focus: focus)
    }
}
