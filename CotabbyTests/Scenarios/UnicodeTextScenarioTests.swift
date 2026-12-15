import CoreGraphics
import Foundation
import XCTest
@preconcurrency @testable import Cotabby

/// Scenarios where the field's text holds characters other than plain ASCII letters and spaces:
/// the no-break space a web editor leaves at the end of a line, Teams' word joiners, emoji, curled
/// apostrophes, decomposed accents, and a note longer than the window read around the caret.
///
/// Each read is made the way `FocusSnapshotResolver` makes it: the field's whole text goes
/// through `InvisibleTextBreaks.readable`, then `caretTextWindow` cuts the text before the caret.
/// The word strip is then driven as the writer drives it, a key at a time, each key followed by
/// the read that shows it.
@MainActor
final class UnicodeTextScenarioTests: XCTestCase {
    private var rigs: [WordPredictionControllerTests] = []

    override func tearDown() {
        rigs.removeAll()
        super.tearDown()
    }

    // MARK: - No-break spaces, joiners, emoji, quotes and accents

    func test_chromeLeavesTheLastSpaceAsNoBreak_stripForTheNextWordIsTheOneAPlainSpaceGets() {
        // #given the same sentence read from a plain field and from a web editor that keeps the
        // space just typed as U+00A0
        let plain = makeHarness(precedingText: "I want ")
        plain.note("I want ")
        let webRead = Self.read("I want\u{00A0}")
        let web = makeHarness(precedingText: webRead)

        // #when the web field's read reaches the strip
        web.note(webRead)

        // #then it offers what the plain space gets
        XCTAssertEqual(web.panel.words, plain.panel.words)
    }

    func test_teamsSecondLineAfterAWordJoiner_getsTheStripOfALineStart() {
        // #given a Teams message whose first line ends in a word joiner, not a line break
        let plain = makeHarness(precedingText: "I want ")
        plain.note("I want ")
        let teamsRead = Self.read("Thanks for the notes\u{2060}I want ", teams: true)
        let teams = makeHarness(precedingText: teamsRead)

        // #when the second line's words reach the strip
        teams.note(teamsRead)

        // #then the strip reads them as a line of their own
        XCTAssertEqual(teams.panel.words, plain.panel.words)
    }

