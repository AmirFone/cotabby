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
    /// The text the writer has selected, between the two. The next key or edit takes its place.
    private(set) var selected = ""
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
    /// What the app does to the text on its own, and to what it says about it.
    var habits: Set<Habit> = []
    /// An edit by Cotabby, as it lands: the text before the caret, then and now.
    var onEdit: ((_ old: String, _ new: String) -> Void)?
    /// What happened lately, with the time of each: keys, reads the app answered, edits. A failure
    /// that depends on which came first is only understood from this.
    private(set) var trail: [String] = []
    /// All of it, only when asked for: a whole document is typed before its text is compared.
    private(set) var wholeTrail: [String] = []
    private static let keepsTheWholeTrail = ProcessInfo.processInfo.environment["COTABBY_TRAIL"] != nil
    func note(_ what: String) {
        let milliseconds = Int(ProcessInfo.processInfo.systemUptime * 1_000) % 100_000
        trail = trail.suffix(60) + ["\(milliseconds) \(what)"]
        if Self.keepsTheWholeTrail { wholeTrail.append("\(milliseconds) \(what)") }
    }
    /// True while the writer's own key is applied, which is not an edit by Cotabby.
    var isWriterTyping = false
    /// The box the caret is in. An app that redraws its box gives it a new number.
    private var element: UInt64 = 1
    private var changes = 0
    /// Until when the field's past has been shown. A field never goes back to an older state.
    private var shownUntil: TimeInterval = 0
    /// What the field held and since when, oldest first; only as much as `readLag` can ask for.
    private var history: [(since: TimeInterval, state: State)] = []

    struct State {
        var before = "", selected = "", after = ""
    }

    var text: String { before + selected + after }

    enum Habit: String, CaseIterable {
        /// Says nothing when the text changes: it is seen when someone asks or looks.
        case tellsNothing
        /// Types the closing bracket or quote after the caret when the opening one is typed.
        case closesBrackets
        /// Turns straight quotes and two hyphens into curly quotes and a dash.
        case smartPunctuation
        /// Is for a moment not a text field at all, one read in twenty.
        case flickers
        /// Hands on only the last 300 characters before the caret.
        case shortWindow
        /// Ends every read with a line break of its own, as some rich editors do.
        case trailingLineBreak
        /// Keeps Cotabby waiting 25 ms for every read, on the thread the keys are heard on.
        case answersSlowly
        /// Now and then does not act on the first Backspace of an edit.
        case losesABackspace
        /// Corrects some slips itself when their Space is typed, as macOS does in many boxes.
        case autocorrects
        /// Gives a sentence its capital as the first letter is typed.
        case capitalizes
        /// Is a document others write in: now and then a line appears above the writer's own.
        case isShared
        /// Draws a line begun with `> ` as a quote and takes the `>` out of the text, as Teams does.
        case drawsQuotes
        /// Stops telling about its text for a second or two now and then, answering every read with
        /// the same old one, and then shows everything at once.
        case freezes
        /// Has a quoted message above the text, as a reply in Teams does. The caret is told as Teams
        /// tells it, without the breaks between the blocks, and now and then from before the last key. A
        /// blank line is told as one break.
        case quotesAMessage
        /// Loses what is typed in the moment it needs to send a message and empty its box, as Teams does:
        /// those letters show behind the sent message and go with it.
        case losesKeysWhileSending
    }
    /// When the sent message leaves the box, with everything typed behind it by then.
    private var emptyAt: TimeInterval?

    /// Return in a chat box: the message goes and the box is empty, at once or a moment later.
    func send() {
        guard habits.contains(.losesKeysWhileSending) else { return set(before: "", after: "") }
        emptyAt = ProcessInfo.processInfo.systemUptime + 0.3
    }

    /// A quoted message as Teams tells it: the text shown, and the text its caret is counted in. A box that
    /// was emptied once has no joiner behind the quote any more.
    /// `uncounted`: how many characters of `counted` the caret's count passes over, besides the placeholder.
    private static let quotes: [(shown: String, counted: String, uncounted: Int)] = [
        ("SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\n\u{2060}", "SAM RIVERA12/29/26 8:40 PM\u{FFFC}see you there\u{2060}", 0),
        ("SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\n", "SAM RIVERA12/29/26 8:40 PM\u{FFFC}see you there", 0),
        (cutQuote("\n12/30/26 9:56 AM\n\n") + "\n\u{2060}", cutQuote("12/30/26 9:56 AM\u{FFFC}") + "\u{2060}", 1),
        (cutQuote("\n12/30/26 9:56 AM\n\n") + "\n", cutQuote("12/30/26 9:56 AM\u{FFFC}"), 1)
    ]

    /// A long message quoted, which the app cuts to two lines on the screen.
    private static func cutQuote(_ time: String) -> String {
        "SAM RIVERA" + time + "The trouble is that only a handful of files (around 10) have that label. "
            + "I would like to add it …through the settings, but I think it would take more over…"
    }
    /// With `quotesAMessage`: the message quoted is a long one, which the app cuts.
    var quotesALongMessage = false
    private let caretShortfall = CaretShortfall()
    private var timesEmptied = 0
    private var frozenUntil: TimeInterval = 0
    /// The last edit by Cotabby arrived without one of its Backspaces.
    private(set) var hasLostABackspace = false

    /// The writer moved to another box, or the app replaced this one: same text, another element.
    func replaceElement() {
        element += 1
        snapshot = shown(history[0].state)
        subject.send(snapshot)
    }

    init() {
        snapshot = Self.snapshot(before: "", after: "", element: 1)
        history = [(0, State())]
    }

    /// No read tells anything but what a test gives to `tell`, for a failure that needs its reads in one order.
    var tellsOnlyWhenAsked = false

    /// One read of the field as `before` and `after`, whatever it holds.
    func tell(before: String, after: String = "") {
        snapshot = shown(State(before: before, after: after))
        note("told …\(before.suffix(16).debugDescription)")
        subject.send(snapshot)
    }

    /// One read that finds no text field.
    func tellThereIsNoTextField() {
        snapshot = FocusSnapshot(
            applicationName: snapshot.applicationName, bundleIdentifier: snapshot.bundleIdentifier,
            capability: .unsupported("not a text field just now"), context: nil
        )
        subject.send(snapshot)
    }

    func refreshNow() {
        guard !tellsOnlyWhenAsked, ProcessInfo.processInfo.systemUptime >= frozenUntil else { return }
        shownUntil = max(shownUntil, ProcessInfo.processInfo.systemUptime - lagNow)
        let asOf = shownUntil
        while history.count > 1, history[1].since <= asOf { history.removeFirst() }
        let shown = history[0]
        reads += 1
        if habits.contains(.answersSlowly) { usleep(25_000) }
        if habits.contains(.flickers), reads % 20 == 0 {
            return tellThereIsNoTextField()
        }
        let next = self.shown(shown.state)
        guard snapshot.context?.precedingText != next.context?.precedingText
            || snapshot.context?.trailingText != next.context?.trailingText
            || snapshot.context?.selection.length != next.context?.selection.length else { return }
        snapshot = next
        note("read …\(next.context?.precedingText.suffix(16).debugDescription ?? "")")
        subject.send(snapshot)
    }

    /// The field gets focus: the tracker tells of it whatever the field holds.
    func focus() { subject.send(snapshot) }

    func invalidateTransientCaretCaches() {}

    func insert(_ suggestion: String) -> Bool {
        edit(to: before + suggestion)
        return true
    }

    /// The count is Backspace presses, and one press takes one character, however it is encoded.
    func replace(deletingUTF16Count presses: Int, with text: String) -> Bool {
        var presses = selected.isEmpty ? presses : max(0, presses - 1)
        edits += 1
        hasLostABackspace = !isWriterTyping && presses > 1 && habits.contains(.losesABackspace) && edits % 4 == 0
        if hasLostABackspace { presses -= 1 }
        edit(to: String(before.dropLast(presses)) + text)
        return true
    }

    private var edits = 0

    private func edit(to text: String) {
        let old = before
        set(before: text, after: after)
        if !isWriterTyping {
            note("EDIT …\(old.suffix(16).debugDescription) -> …\(text.suffix(16).debugDescription)")
            onEdit?(old, text)
        }
    }

    /// What the app makes of one typed character.
    func typeKey(_ character: Character) -> Bool {
        // The box is told of again with the first letter that stays in it, so nobody ever reads it empty.
        if let emptyAt, ProcessInfo.processInfo.systemUptime >= emptyAt {
            self.emptyAt = nil
            (before, after) = ("", "")
        }
        if habits.contains(.smartPunctuation) {
            if character == "\"" { return insert(before.last?.isWhitespace ?? true ? "“" : "”") }
            if character == "'" { return insert("’") }
            if character == "-", before.last == "-" { return replace(deletingUTF16Count: 1, with: "—") }
        }
        if habits.contains(.closesBrackets) {
            let pairs: [Character: String] = ["(": ")", "[": "]", "{": "}", "`": "`"]
            if pairs.values.contains(String(character)), after.first == character {
                set(before: before + String(character), after: String(after.dropFirst()))
                return true
            }
            if let closing = pairs[character] {
                set(before: before + String(character), after: closing + after)
                return true
            }
        }
        if habits.contains(.autocorrects), character == " " {
            let word = String(before.reversed().prefix(while: \.isLetter).reversed())
            if let right = Self.correctedByTheApp[word] { return replace(deletingUTF16Count: word.count, with: right + " ") }
        }
        if habits.contains(.capitalizes), character.isLowercase, selected.isEmpty,
           before.allSatisfy(\.isWhitespace) || before.hasSuffix(". ") || before.hasSuffix("? ") || before.hasSuffix("\n") {
            return insert(String(character).uppercased())
        }
        if habits.contains(.drawsQuotes), character == " ", before.split(separator: "\n", omittingEmptySubsequences: false).last == ">" {
            set(before: String(before.dropLast()) + " ", after: after)
            return true
        }
        if habits.contains(.isShared), changes % 37 == 0 { set(before: "Someone wrote this line.\n" + before, after: after, selected: selected) }
        return insert(String(character))
    }

    private static let correctedByTheApp = ["becuase": "because", "recieve": "receive", "untill": "until", "thier": "their", "alot": "a lot"]

    /// The app corrects a word some letters back, while the writer is already typing on.
    func correct(_ word: String, to right: String) {
        guard let range = before.range(of: word, options: .backwards) else { return }
        set(before: before.replacingCharacters(in: range, with: right), after: after)
    }

    /// Text that arrives without a key: dictated, or picked from the emoji viewer.
    func appear(_ text: String) { set(before: before + text, after: after) }

    private var parked: (element: UInt64, state: State) = (1_001, State())

    /// Command+Tab to another box and whatever is in it. Doing it again comes back to this one.
    func switchBoxes() {
        let here = (element, State(before: before, selected: selected, after: after))
        element = parked.element
        (before, selected, after) = (parked.state.before, parked.state.selected, parked.state.after)
        parked = here
        // A box is read as it is when it gets the caret; its past is nobody's.
        history = [(ProcessInfo.processInfo.systemUptime, State(before: before, selected: selected, after: after))]
        undoable = []
        snapshot = shown(history[0].state)
        note("switched to box \(element)")
        subject.send(snapshot)
    }

    func undo() -> Bool {
        guard let last = undoable.popLast() else { return false }
        set(before: last.before, after: last.after)
        undoable.removeLast()
        return true
    }

    private var undoable: [(before: String, after: String)] = []

    func set(before: String, after: String, selected: String = "") {
        if before.isEmpty, after.isEmpty, !self.before.isEmpty { timesEmptied += 1 }
        undoable = undoable.suffix(200) + [(self.before, self.selected + self.after)]
        (self.before, self.selected, self.after) = (before, selected, after)
        changes += 1
        history.append((ProcessInfo.processInfo.systemUptime, State(before: before, selected: selected, after: after)))
        // An app that tells nothing is found out by the tracker's own look at the field, every 80 ms.
        let untilLookedAt = habits.contains(.tellsNothing) ? Double(changes % 5) * 0.02 : 0
        if habits.contains(.freezes), changes % 90 == 45 {
            let seconds = changes % 180 == 45 ? 0.9 : 1.8
            frozenUntil = ProcessInfo.processInfo.systemUptime + seconds
            // The tracker's own look finds the text again once the app reports.
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.02) { [weak self] in self?.refreshNow() }
        }
        // The app tells Accessibility about the change when it gets to it, and Cotabby's focus
        // tracker reads the field then, whether or not a key is being waited for. A Tab no panel took
        // is such a change: nothing waits for it, and without this look it was never seen.
        DispatchQueue.main.asyncAfter(deadline: .now() + readLag + untilLookedAt + 0.005) { [weak self] in self?.refreshNow() }
    }

    private var lagNow: TimeInterval { unevenLags.isEmpty ? readLag : unevenLags[changes % unevenLags.count] }

    private var reads = 0

    /// The text as this app would report it.
    private func shown(_ state: State) -> FocusSnapshot {
        var (before, after) = (state.before, state.after)
        if habits.contains(.shortWindow) { before = String(before.suffix(300)) }
        if habits.contains(.trailingLineBreak), !before.isEmpty { after += "\n" }
        if habits.contains(.quotesAMessage) { (before, after) = underAQuote(before: before, selected: state.selected, after: after) }
        return Self.snapshot(before: before, after: after, element: element, selected: state.selected)
    }

    /// The text around the caret as Cotabby makes it out from what the app tells.
    private func underAQuote(before: String, selected: String, after: String) -> (before: String, after: String) {
        let quote = Self.quotes[(quotesALongMessage ? 2 : 0) + timesEmptied % 2]
        // It tells one break for a blank line in the reply.
        let (before, after) = (Self.withSingleBreaks(before), Self.withSingleBreaks(after))
        let shown = quote.shown + before + selected + after
        guard selected.isEmpty else { return (quote.shown + before, after) }
        // The breaks typed into the reply are counted, those between the blocks of the quote are not.
        let countedBefore = quote.counted.filter { $0 != "\u{FFFC}" } + before
        let isBehind = reads % 15 == 14 && !before.isEmpty
        let told = (countedBefore as NSString).length - quote.uncounted - (isBehind ? 1 : 0)
        let counted = quote.counted + before + after
        let placed = min(CaretAmongBlocks.offset(told, in: counted, shownAs: shown) ?? told, (shown as NSString).length)
        let caret = caretShortfall.corrected(placed, in: shown)
        let read = InvisibleTextBreaks.readable(shown, joinersEndLines: true) as NSString
        return (read.substring(to: caret), read.substring(from: caret))
    }

    private static func withSingleBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\n{2,}", with: "\n", options: .regularExpression)
    }

    private static func snapshot(before: String, after: String, element: UInt64, selected: String = "") -> FocusSnapshot {
        // Cut as the app cuts it: a long document's reads lose their beginning now and then.
        let caret = NSRange(location: (before as NSString).length, length: 0)
        let window = FocusSnapshotResolver.caretTextWindow(text: before, selection: caret).precedingText
        let context = CotabbyTestFixtures.focusedInputSnapshot(
            elementIdentifier: "field \(element)", role: "AXTextArea", precedingText: window, trailingText: after,
            selection: NSRange(location: (window as NSString).length, length: (selected as NSString).length), focusChangeSequence: element
        )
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
    /// The words it held when it was last up.
    private(set) var lastWords: [String] = []
    var isUp: Bool { !words.isEmpty }

    private var selectedIndex: Int?
    private var isSpellingBar = false
    var isOnTheWordAsTyped: Bool { isUp && isSpellingBar && selectedIndex == 0 }

    func show(offer: CandidateOffer, selectedIndex: Int, acceptKeyLabel: String) {
        (words, isSpellingBar, self.selectedIndex) = (offer.candidates, offer.isSpellingBar, selectedIndex)
    }
    func showWordStrip(words: [String], selectedIndex: Int?, caretRect: CGRect) { self.words = words }
    func setSelectedIndex(_ index: Int) { selectedIndex = index }
    func showFlash(typo: String, correction: String, caretRect: CGRect) {}
    func showSentenceFix(segments: [SentenceFixSegment], caretRect: CGRect, acceptKeyLabel: String) {}
    func showSentenceFlash(segments: [SentenceFixSegment], caretRect: CGRect) {}
    func showSentenceReview(_ review: SentenceReviewPresentation, caretRect: CGRect, acceptKeyLabel: String) { words = review.options }
    func hide() { (words, lastWords) = ([], words.isEmpty ? lastWords : words) }
}

