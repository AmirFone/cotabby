import AppKit
import XCTest
@testable import Cotabby

/// The card is typed in only while it has the keyboard. Left up behind a click into the writer's
/// text, it must not take their keys from Cotabby.
@MainActor
final class ProblemNoteKeysTests: XCTestCase {
    private static var retainedMonitors: [InputMonitor] = []
    private static var retainedModels: [FocusTrackingModel] = []

    private func makeWired(panel: KeysPanelSpy) -> (notes: ProblemNoteController, monitor: InputMonitor) {
        let notes = ProblemNoteController(panel: panel, version: nil, moment: { .init() }, save: { _ in })
        let monitor = InputMonitor(permissionProvider: { true }, suppressionController: InputSuppressionController())
        let model = FocusTrackingModel(permissionProvider: { false }, ignoredBundleIdentifier: nil, publishesPollingEvents: false)
        Self.retainedMonitors.append(monitor)
        Self.retainedModels.append(model)
        addTeardownBlock { @MainActor in model.stop() }
        CotabbyAppEnvironment.listen(for: notes, inputMonitor: monitor, focusModel: model, panels: [])
        return (notes, monitor)
    }

    func test_cardUpAndTypedIn_keysAreNotTheWritersText() {
        // #given the card open and in front
        let panel = KeysPanelSpy()
        let (notes, monitor) = makeWired(panel: panel)
        notes.open(near: .zero)

        // #then Cotabby does not listen to what goes into the card
        XCTAssertFalse(monitor.shouldProcessEventsProvider())
    }

    func test_cardLeftUpBehindAClickIntoTheText_cotabbyHearsTheKeysAgain() {
        // #given the card open, then the writer clicks back into their text box
        let panel = KeysPanelSpy()
        let (notes, monitor) = makeWired(panel: panel)
        notes.open(near: .zero)
        panel.keysWentToTheText()

        // #then the card is still up, and their typing is heard
        XCTAssertTrue(panel.isCardUp)
        XCTAssertTrue(monitor.shouldProcessEventsProvider())
    }

    func test_shortcutPressedAgain_afterClickingAway_bringsTheCardBackWithItsText() {
        // #given a card with half a note, left behind a click into the text
        let panel = KeysPanelSpy()
        let (notes, _) = makeWired(panel: panel)
        notes.open(near: .zero)
        panel.model?.text = "half a sen"
        panel.keysWentToTheText()

        // #when the writer asks for the card again
        notes.open(near: .zero)

        // #then it has the keyboard back, and nothing typed is lost
        XCTAssertEqual(panel.focusedAgain, 1)
        XCTAssertEqual(panel.model?.text, "half a sen")
        XCTAssertEqual(panel.cardsShown, 1)
    }
}

/// The real window: the keyboard going to another window leaves the card up and not typed in.
@MainActor
final class ProblemNoteCardWindowTests: XCTestCase {
    func test_realCard_hasKeysUntilTheKeyboardGoesElsewhere_andAgainWhenItComesBack() throws {
        // #given the real card on screen
        let real = ProblemNotePanelController(), model = ProblemNoteViewModel()
        model.start(with: .init())
        real.showCard(model, near: CGPoint(x: 400, y: 700), onSave: {}, onCancel: {})
        defer { real.hideCard() }
        let window = try XCTUnwrap(NSApp.windows.first { $0 is NSPanel && $0.frame == real.cardFrame })
        XCTAssertTrue(real.cardHasKeys)

        // #when the writer clicks into their text box
        window.resignKey()

        // #then the card is still up and does not hold the keys
        XCTAssertTrue(real.isCardUp)
        XCTAssertFalse(real.cardHasKeys)

        // #when they click back into the card
        window.becomeKey()

        // #then it has them again
        XCTAssertTrue(real.cardHasKeys)
    }
}

@MainActor
final class ProblemNoteSaveTests: XCTestCase {
    func test_noteThatCouldNotBeSaved_isNotSaid_toBeSaved_andKeepsTheText() {
        // #given a record that cannot take the note
        let panel = KeysPanelSpy()
        let notes = ProblemNoteController(panel: panel, version: nil, moment: { .init() }, save: { _ in throw ProblemNoteNotSaved() })
        notes.open(near: .zero)
        panel.model?.text = "a long description"

        // #when the writer presses Save
        panel.save?()

        // #then the card says so, is still up, and has the text
        XCTAssertEqual(panel.model?.saveFailed, true)
        XCTAssertEqual(panel.model?.isSaved, false)
        XCTAssertTrue(panel.isCardUp)
        XCTAssertEqual(panel.model?.text, "a long description")
    }

    func test_saveTriedAgain_whenTheRecordWorks_saysSaved() {
        // #given a record that fails once
        let panel = KeysPanelSpy()
        var failures = 1
        let notes = ProblemNoteController(panel: panel, version: nil, moment: { .init() }, save: { _ in
            if failures > 0 {
                failures -= 1
                throw ProblemNoteNotSaved()
            }
        })
        notes.open(near: .zero)
        panel.save?()

        // #when it is tried again
        panel.save?()

        // #then it is saved
        XCTAssertEqual(panel.model?.isSaved, true)
        XCTAssertEqual(panel.model?.saveFailed, false)
    }
}

@MainActor
private final class KeysPanelSpy: ProblemNotePresenting {
    private(set) var isCardUp = false
    private(set) var cardHasKeys = false
    private(set) var cardsShown = 0
    private(set) var focusedAgain = 0
    private(set) var model: ProblemNoteViewModel?
    private(set) var save: (() -> Void)?

    func keysWentToTheText() { cardHasKeys = false }
    func showHint(near point: CGPoint, onOpen: @escaping () -> Void) {}
    func hideHint() {}
    func isOnHint(_ point: CGPoint) -> Bool { false }
    func showCard(
        _ model: ProblemNoteViewModel, near point: CGPoint, onSave: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        (self.model, save) = (model, onSave)
        (isCardUp, cardHasKeys) = (true, true)
        cardsShown += 1
    }
    func hideCard() { (isCardUp, cardHasKeys) = (false, false) }
    func focusCard() {
        focusedAgain += 1
        cardHasKeys = true
    }
}