    func test_teamsSpaceReadBackAsNoBreak_thenALetter_tabTypesTheRestOfTheWord() {
        // #given a strip in Teams after `I want to`
        let harness = makeHarness(precedingText: "I want to")
        harness.note("I want to")

        // #when Space and `g` are typed, and Teams reports the space as U+00A0 each time
        typeWithKeys(" g", into: harness) { "I want to" + $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
        _ = harness.controller.observe(WordPredictionControllerTests.key(48))
        flushMainQueue()

        // #then Tab types the rest of the word, as with a plain space
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_notesCurlsTheApostropheAsItIsTyped_tabTypesTheRestOfTheWord() {
        // #given `I don` in a field that curls an apostrophe as soon as it is typed
        let harness = makeHarness(precedingText: "I don", dictionary: ["don't"])
        harness.note("I don")

        // #when `'` is typed, read back as `’`, and Tab is pressed
        typeWithKeys("'", into: harness) { "I don" + $0.replacingOccurrences(of: "'", with: "\u{2019}") }
        _ = harness.controller.observe(WordPredictionControllerTests.key(48))
        flushMainQueue()

        // #then the rest of `don’t` is typed after the curled apostrophe
        XCTAssertEqual(harness.inserter.insertedChunks.first, "t ")
    }

    func test_emojiWithASkinToneBeforeTheWord_stripCompletesTheWord() {
        // #given a reply that starts with an emoji of two scalars and four UTF-16 units
        let harness = makeHarness(precedingText: "Great work today \u{1F44D}\u{1F3FD} ", dictionary: ["thanks", "this"])
        harness.note("Great work today \u{1F44D}\u{1F3FD} ")

        // #when `th` is typed after it
        typeWithKeys("th", into: harness) { "Great work today \u{1F44D}\u{1F3FD} " + $0 }

        // #then the strip completes `th`
        XCTAssertTrue(!harness.panel.isHidden && !harness.panel.words.isEmpty
            && harness.panel.words.allSatisfy { $0.lowercased().hasPrefix("th") }, "strip shows \(harness.panel.words)")
    }

    func test_decomposedAccentInThePrefix_tabTypesTheRestOfTheWord() {
        // #given a pasted `re` + U+0301 + `su` in a web field that keeps accents decomposed
        let typed = "I updated my re\u{0301}su"
        let harness = makeHarness(precedingText: typed, dictionary: ["r\u{00E9}sum\u{00E9}"])
        harness.note(typed)

        // #when Tab is pressed
        _ = harness.controller.observe(WordPredictionControllerTests.key(48))
        flushMainQueue()

        // #then only the rest of the word is typed
        XCTAssertEqual(harness.inserter.insertedChunks.first, "m\u{00E9} ")
    }

    // MARK: - A note longer than the window read around the caret

    func test_longNote_readThatShowsWhatTheKeysLeft_drawsNoSecondStrip() {
        // #given a strip at the end of a note longer than the window read before the caret
        let start = Self.longNote + "I want "
        let harness = makeHarness(precedingText: Self.read(start), dictionary: ["get", "give", "going", "great"])
        harness.note(Self.read(start))
        let drawsBefore = harness.panel.timesShown

        // #when `ge` is typed, each key followed by the read that shows it
        typeWithKeys("ge", into: harness) { start + $0 }

        // #then each key drew its strip once; the reads that agree with the keys drew nothing more
        XCTAssertEqual(harness.panel.timesShown - drawsBefore, 2)
    }

    func test_longNote_fastLettersWhileTheModelIsSlow_areDrawnAtOnce() {
        // #given a strip at the end of a long note, already through its one wait for a model
        // that never answers
        let start = Self.longNote + "I want "
        let harness = makeHarness(
            precedingText: Self.read(start), isLanguageModelPending: { _ in true }, dictionary: ["get", "give", "going", "great"]
        )
        harness.note(Self.read(start))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        _ = harness.controller.observe(WordPredictionControllerTests.typed("g"))
        harness.focus.setPrecedingText(Self.read(start + "g"))
        harness.note(Self.read(start + "g"))

        // #when the next letter of the same word comes inside the model's wait
        _ = harness.controller.observe(WordPredictionControllerTests.typed("e"))

        // #then its strip is drawn at once: one wait per word, as in a short note
        XCTAssertEqual(harness.panel.words, ["get"])
    }

    func test_longNote_wordTypedOutPastTheStrip_isRecordedForTraining() {
        // #given a strip at the end of a long note, and the training record listening
        let start = Self.longNote + "I want "
        let harness = makeHarness(precedingText: Self.read(start))
        let uses = UseBox()
        harness.controller.onStripUse = { uses.values.append($0) }
        harness.note(Self.read(start))

        // #when `to` is typed out and ended with a space
        typeWithKeys("to ", into: harness) { start + $0 }

        // #then the record has the word, as it does for a short note
        XCTAssertEqual(uses.values.map(\.word), ["to"])
    }

    func test_longNote_usernameEndedWithASpace_isRememberedAsAToken() {
        // #given a long note with a hyphenated name typed at its end
        let start = Self.longNote + "See the release-notes"
        let harness = makeHarness(precedingText: Self.read(start))
        let tokens = TokenBox()
        harness.controller.onTokenFinished = { tokens.values.append($0) }
        harness.note(Self.read(start))

        // #when the writer ends it with a space
        typeWithKeys(" ", into: harness) { start + $0 }

        // #then the name is remembered, as it is in a short note
        XCTAssertEqual(tokens.values, ["release-notes"])
    }

    // MARK: - Helpers

    /// A note of plain sentences and bullet lines, longer than the window read before the caret,
    /// ending at the start of a new line.
    private static let longNote: String = {
        var note = ""
        var line = 0
        while note.utf16.count < FocusSnapshotResolver.focusedTextContextWindowUTF16 + 900 {
            note += line % 7 == 6
                ? "\n\u{2022} Follow up on the open questions before the review.\n"
                : "We went over the plan for the week and agreed on the next steps. "
            line += 1
        }
        return note + "\n"
    }()

    /// What the resolver hands on for a field holding `field` with the caret at its end.
    private static func read(_ field: String, teams: Bool = false) -> String {
        let value = InvisibleTextBreaks.readable(field, joinersEndLines: teams)
        let caret = (value as NSString).length
        return FocusSnapshotResolver.caretTextWindow(text: value, selection: NSRange(location: caret, length: 0)).precedingText
    }

    /// Types `keys` one at a time. After each, the field reads as `field(typed so far)` and the
    /// strip is told, the order a host and Cotabby see them in.
    private func typeWithKeys(
        _ keys: String, into harness: WordPredictionControllerTests.Harness, field: (String) -> String
    ) {
        var typed = ""
        for character in keys {
            let keyCode: CGKeyCode = character == " " ? 49 : 0
            _ = harness.controller.observe(WordPredictionControllerTests.typed(String(character), keyCode: keyCode))
            typed.append(character)
            let read = Self.read(field(typed))
            harness.focus.setPrecedingText(read)
            harness.note(read)
        }
        flushMainQueue()
    }

    private func makeHarness(
        precedingText: String,
        isLanguageModelPending: @escaping (String) -> Bool = { _ in false },
        dictionary: Set<String> = []
    ) -> WordPredictionControllerTests.Harness {
        let rig = WordPredictionControllerTests()
        rigs.append(rig)
        return rig.makeHarness(precedingText: precedingText, isLanguageModelPending: isLanguageModelPending, dictionary: dictionary)
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }
}

@MainActor
private final class UseBox {
    var values: [StripUse] = []
}

@MainActor
private final class TokenBox {
    var values: [String] = []
}
