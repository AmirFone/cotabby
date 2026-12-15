import Combine
import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// The spelling bar as a writer meets it, wired to the real word strip the way the app wires the
/// two (`CotabbyAppEnvironment`): the strip says whether the word at the caret is new, whether a
/// read is behind the keys, and hears of every pick. Keys go through both in the app's order
/// (`InlineCommandCoordinator`): the bar looks first, and the strip gets what the bar leaves.
@MainActor
final class SpellingBarScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []
    private var rigs: [CoordinatorRig] = []

    override func tearDown() {
        rigs.forEach { $0.coordinator.cancelPredictionWork() }
        rigs.removeAll()
        retained.removeAll()
        super.tearDown()
    }

    // MARK: - Going back to add a word

    func test_wordAddedBeforeTheFullStop_pickTypesNoSpaceBeforeIt() {
        // #given a finished sentence, a click before its full stop, and a new word typed there
        let scene = makeScene(precedingText: "We can meet", trailingText: ".")
        scene.strip.notePointerDown()
        scene.fieldShows("We can meet", trailing: ".")
        scene.type(" tomorow", after: "We can meet", inFrontOf: ".")
        scene.bar.presentChoices(scene.barOffer(typo: "tomorow", fixes: ["tomorrow", "tomorrows"]))

        // #when Tab takes the best fix
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then the sentence reads `We can meet tomorrow.`, not `We can meet tomorrow .`
        XCTAssertEqual(scene.inserter.replacements.map(\.text), ["tomorrow"])
    }

    func test_wordAddedBetweenTwoWords_pickDoesNotDoubleTheSpace() {
        // #given a click at the end of `meet` in `We can meet at noon`, and ` tomorow` typed there
        let scene = makeScene(precedingText: "We can meet", trailingText: " at noon")
        scene.strip.notePointerDown()
        scene.fieldShows("We can meet", trailing: " at noon")
        scene.type(" tomorow", after: "We can meet", inFrontOf: " at noon")
        scene.bar.presentChoices(scene.barOffer(typo: "tomorow", fixes: ["tomorrow", "tomorrows"]))

        // #when Tab takes the best fix
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then `We can meet tomorrow at noon`, with one space between the words
        XCTAssertEqual(scene.inserter.replacements.map(\.text), ["tomorrow"])
    }

    func test_keepingAWordAddedBeforeAComma_typesNoSpaceBeforeIt() {
        // #given `asap` typed in front of `, please.` after a click, and the bar up for it
        let scene = makeScene(precedingText: "Send the report", trailingText: ", please.")
        scene.strip.notePointerDown()
        scene.fieldShows("Send the report", trailing: ", please.")
        scene.type(" asap", after: "Send the report", inFrontOf: ", please.")
        scene.bar.presentChoices(scene.barOffer(typo: "asap", fixes: ["sap", "snap"]))

        // #when Up goes to the typed word and Tab keeps it
        scene.press(Self.key(Key.up))
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then nothing is typed: `asap , please.` would put a space before the comma
        XCTAssertEqual(scene.inserter.insertedChunks, [])
    }

    func test_slipTypedRightInFrontOfTheNextWord_pickKeepsTheTwoWordsApart() {
        // #given a click in front of `and more`, and `dady` typed against it
        let scene = makeScene(precedingText: "my ", trailingText: "and more")
        scene.strip.notePointerDown()
        scene.fieldShows("my ", trailing: "and more")
        scene.type("dady", after: "my ", inFrontOf: "and more")
        scene.bar.presentChoices(scene.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when Tab takes the best fix
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then `my dad and more`, not `my dadand more`
        XCTAssertEqual(scene.inserter.replacements.map(\.text), ["dad "])
    }

    // MARK: - Slow apps

    func test_tabWhileTheAppHasNotShownTheSpace_replacesTheWordAndItsSpace() {
        // #given `teh ` typed fast in an app that has published only `teh`
        let scene = makeScene(precedingText: "I saw ")
        scene.fieldShows("I saw ")
        scene.type("teh ", after: "I saw ", unpublished: 1)
        scene.bar.presentChoices(scene.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when Tab takes the best fix at once
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then four Backspaces go and `the ` comes back, never `tthe `
        XCTAssertEqual(scene.inserter.replacements.map { "\($0.deleteCount):\($0.text)" }, ["4:the "])
    }

    func test_optionThreeWhileTheAppLagsALetter_typesTheThirdSlotOverTheWholeWord() {
        // #given `teh` typed in an app that has published only `te`, and the bar up for `teh`
        let scene = makeScene(precedingText: "I saw ")
        scene.fieldShows("I saw ")
        scene.type("teh", after: "I saw ", unpublished: 1)
        scene.bar.presentChoices(scene.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when Option+3 picks the right-hand slot
        scene.press(CapturedInputEvent(kind: .textMutation, keyCode: Key.three, characters: "£", flags: .maskAlternate))
        flushMainQueue()

        // #then the three letters the keys left are replaced by `ten `
        XCTAssertEqual(scene.inserter.replacements.map { "\($0.deleteCount):\($0.text)" }, ["3:ten "])
    }

    func test_barPickTheAppNeverApplied_isRecordedAsNotLanded() {
        // #given a bar pick over `teh ` that the app drops: the field still reads `teh ` much later
        let scene = makeScene(precedingText: "I saw ")
        scene.fieldShows("I saw ")
        scene.type("teh ", after: "I saw ")
        scene.bar.presentChoices(scene.barOffer(typo: "teh", fixes: ["the", "ten"]))
        scene.press(Self.key(Key.tab))
        flushMainQueue()
        XCTAssertEqual(scene.inserter.replacements.map(\.text), ["the "], "the pick has to have been typed")
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))

        // #when the field is read again
        scene.fieldShows("I saw teh ")

        // #then the strip's check of the bar's edit says it never landed
        XCTAssertEqual(scene.notes.values.filter { $0.kind == "edit" }.map { "\($0.what ?? "-"):\($0.how)" }, ["bar:notLanded"])
    }

    // MARK: - Moving along the bar

    func test_upPressedTwiceToKeepTheTypedWord_stillKeepsIt() {
        // #given the bar for `teh` opened on the best fix, with the typed word on its left
        let scene = makeScene(precedingText: "I saw ")
        scene.fieldShows("I saw ")
        scene.type("teh ", after: "I saw ")
        scene.bar.presentChoices(scene.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when the writer presses Up a second time to be sure, then Tab
        scene.press(Self.key(Key.up))
        scene.press(Self.key(Key.up))
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then the typed word is kept; Up does not wrap round to `ten`
        XCTAssertEqual(scene.inserter.replacements.map(\.text), [])
    }

    func test_pickAtTheEndOfTheField_thenAFullStop_putsTheStopAgainstTheWord() {
        // #given a mid-word bar pick at the end of the field, which typed `restaurant ` with its space
        let scene = makeScene(precedingText: "We met at the ")
        scene.fieldShows("We met at the ")
        scene.type("restarant", after: "We met at the ")
        scene.bar.presentChoices(scene.barOffer(typo: "restarant", fixes: ["restaurant"]))
        scene.press(Self.key(Key.tab))
        flushMainQueue()
        scene.fieldShows("We met at the restaurant ")

        // #when the writer types a full stop straight after
        scene.press(CapturedInputEvent(kind: .textMutation, keyCode: Key.period, characters: ".", flags: []))
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        // #then the space the pick typed goes behind the stop: `restaurant. `, not `restaurant .`
        XCTAssertEqual(scene.inserter.replacements.last.map { "\($0.deleteCount):\($0.text)" }, "1:. ")
    }

    // MARK: - Escape, then the strip

    func test_escapeOnTheBar_thenTabTakesTheWordStripsWord() {
        // #given the bar up for `tomorow ` in a coordinator that took the word strip down for it
        let rig = makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "See you tomorow "))
        rigs.append(rig)
        let scene = makeScene(precedingText: "See you tomorow ", barFocus: rig.focusProvider)
        rig.coordinator.candidateOfferPresenter = scene.bar
        rig.coordinator.wordPredictionPresenter = scene.strip
        scene.bar.onDismissedByEscape = { [weak coordinator = rig.coordinator] in coordinator?.noteSpellingBarDismissed() }
        scene.fieldShows("See you tomorow ")
        scene.bar.presentChoices(scene.barOffer(typo: "tomorow", fixes: ["tomorrow"]))
        scene.strip.hidePredictions(because: "another panel has the keys")

        // #when the writer waves the bar away and presses Tab for the next word
        scene.press(Self.key(Key.escape))
        flushMainQueue()
        let offered = scene.stripPanel.words.first ?? "(no strip)"
        scene.press(Self.key(Key.tab))
        flushMainQueue()

        // #then the strip came back and Tab typed its word
        XCTAssertEqual(scene.inserter.insertedChunks, [offered + " "])
    }

    // MARK: - Scene

    private enum Key {
        static let tab: CGKeyCode = 48
        static let escape: CGKeyCode = 53
        static let up: CGKeyCode = 126
        static let three: CGKeyCode = 20
        static let period: CGKeyCode = 47
        static let space: CGKeyCode = 49
    }

    @MainActor
    private struct Scene {
        let bar: CandidateListController
        let barPanel: ScenarioBarPanel
        let strip: WordPredictionController
        let stripPanel: RecordingStripPanel
        let focus: StripFocus
        let inserter: RigInserter
        let notes: ScenarioNoteLog
        let idle: InlinePanelIdleTimer

        /// One key through the panels in the app's order.
        @discardableResult
        func press(_ event: CapturedInputEvent) -> Bool {
            idle.noteActivity()
            return bar.observe(event) || strip.observe(event)
        }

        /// The field publishes `text` before the caret and `trailing` after it, and the strip hears it.
        func fieldShows(_ text: String, trailing: String = "") {
            focus.setPrecedingText(text)
            if !trailing.isEmpty { focus.setTrailingText(trailing) }
            strip.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1)
        }

        /// Types `keys` after `text` a key at a time. The app shows each key at once, except the
        /// last `unpublished` ones, which it has not shown yet.
        func type(_ keys: String, after text: String, inFrontOf trailing: String = "", unpublished: Int = 0) {
            var shown = text
            for (index, key) in keys.enumerated() {
                let code = key == " " ? Key.space : 0
                press(CapturedInputEvent(kind: .textMutation, keyCode: code, characters: String(key), flags: []))
                guard index < keys.count - unpublished else { continue }
                shown.append(key)
                fieldShows(shown, trailing: trailing)
            }
        }

        /// The iPhone-style bar: the typed word, then the fixes, opened on the best fix.
        func barOffer(typo: String, fixes: [String]) -> CandidateOffer {
            var offer = CandidateOffer(
                source: .spelling(typo: typo),
                candidates: [typo] + fixes,
                scores: [0] + fixes.map { _ in 0.8 },
                caretRect: .zero,
                focusChangeSequence: 1
            )
            offer.preferredIndex = 1
            return offer
        }
    }

    private func makeScene(precedingText: String, trailingText: String = "", barFocus: (any SuggestionFocusProviding)? = nil) -> Scene {
        let suite = "SpellingBarScenarioTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let focus = StripFocus(precedingText: precedingText, trailingText: trailingText)
        let inserter = RigInserter()
        let idle = InlinePanelIdleTimer()
        let notes = ScenarioNoteLog()
        let barPanel = ScenarioBarPanel()
        let bar = CandidateListController(
            panel: barPanel,
            focusModel: barFocus ?? focus,
            inserter: inserter,
            isWordAcceptKey: { $0.keyCode == Key.tab },
            acceptKeyLabel: { "Tab" },
            correctionMemory: PersonalCorrectionMemory(userDefaults: defaults),
            qualityMetricsStore: SuggestionQualityMetricsStore(userDefaults: defaults),
            idle: idle
        )
        // The app's waits add up to over a second; three short ones go the same way.
        bar.pickRereadWaits = [0.06, 0.06, 0.06]
        let stripPanel = RecordingStripPanel()
        let strip = makeStrip(panel: stripPanel, focus: focus, inserter: inserter, idle: idle, bar: bar)
        bar.onPickTyped = { [weak strip] expected, addedSpace, edit in
            strip?.notePickTyped(expectedText: expected, addedSpace: addedSpace, edit: edit)
        }
        bar.isNewWordTyped = { [weak strip] in strip?.isNewWordTyped(before: $0) ?? false }
        bar.isBehindTheKeys = { [weak strip] in strip?.isBehindTheKeys($0) ?? false }
        bar.textTheKeysLeft = { [weak strip] in strip?.textTheKeysLeft(behind: $0) }
        bar.onNote = { notes.values.append($0) }
        strip.onNote = { notes.values.append($0) }
        bar.start()
        strip.start()
        retained.append(contentsOf: [bar, barPanel, strip, stripPanel, focus, inserter, notes, idle] as [AnyObject])
        return Scene(
            bar: bar, barPanel: barPanel, strip: strip, stripPanel: stripPanel,
            focus: focus, inserter: inserter, notes: notes, idle: idle
        )
    }

    private func makeStrip(
        panel: RecordingStripPanel, focus: StripFocus, inserter: RigInserter, idle: InlinePanelIdleTimer, bar: CandidateListController
    ) -> WordPredictionController {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
        ])
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { _, _ in [] },
            personal: { _ in nil },
            languageModel: { _ in nil }
        )
        sources.generalCount = { _ in 0 }
        return WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { _ in },
            learnDelay: 0,
            languageModelWait: 0.03,
            isAnotherPanelUp: { [weak bar] in bar?.isShowingChoices ?? false },
            idle: idle,
            heldKeyQuiet: 0.04
        )
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private static func key(_ keyCode: CGKeyCode) -> CapturedInputEvent {
        CapturedInputEvent(kind: .navigation, keyCode: keyCode, characters: "", flags: [])
    }
}

@MainActor
private final class ScenarioNoteLog {
    var values: [TrainingNote] = []
}

@MainActor
private final class ScenarioBarPanel: CandidateListPanelPresenting {
    var onSelectIndex: ((Int) -> Void)?
    var onClickOutside: (() -> Void)?
    private(set) var isHidden = true
    private(set) var selectedIndex = 0

    func show(offer: CandidateOffer, selectedIndex: Int, acceptKeyLabel: String) {
        isHidden = false
        self.selectedIndex = selectedIndex
    }

    func setSelectedIndex(_ index: Int) {
        selectedIndex = index
    }

    func showFlash(typo: String, correction: String, caretRect: CGRect) {}

    func showWordStrip(words: [String], selectedIndex: Int?, caretRect: CGRect) {}

    func showSentenceFlash(segments: [SentenceFixSegment], caretRect: CGRect) {}

    func showSentenceReview(_ review: SentenceReviewPresentation, caretRect: CGRect, acceptKeyLabel: String) {
        isHidden = false
    }

    func showSentenceFix(segments: [SentenceFixSegment], caretRect: CGRect, acceptKeyLabel: String) {
        isHidden = false
    }

    func hide() {
        isHidden = true
    }
}
