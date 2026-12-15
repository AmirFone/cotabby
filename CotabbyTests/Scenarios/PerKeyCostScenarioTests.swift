import CoreGraphics
import Foundation
import XCTest
@preconcurrency @testable import Cotabby

/// What one key costs on a long field: a chat message or a document of 8,192 UTF-16 units before
/// the caret, the most a field read keeps (`FocusSnapshotResolver.focusedTextContextWindowUTF16`).
///
/// Every check here times the work Cotabby does on the main thread for a key or a read, on the
/// same scenario typed into a long field, and holds it to a ceiling well above what code that
/// reads only the end of the text needs (a few tenths of a millisecond in this Debug build) and
/// well below what a writer notices once their Mac (about three times slower than this one) has
/// paid it. A ceiling only trips when something walks the whole text on every key or every
/// finished word. Medians, so one stall of the test machine does not count.
///
/// The numbers measured are printed with each assertion message.
@MainActor
final class PerKeyCostScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    // MARK: - The word strip, key by key

    func test_typingFastAtTheEndOfALongMessageWithNoFullStops_eachKeyCostsUnderAMillisecond() {
        // #given a chat message of 8,192 units written without a full stop or a line break
        let message = Self.runOnMessage(units: 8_192)

        // #when the next words are typed one key at a time, each key followed by its read
        let milliseconds = medianKeyCost(typing: "we can share the notes ", after: message)

        // #then the strip's work per key stays under a millisecond (about 0.3 ms after a short message)
        XCTAssertLessThan(milliseconds, 1.0, "a key at the end of a long message without full stops took \(milliseconds) ms")
    }

    func test_goingBackToFixAWord_inALongDocument_eachKeyCostsUnderAMillisecond() {
        // #given a long document with ordinary sentences and a curled apostrophe near its top
        let document = Self.document(units: 8_192)

        // #when a slip is typed, three letters are deleted, and the word is typed again
        let milliseconds = medianKeyCost(typing: "we shre\u{8}\u{8}\u{8}share the notes ", after: document)

        // #then each key, Delete included, costs well under a millisecond
        XCTAssertLessThan(milliseconds, 1.0, "a key while fixing a word in a long document took \(milliseconds) ms")
    }

    func test_aChromiumFieldReadHandedOverAsItCame_withANonBreakingSpace_costsUnderAMillisecondARead() {
        // #given a long document, and an app that reports the space just typed as U+00A0 in a
        // bridged CFString read
        let document = Self.document(units: 8_192)

        // #when the writer types on and each read arrives as that raw string
        let milliseconds = medianKeyCost(typing: "we can share the notes ", after: document, readsArriveBridged: true)

        // #then a read that is not native still costs under a millisecond
        XCTAssertLessThan(milliseconds, 1.0, "a key with a raw bridged read took \(milliseconds) ms")
    }

    // MARK: - The strip's record of each word

    func test_finishingAWordAtTheEndOfALongMessageWithNoFullStops_isRecordedInAFifthOfAMillisecond() {
        // #given the strip's record for a word being typed at the end of a long message
        let message = Self.runOnMessage(units: 8_192)
        var tracker = StripUseTracker()
        _ = tracker.shown(["share", "shared"], for: message + "we sha")

        // #when the word is finished with a space
        let finished = message + "we share "
        let milliseconds = Self.medianMilliseconds {
            var copy = tracker
            _ = copy.typed(finished)
        }

        // #then closing its record does not walk the whole message (0.03 ms after a short one)
        XCTAssertLessThan(milliseconds, 0.2, "closing the record of a finished word took \(milliseconds) ms")
    }

    func test_aLetterReadFromABridgedLongField_isFollowedByTheStripRecordInHalfAMillisecond() {
        // #given the strip's record for a word, and a long field read as a bridged UTF-16 string
        let document = Self.document(units: 8_192)
        var tracker = StripUseTracker()
        _ = tracker.shown(["share"], for: Self.bridged(document + "we sha"))
        let read = Self.bridged(document + "we shar")

        // #when the next letter's read reaches it
        let milliseconds = Self.medianMilliseconds {
            var copy = tracker
            _ = copy.typed(read)
        }

        // #then a letter in the middle of a word costs next to nothing
        XCTAssertLessThan(milliseconds, 0.5, "a letter's read in the strip record took \(milliseconds) ms")
    }

    // MARK: - Recent tokens and the field read

    func test_aUsernameEndedByANonBreakingSpace_inABridgedLongRead_isFoundInAFifthOfAMillisecond() {
        // #given two bridged reads of a long field, before and after a username's ending space
        let document = Self.document(units: 8_192 - 12)
        let before = Self.bridged(document + "sam_rivera"), now = Self.bridged(document + "sam_rivera\u{00A0}")

        // #when the token check runs, as it does on every believed read
        let milliseconds = Self.medianMilliseconds { _ = RecentWords.tokenFinished(before: before, now: now) }

        // #then it reads only the end of the field
        XCTAssertLessThan(milliseconds, 0.2, "the finished-token check took \(milliseconds) ms")
    }

    func test_cuttingTheCaretWindowOutOfALongBridgedRead_takesUnderAFifthOfAMillisecond() {
        // #given a read longer than the window, bridged from UTF-16, ending in a non-breaking space
        let read = Self.bridged(Self.document(units: 12_000) + "\u{00A0}")
        let caret = NSRange(location: (read as NSString).length, length: 0)

        // #when the window around the caret is cut, as on every capture
        let milliseconds = Self.medianMilliseconds { _ = FocusSnapshotResolver.caretTextWindow(text: read, selection: caret) }

        // #then the cut is one native copy of the window
        XCTAssertLessThan(milliseconds, 0.2, "cutting the caret window took \(milliseconds) ms")
    }

    // MARK: - The spelling gate

    func test_gatheringTheTypoGateInputs_forALetterInALongMessage_takesUnderHalfAMillisecond() throws {
        // #given the spelling engine, and a word being typed at the end of a long message
        let dependencies = try Self.spellingDependencies()
        let text = Self.runOnMessage(units: 8_192) + "we rec"

        // #when the gate's inputs are gathered, as on every key
        let milliseconds = Self.medianMilliseconds { _ = TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "") }

        // #then gathering them reads only the end of the text
        XCTAssertLessThan(milliseconds, 0.5, "gathering the gate's inputs took \(milliseconds) ms")
    }

    func test_aSlipFinishedAtTheEndOfALongMessageWithNoFullStops_isJudgedInUnderTenMilliseconds() throws {
        // #given the spelling engine with the sentence model, and a slip finished with a space at
        // the end of a long message (the same slip after a short message is judged in about 4 ms)
        let dependencies = try Self.spellingDependencies()
        let text = Self.runOnMessage(units: 8_192) + "we recieve "

        // #when the gate decides what to do with it
        let milliseconds = Self.medianMilliseconds(runs: 11) {
            _ = TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "").decide(settings: Self.autoFix)
        }

        // #then the decision costs about what it costs after a short message
        XCTAssertLessThan(milliseconds, 10, "judging a slip at the end of a long message took \(milliseconds) ms")
    }

    func test_aLowercaseWordAfterAFullStop_inALongDocument_isGivenItsCapitalInUnderThreeMilliseconds() throws {
        // #given the spelling engine, and a sentence begun without its capital at the end of a
        // long document
        let dependencies = try Self.spellingDependencies()
        let text = Self.document(units: 8_192) + "we "

        // #when the gate decides on the finished word
        let milliseconds = Self.medianMilliseconds(runs: 11) {
            _ = TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "").decide(settings: Self.autoFix)
        }

        // #then asking whether it starts a sentence does not read the whole document (0.1 ms for
        // the same word after a short one)
        XCTAssertLessThan(milliseconds, 3, "capitalizing a word at the end of a long document took \(milliseconds) ms")
    }

    // MARK: - Fields

    /// A chat message the writer types without a full stop, question mark or line break.
    static func runOnMessage(units: Int) -> String {
        text(units: units, from: "and then we talked about the plan for next week ")
    }

    /// A document of ordinary sentences, with a curled apostrophe near its top so it is not ASCII.
    static func document(units: Int) -> String {
        text(units: units, from: "It didn\u{2019}t rain. We shipped the report on time and moved on. ")
    }

    /// The last `units` UTF-16 units of `sentence` repeated: cut at the front, so the text ends
    /// exactly as `sentence` does, at a word's space.
    private static func text(units: Int, from sentence: String) -> String {
        var text = sentence
        while text.utf16.count < units { text += sentence }
        let cut = text.utf16.index(text.utf16.endIndex, offsetBy: -units)
        return String(text[cut...])
    }

    /// The text as Accessibility hands it over: a UTF-16 `CFString`, seen by Swift as a lazily
    /// bridged `NSString`.
    static func bridged(_ text: String) -> String {
        let units = Array(text.utf16)
        let cfString = CFStringCreateWithCharacters(nil, units, units.count) as NSString
        return cfString.substring(to: cfString.length)
    }

    // MARK: - Timing

    /// The middle of `runs` timings of `work`, in milliseconds.
    static func medianMilliseconds(runs: Int = 41, _ work: () -> Void) -> Double {
        var timings: [Double] = []
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            work()
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        let median = timings.sorted()[runs / 2]
        print("PERF median \(median) ms")
        return median
    }

    /// Types `keys` after `field` (U+0008 is Delete), the controller hearing each key and then
    /// the read that shows it, and returns the median cost of one key and its read. With
    /// `readsArriveBridged`, each read is a bridged UTF-16 string whose last space is U+00A0;
    /// otherwise a fresh native copy, as `FocusSnapshotResolver.caretTextWindow` makes for every read.
    private func medianKeyCost(typing keys: String, after field: String, readsArriveBridged: Bool = false) -> Double {
        let harness = makeHarness(precedingText: field)
        harness.note(field)
        var text = field
        var timings: [Double] = []
        for character in keys {
            let isDelete = character == "\u{8}"
            if isDelete { text.removeLast() } else { text.append(character) }
            let key = isDelete ? Self.delete : Self.typed(String(character), keyCode: character == " " ? 49 : 0)
            let read = readsArriveBridged
                ? Self.bridged(text.hasSuffix(" ") ? String(text.dropLast()) + "\u{00A0}" : text)
                : String(text.unicodeScalars.map(Character.init))
            harness.focus.setPrecedingText(read)
            let start = DispatchTime.now().uptimeNanoseconds
            _ = harness.controller.observe(key)
            harness.note(read)
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        let median = timings.sorted()[timings.count / 2]
        print("PERF key median \(median) ms, slowest \(timings.max() ?? 0) ms")
        return median
    }

    private static let delete = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])

    private static func typed(_ characters: String, keyCode: CGKeyCode) -> CapturedInputEvent {
        CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: characters, flags: [])
    }

    // MARK: - Rigs

    private func makeHarness(precedingText: String) -> WordPredictionControllerTests.Harness {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
            "we": (40, [("can", 30), ("will", 5)]),
            "the": (30, [("notes", 12), ("plan", 8), ("report", 4)])
        ])
        let dictionary: Set<String> = ["share", "shared", "shipped", "notes", "note", "can", "cannot", "the", "then", "we", "week"]
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { prefix, limit in Array(dictionary.filter { $0.hasPrefix(prefix) }.sorted().prefix(limit)) },
            personal: { _ in nil },
            languageModel: { _ in nil }
        )
        sources.generalCount = { dictionary.contains($0) ? 1 : 0 }
        let panel = RecordingStripPanel()
        let focus = StripFocus(precedingText: precedingText)
        let inserter = RigInserter()
        let learned = LearnedSentences()
        let counter = StripCommitCounter()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { learned.values.append($0) },
            learnDelay: 0,
            languageModelWait: 0.03,
            heldKeyQuiet: 0.04
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned, counter] as [AnyObject])
        return WordPredictionControllerTests.Harness(
            controller: controller, panel: panel, focus: focus, inserter: inserter, learned: learned, commitCounter: counter
        )
    }

    private static let autoFix = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)

    /// Building the 82k-word index takes a few seconds, so every test shares one.
    private static var sharedCorrector: SymSpellCorrector?
    private static var sharedRig: CoordinatorRig?

    /// The app's spelling engine as the coordinator builds it: the bundled dictionary, the n-gram
    /// sentence model and the trained judges.
    private static func spellingDependencies() throws -> SpellingEngineDependencies {
        if let sharedRig { return sharedRig.coordinator.spellingEngineDependencies }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt"))
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: try String(contentsOf: url, encoding: .utf8))
        let rig = makeCoordinatorRig(
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                debounceMilliseconds: 1, suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true
            ),
            symSpellCorrector: corrector
        )
        rig.coordinator.nextWordModel = try XCTUnwrap(NextWordModel.bundled())
        rig.coordinator.wrongWordModel = try XCTUnwrap(WrongWordDetector.bundledModel())
        rig.coordinator.autoFixModel = try XCTUnwrap(AutoFixFeatures.bundledModel())
        sharedCorrector = corrector
        sharedRig = rig
        return rig.coordinator.spellingEngineDependencies
    }
}
