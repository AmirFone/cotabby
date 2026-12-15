import Combine
import CoreGraphics
import XCTest
@testable import Cotabby

/// File overview:
/// A text field, the keys of a writer, and the three parts of Cotabby that answer them, joined as
/// the app joins them.
///
/// Why this exists: the spelling side (`SuggestionCoordinator`), its bar (`CandidateListController`)
/// and the word strip (`WordPredictionController`) each have a rig of their own, with the other two
/// faked. A bug between them (a fix typed over a pick, a Space lost to both) then shows only on
/// screen. Here every key goes through all three in the app's order and every edit they make lands
/// in one text, so a test can type a whole document and compare the whole document.
@MainActor
final class SimulatedField: SuggestionFocusProviding, SuggestionInserting {
    private(set) var before = ""
    private(set) var after = ""
    private(set) var snapshot: FocusSnapshot
    private let subject = PassthroughSubject<FocusSnapshot, Never>()
    var snapshotPublisher: AnyPublisher<FocusSnapshot, Never> { subject.eraseToAnyPublisher() }
    var millisecondsSinceLastCapture: Int? { 0 }
    var lastErrorMessage: String?

    /// How late a read shows what the field holds: an Electron app under load answers with the
    /// text of a few keys ago.
    var readLag: TimeInterval = 0
    /// Delays to go through in turn instead, one per change: an app that is busy now and then.
    var unevenLags: [TimeInterval] = [] { didSet { readLag = unevenLags.max() ?? 0 } }
    private var changes = 0
    /// Until when the field's past has been shown. A field never goes back to an older state.
    private var shownUntil: TimeInterval = 0
    /// What the field held and since when, oldest first; only as much as `readLag` can ask for.
    private var history: [(since: TimeInterval, before: String, after: String)] = []

    var text: String { before + after }

    init() {
        snapshot = Self.snapshot(before: "", after: "")
        history = [(0, "", "")]
    }

    func refreshNow() {
        shownUntil = max(shownUntil, ProcessInfo.processInfo.systemUptime - lagNow)
        let asOf = shownUntil
        while history.count > 1, history[1].since <= asOf { history.removeFirst() }
        let shown = history[0]
        guard snapshot.context?.precedingText != shown.before || snapshot.context?.trailingText != shown.after else { return }
        snapshot = Self.snapshot(before: shown.before, after: shown.after)
        subject.send(snapshot)
    }

    /// The field gets focus: the tracker tells of it whatever the field holds.
    func focus() { subject.send(snapshot) }

    func invalidateTransientCaretCaches() {}

    func insert(_ suggestion: String) -> Bool {
        set(before: before + suggestion, after: after)
        return true
    }

    /// The count is Backspace presses, and one press takes one character, however it is encoded.
    func replace(deletingUTF16Count presses: Int, with text: String) -> Bool {
        set(before: String(before.dropLast(presses)) + text, after: after)
        return true
    }

    func set(before: String, after: String) {
        (self.before, self.after) = (before, after)
        changes += 1
        history.append((ProcessInfo.processInfo.systemUptime, before, after))
        guard readLag > 0 else { return }
        // The app tells Accessibility about the change when it gets to it, and Cotabby's focus
        // tracker reads the field then, whether or not a key is being waited for.
        DispatchQueue.main.asyncAfter(deadline: .now() + readLag + 0.005) { [weak self] in self?.refreshNow() }
    }

    private var lagNow: TimeInterval { unevenLags.isEmpty ? readLag : unevenLags[changes % unevenLags.count] }

    private static func snapshot(before: String, after: String) -> FocusSnapshot {
        // The app hands on at most this much text before the caret, so a long document's reads slide.
        let window = String(before.suffix(8_192))
        let context = CotabbyTestFixtures.focusedInputSnapshot(role: "AXTextArea", precedingText: window, trailingText: after)
        return FocusSnapshot(
            applicationName: context.applicationName, bundleIdentifier: context.bundleIdentifier,
            capability: .supported, context: context
        )
    }
}

/// The bar and the strip as a writer sees them: what is up, and which words it holds.
@MainActor
final class SimulatedPanel: CandidateListPanelPresenting {
    var onSelectIndex: ((Int) -> Void)?
    var onClickOutside: (() -> Void)?
    private(set) var words: [String] = []
    var isUp: Bool { !words.isEmpty }

    func show(offer: CandidateOffer, selectedIndex: Int, acceptKeyLabel: String) { words = offer.candidates }
    func showWordStrip(words: [String], selectedIndex: Int?, caretRect: CGRect) { self.words = words }
    func setSelectedIndex(_ index: Int) {}
    func showFlash(typo: String, correction: String, caretRect: CGRect) {}
    func showSentenceFix(segments: [SentenceFixSegment], caretRect: CGRect, acceptKeyLabel: String) {}
    func showSentenceFlash(segments: [SentenceFixSegment], caretRect: CGRect) {}
    func showSentenceReview(_ review: SentenceReviewPresentation, caretRect: CGRect, acceptKeyLabel: String) {}
    func hide() { words = [] }
}