/// Types into a `SimulatedField` the way the app's event taps see it: every key is heard first,
/// then either kept from the field (Tab on the strip, the Space a fix replaces) or typed into it.
@MainActor
final class SimulatedWriter {
    let field = SimulatedField()
    let strip = SimulatedPanel()
    let bar = SimulatedPanel()
    /// The card that asks once more about a slip typed past.
    let card = SimulatedPanel()
    private let cardController: SentenceCheckController
    private let rig: CoordinatorRig
    /// What the app keeps of the writer's fixes, to start a writer with a history and to read it back.
    let memory: PersonalCorrectionMemory
    private let stripController: WordPredictionController
    private let barController: CandidateListController
    private let idle = InlinePanelIdleTimer()
    /// Letters typed into a word that already had one, and how many of those had no help up.
    private(set) var lettersInsideAWord = 0
    private(set) var lettersWithNothingUp = 0
    /// The ends of the texts those stand at, to look into.
    private(set) var placesWithNothingUp: [String] = []
    /// What Return sent, in a chat box that empties when it does.
    private(set) var sent: [String] = []
    /// The words on the bar and the strip when the last key was pressed.
    private(set) var upAtTheLastKey: [String] = []
    /// A key Cotabby kept from the field: it has to lead to something.
    private(set) var wasOnTheWordAsTyped = false
    /// What the training record says about the last word finished with no strip up.
    private(set) var lastReasonForNoStrip = "none given"
    var onKeyKept: ((_ event: CapturedInputEvent, _ forAFix: Bool) -> Void)?
    /// A pick was waiting for the app, the writer typed on, and it was given up.
    var onPickGivenUp: (() -> Void)?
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
            qualityMetricsStore: SuggestionQualityMetricsStore(userDefaults: defaults), idle: idle
        )
        let strip = WordPredictionController(
            panel: self.strip, focusModel: field, inserter: field,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true }, learn: { _ in },
            isSpellingPending: { [weak coordinator] in coordinator?.isSpellingPendingForLastKey ?? false },
            isAnotherPanelUp: { [weak coordinator] in coordinator?.isInlinePanelOwningKeys ?? false }, idle: idle
        )
        // From here on, the same lines as `CotabbyAppEnvironment`.
        coordinator.personalCorrectionMemory = memory
        coordinator.candidateOfferPresenter = bar
        coordinator.wordPredictionPresenter = strip
        coordinator.canTakeKeyForFix = { true }
        let card = SentenceCheckController(
            panel: self.card, focusModel: field, inserter: field, client: OpenAICompatibleAPIClient(),
            configurationProvider: { throw CancellationError() }, apiKeyProvider: { nil }, rateGovernor: nil,
            isEnabled: { false }, knownTerms: { nil }, acceptKeyLabel: { "Tab" }, isWordAcceptKey: { $0.keyCode == 48 },
            qualityMetricsStore: SuggestionQualityMetricsStore(userDefaults: defaults)
        )
        card.passedOfferRules = .init(
            isEnabled: { true }, isStillASlip: { [weak coordinator] in coordinator?.isStillASlip($0) ?? false },
            isBehindTheKeys: { [weak strip] in strip?.isBehindTheKeys($0) ?? false },
            isAnotherPanelUp: { [weak bar] in bar?.isShowingChoices ?? false }
        )
        card.onWillShowFix = { [weak coordinator] in coordinator?.standDownForInlinePanel() }
        card.onCommitted = { [weak coordinator] in coordinator?.schedulePredictionAfterHostPublishDelay() }
        card.onReviewChoice = { _ = memory.recordReviewChoice(typed: $0, previous: $1, chosen: $2, isRealWord: false) }
        coordinator.sentenceFixPresenter = card
        coordinator.emojiInputObserver = { [weak bar, weak card, weak strip, idle] event in
            // Every key tells the panels the writer is there, as `InlineCommandCoordinator` does.
            idle.noteActivity()
            return bar?.observe(event) == true || card?.observe(event) == true || strip?.observe(event) == true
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
        card.start()
        (self.rig, barController, stripController, self.memory) = (rig, bar, strip, memory)
        cardController = card
        // Why a pick typed nothing, in the trail of a session that failed.
        strip.onNote = { [weak field, weak self] note in
            if note.kind == "pickMiss" { field?.note("MISS strip, \(note.how ?? "")") }
            if note.kind == "pickMiss", note.how == "keyFollowed" { self?.onPickGivenUp?() }
            if note.kind == "noStrip" { self?.lastReasonForNoStrip = note.how ?? "" }
        }
        bar.onNote = { [weak field] note in if note.kind == "pickMiss" { field?.note("MISS bar, \(note.how ?? "")") } }
        field.focus()
    }

    func stop() {
        rig.coordinator.cancelPredictionWork()
        idle.stop()
        stripController.stop()
        barController.stop()
        cardController.stop()
    }

    // MARK: - Keys

    /// One key and a pause of its own behind it.
    func type(_ character: String, then pause: Duration) async {
        let usual = pace
        pace = pause
        await type(character)
        pace = usual
    }

    func type(_ text: String) async {
        for character in text {
            await press(Self.event(for: character)) { $0.typeKey(character) }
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
            await press(slot == 0 ? Self.key(48) : Self.optionDigit(slot)) { $0.typeKey(slot == 0 ? "\t" : Self.optionSymbol(slot)) }
            await settle()
            return
        }
        await type(" ")
    }

    /// Takes `fix` from the spelling bar for the word at the caret. False when no bar offers it.
    func takeFromTheBar(_ fix: String) async -> Bool {
        for _ in 0..<60 where !bar.words.contains(fix) { try? await Task.sleep(for: .milliseconds(10)) }
        guard let slot = bar.words.firstIndex(of: fix) else { return false }
        await press(Self.optionDigit(slot)) { $0.typeKey(Self.optionSymbol(slot)) }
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

    private func moveCaret(before: String, after: String, selected: String = "") async {
        // A panel that is up hears of a click outside it before the app's own listener does.
        for panel in [bar, card, strip] where panel.isUp { panel.onClickOutside?() }
        stripController.notePointerDown()
        field.set(before: before, after: after, selected: selected)
        field.refreshNow()
        // A hand takes about half a second from the mouse back to the keys.
        try? await Task.sleep(for: .milliseconds(450))
    }

    private func press(_ event: CapturedInputEvent, typing: (SimulatedField) -> Bool) async {
        upAtTheLastKey = bar.words + card.words + strip.words
        wasOnTheWordAsTyped = bar.isOnTheWordAsTyped
        field.note("key \(event.characters.isEmpty ? "#\(event.keyCode)" : event.characters.debugDescription), by the keys …\(stripController.textAfterKeys(typing: "").map { $0.suffix(16).debugDescription } ?? "unknown")")
        _ = rig.coordinator.handleInputEvent(event)
        let key = InputMonitorKeyEvent(keyCode: event.keyCode, characters: event.characters, flags: event.flags)
        var decision = barController.decideCaptureKey(key)
        if decision == .notHandled { decision = cardController.decideCaptureKey(key) }
        if decision == .notHandled { decision = stripController.decideCaptureKey(key) }
        let isTakenForAFix = decision == .notHandled && rig.coordinator.fixInPlaceOfLastKey != nil
            && rig.coordinator.typeFixInPlaceOfKey()
        if decision != .consume, !isTakenForAFix {
            field.isWriterTyping = true
            _ = typing(field)
            field.isWriterTyping = false
        } else {
            // A strip that went away for being left alone answers one more Tab for a second.
            if !isTakenForAFix, upAtTheLastKey.isEmpty { upAtTheLastKey = strip.lastWords }
            field.note("kept \(isTakenForAFix ? "for a fix" : "for a pick")")
            onKeyKept?(event, isTakenForAFix)
        }
        try? await Task.sleep(for: pace)
    }

    // MARK: - For a writer who does anything at any time

    /// Tab, whatever is up. When no panel takes it the app gets it, and this one types a tab.
    func tab() async { await press(Self.key(48)) { $0.typeKey("\t") } }

    /// A key held down: pressed once, then the repeats macOS makes of it, some thirty a second.
    func hold(_ character: Character?, repeats: Int) async {
        var event = character.map(Self.event(for:)) ?? CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])
        let kept = pace
        for count in 0...repeats {
            event.isRepeat = count > 0
            pace = count == 0 ? .milliseconds(250) : .milliseconds(33)
            await press(event) { field in character.map(field.typeKey) ?? field.replace(deletingUTF16Count: 1, with: "") }
        }
        pace = kept
    }

    /// Option+arrow: over the word and the spaces next to it.
    func jumpAWord(left isLeft: Bool) async {
        await press(CapturedInputEvent(kind: .navigation, keyCode: isLeft ? 123 : 124, characters: "", flags: .maskAlternate)) { field in
            let text = field.text, side = isLeft ? String(field.before.reversed()) : field.after
            let moved = side.prefix { !$0.isLetter }.count
            let jump = moved + side.dropFirst(moved).prefix { $0.isLetter || $0 == "'" }.count
            let caret = field.before.count + (isLeft ? -jump : jump)
            field.set(before: String(text.prefix(caret)), after: String(text.dropFirst(caret)))
            return true
        }
    }

    /// Command+Delete: the line before the caret.
    func deleteLine() async {
        await press(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: .maskCommand)) { field in
            let line = field.before.reversed().prefix { !$0.isNewline }.count
            return field.replace(deletingUTF16Count: line, with: "")
        }
    }

    /// A double click: the word under the mouse is selected, and the next key takes its place.
    func selectAWord(at offset: Int) async {
        let text = field.text
        let isPart: (Character) -> Bool = { $0.isLetter || $0 == "'" }
        let start = offset - text.prefix(offset).reversed().prefix(while: isPart).count
        let word = text.dropFirst(start).prefix(while: isPart)
        await moveCaret(before: String(text.prefix(start)), after: String(text.dropFirst(start + word.count)), selected: String(word))
    }

    /// Command+A.
    func selectAll() async {
        await press(CapturedInputEvent(kind: .shortcutMutation, keyCode: 0, characters: "", flags: .maskCommand)) { field in
            field.set(before: "", after: "", selected: field.text)
            return true
        }
    }

    /// A click on a word of the strip or the bar. False when neither is up.
    func clickASlot(_ slot: Int) async -> Bool {
        guard let panel = [bar, strip].first(where: \.isUp), panel.words.indices.contains(slot) else { return false }
        (upAtTheLastKey, wasOnTheWordAsTyped) = (bar.words + strip.words, false)
        field.note("click on slot \(slot)")
        panel.onSelectIndex?(slot)
        try? await Task.sleep(for: .milliseconds(450))
        return true
    }

    /// A click on a word of the strip or the bar as the app hears it: the listen-only tap reports
    /// the mouse-down to the strip first, as it does for every click, and the panel then picks.
    func clickAPanelWord(_ slot: Int) async -> Bool {
        stripController.notePointerDown()
        return await clickASlot(slot)
    }

    /// Option and a digit for the strip's or the bar's slot, whatever is up.
    func chooseSlot(_ slot: Int) async { await press(Self.optionDigit(slot)) { $0.typeKey(Self.optionSymbol(slot)) } }

    func escape() async {
        await press(CapturedInputEvent(kind: .dismissal, keyCode: 53, characters: "", flags: [])) { _ in true }
    }

    /// Command+Z: the field goes back to what it held before the last change.
    func undo() async {
        await press(CapturedInputEvent(kind: .shortcutMutation, keyCode: 6, characters: "", flags: .maskCommand)) { $0.undo() }
    }

    /// Return that starts a new line, pressed without waiting for anything.
    func newLine() async { await type("\n") }

    /// Return in a chat box, pressed without waiting for anything.
    func sendAtOnce() async {
        await press(Self.event(for: "\n")) { field in
            self.sent.append(field.text)
            field.send()
            return true
        }
    }

    /// A click somewhere in the text while the last keys are still on their way.
    func clickAtOnce(at offset: Int) async {
        let text = field.text
        await moveCaret(before: String(text.prefix(offset)), after: String(text.dropFirst(offset)))
    }

    private static func trailingLetters(_ text: String) -> Substring {
        text[(text.lastIndex { !$0.isLetter }.map { text.index(after: $0) } ?? text.startIndex)...]
    }

    private static func key(_ code: CGKeyCode) -> CapturedInputEvent {
        CapturedInputEvent(kind: .other, keyCode: code, characters: "", flags: [])
    }

    /// What Option with that digit types in an app that is given the key.
    private static func optionSymbol(_ slot: Int) -> Character { ["¡", "™", "£", "¢", "∞"][slot] }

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