/// Types into a `SimulatedField` the way the app's event taps see it: every key is heard first,
/// then either kept from the field (Tab on the strip, the Space a fix replaces) or typed into it.
@MainActor
final class SimulatedWriter {
    let field = SimulatedField()
    let strip = SimulatedPanel()
    let bar = SimulatedPanel()
    private let rig: CoordinatorRig
    private let stripController: WordPredictionController
    private let barController: CandidateListController
    /// Letters typed into a word that already had one, and how many of those had no help up.
    private(set) var lettersInsideAWord = 0
    private(set) var lettersWithNothingUp = 0
    /// The ends of the texts those stand at, to look into.
    private(set) var placesWithNothingUp: [String] = []
    /// What Return sent, in a chat box that empties when it does.
    private(set) var sent: [String] = []
    /// The pause after each key.
    var pace: Duration = .milliseconds(14)

    init(rig makeRig: (any SuggestionFocusProviding, any SuggestionInserting) throws -> CoordinatorRig,
         sources: NextWordPredictor.Sources, defaults: UserDefaults) throws {
        let rig = try makeRig(field, field)
        let coordinator = rig.coordinator
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        let bar = CandidateListController(
            panel: self.bar, focusModel: field, inserter: field, isWordAcceptKey: { $0.keyCode == 48 },
            acceptKeyLabel: { "Tab" }, correctionMemory: memory,
            qualityMetricsStore: SuggestionQualityMetricsStore(userDefaults: defaults)
        )
        let strip = WordPredictionController(
            panel: self.strip, focusModel: field, inserter: field,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true }, learn: { _ in },
            isSpellingPending: { [weak coordinator] in coordinator?.isSpellingPendingForLastKey ?? false },
            isAnotherPanelUp: { [weak coordinator] in coordinator?.isInlinePanelOwningKeys ?? false }
        )
        // From here on, the same lines as `CotabbyAppEnvironment`.
        coordinator.personalCorrectionMemory = memory
        coordinator.candidateOfferPresenter = bar
        coordinator.wordPredictionPresenter = strip
        coordinator.canTakeKeyForFix = { true }
        coordinator.emojiInputObserver = { [weak bar, weak strip] event in
            bar?.observe(event) == true || strip?.observe(event) == true
        }
        bar.onCommitted = { [weak coordinator] in coordinator?.schedulePredictionAfterHostPublishDelay() }
        bar.onDismissedByEscape = { [weak coordinator] in coordinator?.noteSpellingBarDismissed() }
        bar.onPickTyped = { [weak strip] in strip?.notePickTyped(expectedText: $0, addedSpace: $1, edit: $2) }
        bar.isNewWordTyped = { [weak strip] in strip?.isNewWordTyped(before: $0) ?? false }
        bar.isBehindTheKeys = { [weak strip] in strip?.isBehindTheKeys($0) ?? false }
        bar.textTheKeysLeft = { [weak strip] in strip?.textTheKeysLeft(behind: $0) }
        strip.onCommitted = { [weak coordinator] in coordinator?.schedulePredictionAfterHostPublishDelay() }
        bar.start()
        strip.start()
        (self.rig, barController, stripController) = (rig, bar, strip)
        field.focus()
    }

    func stop() {
        rig.coordinator.cancelPredictionWork()
        stripController.stop()
        barController.stop()
    }

    // MARK: - Keys

    func type(_ text: String) async {
        for character in text {
            await press(Self.event(for: character)) { $0.insert(String(character)) }
            guard character.isLetter, field.before.dropLast().last?.isLetter == true else { continue }
            lettersInsideAWord += 1
            guard !strip.isUp, !bar.isUp else { continue }
            lettersWithNothingUp += 1
            placesWithNothingUp.append(String(field.before.suffix(10)))
        }
    }

    func backspace(_ count: Int = 1) async {
        for _ in 0..<count {
            await press(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])) {
                $0.replace(deletingUTF16Count: 1, with: "")
            }
        }
    }

    /// Option+Delete: the word before the caret, with the spaces after it.
    func deleteWord() async {
        await press(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: .maskAlternate)) { field in
            let kept = field.before.reversed().drop { $0 == " " }.drop { $0.isLetter || $0.isNumber || $0 == "'" }
            return field.replace(deletingUTF16Count: field.before.count - kept.count, with: "")
        }
    }

    /// Return in a chat box: the message goes and the field is empty.
    func send() async {
        await settle()
        await press(Self.event(for: "\n")) { field in
            self.sent.append(field.text)
            field.set(before: "", after: "")
            return true
        }
    }

    /// The left or right arrow, `count` times.
    func arrow(left isLeft: Bool, _ count: Int) async {
        for _ in 0..<count {
            await press(CapturedInputEvent(kind: .navigation, keyCode: isLeft ? 123 : 124, characters: "", flags: [])) { field in
                let text = field.text, caret = field.before.count + (isLeft ? -1 : 1)
                guard (0...text.count).contains(caret) else { return false }
                field.set(before: String(text.prefix(caret)), after: String(text.dropFirst(caret)))
                return true
            }
        }
    }

    /// Command+V with `text` on the clipboard.
    func paste(_ text: String) async {
        await press(CapturedInputEvent(kind: .shortcutMutation, keyCode: 9, characters: "", flags: .maskCommand)) { $0.insert(text) }
        await settle()
    }

    /// Types `word` until the strip offers it and takes it there, with Tab when it is ringed and
    /// Option+number when it is not. A word never offered is typed out and ended with a space, so
    /// the text is the same either way and a better strip never breaks a document.
    func pick(_ word: String) async {
        let stem = Self.trailingLetters(field.before)
        for length in stem.count...word.count {
            if length > stem.count { await type(String(word.prefix(length).suffix(1))) }
            guard let slot = strip.words.firstIndex(of: word) else { continue }
            await press(slot == 0 ? Self.key(48) : Self.optionDigit(slot)) { _ in true }
            await settle()
            return
        }
        await type(" ")
    }

    /// Takes `fix` from the spelling bar for the word at the caret. False when no bar offers it.
    func takeFromTheBar(_ fix: String) async -> Bool {
        for _ in 0..<60 where !bar.words.contains(fix) { try? await Task.sleep(for: .milliseconds(10)) }
        guard let slot = bar.words.firstIndex(of: fix) else { return false }
        await press(Self.optionDigit(slot)) { _ in true }
        await settle()
        return true
    }

    /// A click that puts the caret right after the first `landmark`. False when it is not there.
    func click(after landmark: String) async -> Bool {
        await settle()
        let text = field.text
        guard let found = text.range(of: landmark) else { return false }
        await moveCaret(before: String(text[..<found.upperBound]), after: String(text[found.upperBound...]))
        await settle()
        return true
    }

    func clickAtTheEnd() async {
        await settle()
        await moveCaret(before: field.text, after: "")
        await settle()
    }

    /// Long enough for a slow read, the waits between polls and any edit they lead to.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(90) + .seconds(field.readLag * 2))
    }

    private func moveCaret(before: String, after: String) async {
        // A panel that is up hears of a click outside it before the app's own listener does.
        for panel in [bar, strip] where panel.isUp { panel.onClickOutside?() }
        stripController.notePointerDown()
        field.set(before: before, after: after)
        field.refreshNow()
        // A hand takes about half a second from the mouse back to the keys.
        try? await Task.sleep(for: .milliseconds(450))
    }

    private func press(_ event: CapturedInputEvent, typing: (SimulatedField) -> Bool) async {
        _ = rig.coordinator.handleInputEvent(event)
        let key = InputMonitorKeyEvent(keyCode: event.keyCode, characters: event.characters, flags: event.flags)
        var decision = barController.decideCaptureKey(key)
        if decision == .notHandled { decision = stripController.decideCaptureKey(key) }
        let isTakenForAFix = decision == .notHandled && rig.coordinator.fixInPlaceOfLastKey != nil
            && rig.coordinator.typeFixInPlaceOfKey()
        if decision != .consume, !isTakenForAFix { _ = typing(field) }
        try? await Task.sleep(for: pace)
    }

    private static func trailingLetters(_ text: String) -> Substring {
        text[(text.lastIndex { !$0.isLetter }.map { text.index(after: $0) } ?? text.startIndex)...]
    }

    private static func key(_ code: CGKeyCode) -> CapturedInputEvent {
        CapturedInputEvent(kind: .other, keyCode: code, characters: "", flags: [])
    }

    private static func optionDigit(_ slot: Int) -> CapturedInputEvent {
        CapturedInputEvent(kind: .textMutation, keyCode: [18, 19, 20, 21, 23][slot], characters: "", flags: .maskAlternate)
    }

    /// As `InputMonitor.classify` reports a typed character.
    private static func event(for character: Character) -> CapturedInputEvent {
        if character == "\n" { return CapturedInputEvent(kind: .dismissal, keyCode: 36, characters: "", flags: []) }
        let codes: [Character: CGKeyCode] = [" ": 49, ".": 47, ",": 43, "?": 44, "!": 18, ";": 41, ":": 41]
        return CapturedInputEvent(kind: .textMutation, keyCode: codes[character] ?? 0, characters: String(character), flags: [])
    }
}
