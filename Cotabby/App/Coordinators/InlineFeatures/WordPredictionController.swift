import Combine
import CoreGraphics
import Foundation
import Logging

/// File overview:
/// Owns the next-word strip: up to five likely words shown above the caret while typing. Tab types
/// the first (most likely) word and the strip at once predicts the word after it, so a sentence can
/// be built by pressing Tab instead of spelling each word; Option+2…5 type the others. Tab means
/// "yes, that" everywhere: here, on the spelling bar, and on the sentence card. Return and Escape
/// reach the app (Escape also hides the strip until the next word).
///
/// The arrow keys move the highlight, as they do on the spelling bar and the sentence card: Right
/// steps to the next word, Left steps back, and Tab or Return then types the highlighted word. The
/// strip is on screen most of the time, so the first arrow is only taken when the app has little
/// use for it: Right, with the caret at the end of its line (`caretEndsItsLine`) or at the end of a
/// word being typed inside one (`isFinishingAWordInsideTheLine`). That press moves
/// the highlight off the first word, and from then on the writer is choosing: Right and Down step
/// forward, Left and Up step back. Everywhere else the arrows stay caret movement and hide the
/// strip: any arrow with text after the caret on its line and no word being typed before it, and
/// Left, Up or Down before a Right.
///
/// The end of a line used to count only at the end of the whole field, because with a line below
/// Right steps onto that line and a strip that kept taking it left the caret stuck. In a note
/// that meant the arrows moved through the choices at the last line and nowhere above it, which
/// reads as "the arrows do not work". Now the strip takes Right at the end of any line and gives
/// it back at the last word: with a line to step onto, the highlight does not wrap round, the
/// strip steps aside and the caret moves (`forwardArrowStepsAlongTheStrip`).
///
/// Why this layout: simulated on 3,000 held-out sentences (`cotabby-spell --ksr`, `UI_COST`), one key
/// for word 1 plus a chord for the rest saves 51% of keystrokes; the earlier Tab-to-highlight then
/// Return design saved 26%, because every pick cost at least two keys.
///
/// It is its own controller, not a mode of `CandidateListController`, because its lifecycle is the
/// opposite of that list's: the spelling bar is an interruption that owns navigation keys until the
/// writer decides, while the strip is ambient and visible most of the time. The spelling bar and the
/// sentence card are earlier capture participants, so while either is up it gets Tab first; the
/// typo gate also hides the strip whenever a word needs fixing. While predictions are on the strip
/// replaces ghost text (`replacesGhostText`), so Tab has exactly one meaning.
///
/// Data flow: `SuggestionCoordinator` calls `noteTypedText` after each keystroke settles and the
/// typo gate lets the word through; this controller predicts (`NextWordPredictor` through the
/// injected closure), shows or hides the strip, learns finished sentences into
/// `PersonalPhraseModel`, and types a picked word through the shared inserter.
///
/// A pick deletes the letters typed so far and types the word, so a pick planned against the wrong
/// text is wrong text in the writer's document. Three rules keep that from happening:
/// - The strip completes the word that ends at the caret. With a letter or digit right after the
///   caret the writer is editing inside a word and there is no strip (`caretIsInsideAWord`); with
///   anything else after it on the line the pick types the word without its space, which the text
///   already there provides.
/// - A pick acts only when the field holds the text the strip was drawn for (`textToReplace`).
///   Accessibility reports a key some time after it was typed (30–400 ms in Chromium and Electron
///   apps), so a read can be older than the strip. `keys` follows the keys themselves: a field
///   that is only behind them gets the pick typed from the keys, and one that holds other text
///   gets none, instead of backspaces counted against text the field no longer holds.
/// - Every blind edit is checked against the field afterwards, and one that left letters behind
///   is put right (`checksLastEdit`).
/// - What is remembered about a text belongs to the field it was read in (`enterField`): Escape, a
///   strip held back, a picked space and the line Return would learn all end with their field.
///
/// The strip is drawn from the keys, not from the field. A host tells Accessibility about a key
/// some time after it was typed, and in the apps this writer lives in (Electron and Chromium) that
/// is often longer than the gap to the next key, so a strip that waited for the field stood a
/// letter or three behind the word, and after a hyphen or a slash still completed the word before
/// it. `predictAhead` therefore predicts for the text every key must leave (`keys.text`) the
/// moment the key is seen, and takes the strip down when that text has nothing to complete. The
/// read of the field that follows confirms it, corrects it, or (most often) finds it already drawn.
@MainActor
final class WordPredictionController: WordPredictionPresenting, InlineCaptureParticipant {
    struct Showing: Equatable {
        let prediction: NextWordPrediction
        var caretRect: CGRect
        var focusChangeSequence: UInt64
        /// Drawn for text the field has not been read to hold: a key was typed since the last read
        /// (the strip may already be the one for that key, see `predictAhead`). A pick reads the
        /// field first.
        var isStale = false
        /// Predicted for the text a pick is about to leave in the field, before the host has
        /// reported that text (see `textToReplace`).
        var followsPick = false
    }

    private struct PendingDecision {
        let keyCode: CGKeyCode
        let consume: Bool
    }

    /// A blind edit waiting to be checked against the field.
    private struct EditToCheck {
        let pick: PickLeftover.Pick
        /// `pick`, `pickFromKeys`, `fix` or `repair`, for the training record. A pick that sent
        /// no Backspace (it typed a whole word after a space, or the rest of one) is
        /// `pickAdded` or `pickFromKeysAdded`.
        let what: String
        let typedAt: UInt64
        /// Reads so far that showed the edit without the writer's last keys.
        var readsOnItsWay = 0

        /// A repair is checked and never repaired again: two edits that both went wrong are a
        /// field Cotabby does not understand, and a third would be a loop.
        var isRepair: Bool { what == "repair" }
    }

    /// Why a pick the writer asked for typed nothing. The raw values go to the training record.
    private enum PickMiss: String {
        /// The strip no longer listed the word when the pick ran.
        case wordGone
        /// Tab came after the space that finished the word and before the strip for the next
        /// word was drawn: the strip on screen was still the finished word's.
        case wordFinished
        /// The field read as text the keys did not leave, twice.
        case fieldChanged
        /// The field still lacks letters typed long ago: the app did something else with them.
        case hostNeverCaughtUp
        case caretInsideWord
        /// The letters to delete take a number of Backspaces that depends on the app.
        case uncountable
        /// Another edit of Cotabby's own was still landing, also on the second try.
        case editInFlight
        case notTyped
        /// The writer typed on while the pick waited for its second try.
        case keyFollowed
        /// The key that picked went on to the app as well: the tap that keeps a key from the
        /// app had been switched off by macOS (see `noteClaimedKeyReachedTheApp`).
        case keyReachedTheApp
    }

    /// One text field, by the two things that name it. Neither is reliable alone (see
    /// `enterField`).
    private struct Field {
        /// `FocusTracker`'s number for the field. It also moves on when the same field changes
        /// its frame.
        var sequence: UInt64
        /// The Accessibility element's identifier; nil until a snapshot of the field was seen.
        var element: String?
    }

    private enum KeyCode {
        static let returnKey: CGKeyCode = 36
        static let keypadEnter: CGKeyCode = 76
        static let escape: CGKeyCode = 53
        static let space: CGKeyCode = 49
        static let delete: CGKeyCode = 51
        static let tab: CGKeyCode = 48
        /// `V`, which pastes with Command.
        static let pasteV: CGKeyCode = 9
        static let left: CGKeyCode = 123
        static let right: CGKeyCode = 124
        static let down: CGKeyCode = 125
        static let up: CGKeyCode = 126
        static let arrows: Set<CGKeyCode> = [123, 124, 125, 126]
        /// Home, Page Up, End and Page Down. They move the caret as the arrows do (in Chromium and
        /// Electron fields End goes to the end of the line), but arrive as `.other`: macOS gives
        /// them a control code for a character, not an arrow's private-use one.
        static let caretJumps: Set<CGKeyCode> = [115, 116, 119, 121]
        /// Option+1…5, left to right.
        static let digits: [CGKeyCode] = [18, 19, 20, 21, 23]
    }

    private let panel: any CandidateListPanelPresenting
    private let focusModel: any SuggestionFocusProviding
    private let inserter: any SuggestionInserting
    private let predict: (String) -> NextWordPrediction?
    private let isEnabled: () -> Bool
    private let learn: (String) -> Void
    /// True when the spelling gate has already decided to fix, or put its bar on, the word the
    /// last key produced.
    private let isSpellingPending: () -> Bool
    /// How long a finished sentence must stay in the field unchanged before it is learned.
    private let learnDelay: TimeInterval
    /// True while the language model is working on its answer for this text (see `showOrAwait`).
    private let isLanguageModelPending: (String) -> Bool
    /// The longest the strip waits for that answer before showing the table's order instead.
    private let languageModelWait: () -> TimeInterval
    /// True while the spelling bar or the sentence card is on screen: the strip is never drawn
    /// under either, also not from a key (see `predictAhead`).
    private let isAnotherPanelUp: () -> Bool
    /// Takes the strip down when the writer stops typing and keeps it down until the next key.
    private let idle: InlinePanelIdleTimer

    private(set) var showing: Showing?
    /// The slot the writer moved the highlight to with the arrow keys; nil until they do, and again
    /// as soon as the strip shows different words.
    private(set) var arrowedSlot: Int? {
        didSet { isOnTheFirstWordByWrapping = false }
    }
    /// The highlight is on the first word because Right went round from the last one
    /// (`backwardArrowStepsAlongTheStrip`).
    private var isOnTheFirstWordByWrapping = false
    /// Whether the tap that keeps keys from the app is off at this moment. The app asks the
    /// key monitor; a test says.
    var isConsumingTapOff: () -> Bool = { false }

    /// The strip that was last taken down: why, when, and the word its ring was on. A Tab that
    /// comes a moment later goes to the app (focus leaves the message box, or a tab is typed),
    /// and to the writer that is "the strip showed the word and Tab did not type it". Six days
    /// of their record held one failed pick in eight hundred and nothing about this, because a
    /// Tab with no strip up was nobody's business. Now the record hears of it, with the reason
    /// (`noteTabWithNoStrip`).
    private struct GoneStrip {
        let reason: String
        let uptime: UInt64
        let word: String
        /// The text up to the word the strip was for. Without it the note of the Tab could
        /// not be put in its sentence when the record is read, and came out loose. Kept as it
        /// was shown: the sentence is cut out of it only if a Tab does come, which is rare,
        /// and a strip is hidden many times a minute.
        let textBefore: Substring
    }
    private var lastGone: GoneStrip?
    /// A Tab this long after a strip went is still about that strip.
    private static let tabStillMeansTheStripNanoseconds: UInt64 = 2_000_000_000

    /// The strip the idle timer took down, kept for one more second for Tab alone.
    ///
    /// The strip goes five seconds after the last key. A writer who reads five words slowly
    /// and then decides presses Tab around that moment, and a Tab a tenth of a second late
    /// went to the app: the word was not typed and, in a chat app, focus left the message box.
    /// Nothing is drawn during this second. Tab types the word the ring was on, after the
    /// usual read of the field; any other key, a click or another field ends it.
    private struct GraceStrip {
        var strip: Showing
        let arrowedSlot: Int?
        let ringedSlot: Int
    }
    private var graceStrip: GraceStrip?
    private var graceEnds: DispatchWorkItem?
    var tabGraceAfterIdleSeconds: TimeInterval = 1.0
    private var pendingDecision: PendingDecision?
    /// The key that last picked a word, until another key is pressed. macOS repeats a key held
    /// down, and each repeat of this one is taken from the app and does nothing (`claimsRepeat`).
    private var heldPickKey: CGKeyCode?
    /// Numbers the keys taken with `claim`, and which key (by `keysSeen`) the last was taken at.
    private var claimsMade = 0
    private var keysSeenAtLastClaim: UInt64 = 0
    private var keyCodeOfLastClaim: CGKeyCode?
    /// The claim whose key reached the app all the same; its action is dropped.
    private var claimWhoseKeyReachedTheApp: Int?
    /// How many keys the writer has typed since they last pasted into this field; nil when
    /// nothing was pasted. Pasted text is somebody else's sentence as often as not (a quoted
    /// line, a message being forwarded), and sent with Return it used to be learned as the
    /// writer's own habit and written to the training record. Nothing is learned until the
    /// writer has typed `keysThatMakeTextTheWriters` keys after it: by then the sentence that
    /// ends next is at least partly theirs.
    private var keysSincePaste: Int?
    private static let keysThatMakeTextTheWriters = 10

    /// The letters typed in a row at the caret since it last moved by other means (a click, an
    /// arrow, a pick, another field) or since any key that is not a letter. See
    /// `isNewWordInFrontOfTheNext`.
    private var wordTypedAtTheCaret = ""
    /// A space was typed here, by a pick or by the writer, after a new word typed in front of
    /// another (`my word |name`). The caret then stands between words, and the next word can be
    /// typed or picked there too. Cleared like `wordTypedAtTheCaret`, by anything but a letter.
    private var spaceTypedInFrontOfText = false
    private var isTextMostlyPasted: Bool {
        keysSincePaste.map { $0 < Self.keysThatMakeTextTheWriters } ?? false
    }
    /// Return was pressed on pasted text. If the field reads empty next, the line was sent and
    /// the paste went with it; if not (an editor, a note), the pasted line is still the text.
    private var isPastedLineBehindReturn = false

    /// The picked text as it stood before the last closing mark was moved against it, while
    /// `pickedText` holds the text with that mark. A read that still shows this older text is
    /// the app being behind the first mark, and a second mark (`).`) is moved all the same.
    private var textBeforeLastMark: String?
    /// Counts the mouse buttons pressed. A mark waiting to be moved against a pick compares it:
    /// a click in between may have put the caret anywhere, and no read of the field is certain
    /// to have noticed by then (after a slow read the tracker rests and hands back the old one).
    private var pointerDowns = 0
    /// The last edit typed blind (a pick, an automatic fix, a repair of one), until a read of the
    /// field has said whether it landed (`checksLastEdit`).
    private var editToCheck: EditToCheck?
    /// The focus provider's count of reads the app left unanswered, as last carried into the
    /// record of a word (`StripUse.Timing.missed`).
    private var unansweredReadsNoted = 0
    /// Escape hides the strip until the next word starts.
    private var isSuppressed = false
    /// The field's text when Return was last followed as "the field is empty now", until a
    /// read shows something else. See `textAfterKeys`.
    private var textBeforeUnconfirmedReturn: String?
    private var lastLearnedSentence: String?
    /// The last sentence that ended a line Return was pressed on (see `learnSentLine`).
    private var sentSentence: String?
    /// The text before the caret at the last settled keystroke; read when Return sends a line.
    private var lastNotedText = ""
    /// The field the text state here was read in; nil when no supported field has focus. See
    /// `enterField`.
    private var field: Field?
    /// Where the caret stood at the last read of this field: where a strip goes that is drawn from
    /// a key while none is up. A key moves the caret by a letter, and the next read places the
    /// strip exactly.
    /// The text whose strip was held for the language model until the wait ran out
    /// (`showOrAwait`); nil once the answer is in or another word is begun.
    private var textHeldTooLong: String?
    private var lastCaretRect: CGRect?
    /// Where the caret stands when this field is empty, from the last read that showed it so.
    /// After Return in a chat app the caret is back there before any read says so, and the
    /// caret remembered from the end of the sent line is a whole line off: the strip for the
    /// first word of the next message was drawn where the last message ended.
    private var caretRectInTheEmptyField: CGRect?
    /// The text before the caret as the keys say it must be by now, and the states it passed
    /// through since the field was last read (`TextFromKeys`). It is never typed from; it is
    /// what a read of the field is held against, to tell a host that has published the writer's
    /// last keys from one that has not, and what the strip is predicted for at each key.
    private var keys = TextFromKeys()
    /// The characters the last believed read showed after the text the keys left, a moment after
    /// a key: keys the app already had and Cotabby had not heard yet. Its main thread was busy
    /// (often with that very read), and the read was taken as the text before their keys were.
    /// Each key that types the next of these characters is already in `keys` and is not applied
    /// again: it used to be, and the letter was doubled (`goo` for `go`) until a read that did
    /// not count as an earlier state put it right, as much as a second later.
    private var shownBeforeHeard = ""
    /// The key being heard is the next character of `shownBeforeHeard` (set in `noteKeyHeard`).
    private var isKeyAlreadyInTheText = false
    /// Uptime of the last key seen, for the key-to-strip latency in the debug log.
    private var lastKeyUptimeNanoseconds: UInt64?
    /// Uptime of the last key seen, kept (the one above is used up by the strip it times): how
    /// long ago the writer typed decides whether a field that lacks the last keys is only late.
    private var lastKeyUptimeForLag: UInt64?
    private var lastPointerDownUptime: UInt64?
    /// Uptime of the last key that went on to the app and changed the text. Unlike the one
    /// above it does not move with the key that picks, so a pick can ask how long the app has
    /// had to show the letters before it.
    private var lastTypingKeyUptime: UInt64?
    /// The text before the caret that the strip on screen was predicted for. It can be a key ahead
    /// of `lastNotedText` (see `predictAhead`); a redraw must predict for the same text.
    private var shownText = ""
    /// A strip that is ready to draw but waiting for the language model's order (`showOrAwait`).
    private var awaited: (showing: Showing, text: String)?
    private var awaitTimeout: DispatchWorkItem?
    /// The field's text right after a pick typed a word and its space; cleared by the next key.
    private var pickedText: String? {
        // Stamped when a pick sets it, not when it is cleared: the key after the pick clears it
        // first and asks how old it is second, and a clock restarted by the clearing answered
        // "just now" every time, so a Space typed a minute later was still swallowed.
        didSet {
            if pickedText != nil { pickedAtUptime = DispatchTime.now().uptimeNanoseconds } else { textBeforeLastMark = nil }
        }
    }
    /// When `pickedText` was set. The next key is only treated as "the key after the pick" for
    /// `longestPickFollowNanoseconds`: a click moves the caret without a key, and a Space typed
    /// at the new place a while later was swallowed as the habit Space after the pick.
    private var pickedAtUptime: UInt64 = 0
    private let longestPickFollowNanoseconds: UInt64
    /// How long after the last key an app that has stopped telling about its text is waited for
    /// (`isFrozen`).
    private let longestFreezeNanoseconds: UInt64
    /// Counts the keys seen. A pick that is waiting for its second try (`retryPick`) belongs to
    /// the key that asked for it and is dropped when another key follows.
    private var keysSeen: UInt64 = 0
    /// Of those, the Spaces and the marks kept from the app after a pick (`claimPunctuationAfterPick`).
    private var spacesTakenAfterPicks: UInt64 = 0
    private var marksTakenAfterPicks: UInt64 = 0
    /// The keys heard that may have changed the text since a pick. A Space pressed ten milliseconds
    /// after the comma is kept from the app; counted as a key the app had, it stopped the comma
    /// from being moved, and was itself lost (`can ,and`).
    private var keysPastThePick: UInt64 { keysSeen &- spacesTakenAfterPicks &- marksTakenAfterPicks }
    private var settleOnTheField: DispatchWorkItem?
    /// Set for the one pick whose field was believed on its second look with the keys knowing
    /// no text (`refreshIfStale`). That pick deletes the letters it completes and types the
    /// whole word, where it would otherwise only add the rest.
    private var aKeyMayHaveGoneUnheard = false
    /// True from the moment the keys were started again from a quiet field until the next key or
    /// click: with nobody typing, each new read is what the field holds (`settleOnTheFieldOnceQuiet`).
    private var keysFollowTheField = false
    /// When the words on the strip last changed, and how long they count as not yet read.
    private var wordsShownAtUptime: UInt64 = 0
    private static let longestUnreadStripNanoseconds: UInt64 = 200_000_000
    private var wordsBeforeALateAnswer: (words: [String], changedAt: UInt64)?
    private static let reactionNanoseconds: UInt64 = 300_000_000
    /// A pick has been asked for and has not run yet (it runs a turn of the run loop later, or
    /// when Option is let go). A second Tab in that gap, pressed because the first seemed to do
    /// nothing while the Mac was busy, is taken and does nothing more: it used to ask for the
    /// same word again, which by then was gone from the strip, and the strip was hidden for it.
    private var isPickQueued = false
    /// The queued pick is a Tab's or Return's, which runs on the main queue's next turn, and not
    /// Option+digit's, which waits for Option to be let go. A block queued behind the first kind
    /// runs after it (`claimSpaceBehindAQueuedPick`).
    private var isPickQueuedForTheNextTurn = false
    /// Uptime until which a key counts as held down: set by each key-down macOS repeats, a
    /// little longer than the gap to the next one (`noteKeyHeldDown`).
    private var keyHeldUntilUptimeNanoseconds: UInt64 = 0
    private var keyReleasedCheck: DispatchWorkItem?
    /// The text has been made unknown for the key that was held: by the check, or by the next key,
    /// which can come before it.
    private var isHoldSettled = true
    /// How long after the last repeated key-down the key is taken to be let go. The default
    /// repeat gap is 90 ms and the fastest 30.
    private let heldKeyQuiet: TimeInterval
    private var cancellables = Set<AnyCancellable>()

    var onCaptureStateChanged: (() -> Void)?
    /// The writer clicked or moved to another field: they are back, and may type in a moment.
    var onWriterReturned: (() -> Void)?
    /// The caret came to rest somewhere with nothing typed there yet, with this text before it.
    var onCaretAtRest: ((_ textBefore: String) -> Void)?
    /// The arrows put the ring on a word: the text as Tab would leave it. Only the strip's first word is
    /// read ahead with the letters, and after a pick of another the next strip was late 63 times in 68.
    var onPickForeseen: ((_ textAfterThePick: String) -> Void)?
    /// Invoked after a picked word has been typed, so the suggestion pipeline re-reads the field.
    var onCommitted: (() -> Void)?
    /// Invoked when a held key has been let go, so the field is read once and the strip drawn
    /// for what the key left.
    var onHeldKeyReleased: (() -> Void)?
    /// A sentence the writer finished and left standing (it was still in the field, unchanged, after
    /// `learnDelay`, so any fix made to it had already landed), or a chat line sent with Return.
    /// The opt-in training record listens here.
    ///
    /// The second value is the text before the caret when the sentence was finished or sent.
    /// The listener cuts the sentence's context from it. It is handed over, not read by the
    /// listener, because by the time a sentence has settled the field may be empty: a sent
    /// message is cleared at once, and no sentence that ended in a period had any context saved.
    var onSentenceSettled: ((_ sentence: String, _ textBefore: String) -> Void)?
    /// What the strip showed for a word the writer has just finished or picked, and which slot was
    /// taken if any (`StripUseTracker`). The opt-in training record listens here; it is how the
    /// record knows the strip was wrong, or right and ignored, and not only when it was used.
    var onStripUse: ((StripUse) -> Void)?
    /// The writer typed a space or a line break after a username, an address or anything else
    /// with symbols or digits in it (`RecentWords.tokenFinished`), which `onStripUse`'s letter
    /// words never carry. Not for pasted text.
    var onTokenFinished: ((String) -> Void)?

    private func noteTokenFinished(between before: String, and now: String) {
        guard !isTextMostlyPasted, let finished = RecentWords.tokenFinished(before: before, now: now) else { return }
        onTokenFinished?(finished)
    }
    private var stripUse = StripUseTracker()
    /// Something the training record should know that is not a word's strip history: whether a
    /// blind edit landed, and why a pick typed nothing (`TrainingNote`).
    var onNote: ((TrainingNote) -> Void)?
    /// The last reason the strip was taken down or not drawn, for the record's `noStrip` note.
    /// One of the fixed phrases passed to `hide(because:)`, never text from the field.
    private(set) var lastHideReason: String?
    /// Whether an input method is composing (Japanese, Chinese, Korean). See `claimHighlightedWord`.
    var isComposingIME: @MainActor () -> Bool = { false }

    init(
        panel: any CandidateListPanelPresenting,
        focusModel: any SuggestionFocusProviding,
        inserter: any SuggestionInserting,
        predict: @escaping (String) -> NextWordPrediction?,
        isEnabled: @escaping () -> Bool,
        learn: @escaping (String) -> Void,
        isSpellingPending: @escaping () -> Bool = { false },
        learnDelay: TimeInterval = 0.8,
        isLanguageModelPending: @escaping (String) -> Bool = { _ in false },
        languageModelWait: @escaping @autoclosure () -> TimeInterval = LanguageModelWait.shortest,
        isAnotherPanelUp: @escaping () -> Bool = { false },
        idle: InlinePanelIdleTimer? = nil,
        heldKeyQuiet: TimeInterval = 0.15,
        pickFollow: TimeInterval = 5,
        longestFreeze: TimeInterval = 5
    ) {
        longestFreezeNanoseconds = UInt64(longestFreeze * 1_000_000_000)
        self.heldKeyQuiet = heldKeyQuiet
        longestPickFollowNanoseconds = UInt64(pickFollow * 1_000_000_000)
        self.isAnotherPanelUp = isAnotherPanelUp
        // Built here and not as a default argument: a default is evaluated outside the main actor.
        self.idle = idle ?? InlinePanelIdleTimer()
        self.isSpellingPending = isSpellingPending
        self.learnDelay = learnDelay
        self.isLanguageModelPending = isLanguageModelPending
        self.languageModelWait = languageModelWait
        self.panel = panel
        self.focusModel = focusModel
        self.inserter = inserter
        self.predict = predict
        self.isEnabled = isEnabled
        self.learn = learn
    }

    /// True during the second after the idle timer took the strip down as well, so the tap
    /// that can keep a Tab from the app stays in place for it (`GraceStrip`).
    var isCapturing: Bool { showing != nil || graceStrip != nil }

    func start() {
        panel.onSelectIndex = { [weak self] index in
            // A click on a word is the writer being there, like a key.
            self?.idle.noteActivity()
            self?.pickClicked(slot: index)
        }
        idle.whenRunOut { [weak self] in self?.hideLeftAlone() }
        panel.onClickOutside = { [weak self] in
            self?.forgetTheWordBegunHere()
            self?.forgetTextFromKeys()
            self?.hide(because: "a click outside it")
            // A click with no strip up asks for this in `notePointerDown`, which leaves a click
            // with a strip up to this closure, and here nobody asked: the keys then knew no text
            // until the writer stopped typing for 0.4 s, and the words typed after a click into
            // the same message were followed by reads alone, late in a slow app.
            self?.settleOnTheFieldOnceQuiet()
        }
        focusModel.snapshotPublisher
            .sink { [weak self] snapshot in self?.handleFocusSnapshot(snapshot) }
            .store(in: &cancellables)
    }

    func stop() {
        hide(because: "the controller stopped")
        cancellables.removeAll()
    }

    // MARK: - WordPredictionPresenting

    func canPlaceAnEdit(on read: String) -> Bool {
        // Right after Return a read that still ends in a word is from before it.
        let isRightAfterReturn = textBeforeUnconfirmedReturn != nil && keys.text?.isEmpty == true
        return !keys.isEarlierState(read) && !keys.isShortOfTheKeys(read) && !keys.isWaitingForAnyRead
            && !isRightAfterReturn && !isFromBeforeTheNewLine(read) && !showsNothingTypedYet(read)
            && !hasClickedSinceTheLastKey
    }

    /// The writer clicked and has typed nothing since. A word fixed then is one they have left: in an
    /// app frozen for a second the line before the click was still shown long after it, and the fix
    /// for that line was typed where the click had put the caret.
    private var hasClickedSinceTheLastKey: Bool {
        guard let click = lastPointerDownUptime else { return false }
        return lastKeyUptimeForLag.map { $0 < click } ?? false
    }

    /// The text on both sides of the caret when the first key was typed after an arrow or a click.
    private var wholeTextAtTheFirstKey: String?

    /// Whether `read` is from before the first key typed since an arrow or a click.
    ///
    /// A read is held against the letters typed since (`TextFromKeys.isShortOfTheKeys`), and one
    /// letter is easily there by chance: `t` typed behind `right` in an app 120 ms behind, and the
    /// read from before it ends in `t` too. Believed, the keys were a letter short and a pick came out
    /// as `rightteousness`. What tells the two apart is the whole text. An arrow or a click moves
    /// the caret through it and leaves it as it was; a letter does not.
    private func showsNothingTypedYet(_ read: String) -> Bool {
        guard let whole = wholeTextAtTheFirstKey, keys.typedIntoTheUnknown?.isEmpty == false,
              let context = focusModel.snapshot.context, context.precedingText == read else { return false }
        return read + context.trailingText == whole
    }

    /// The field as last read when the last key changed the text, while that read did not show the key yet.
    private var readAtTheLastEdit: (before: String, after: String)?

    /// Whether `read` is the field from before the last key that changed it, told with the caret somewhere else.
    ///
    /// A reply box now and then tells the caret from before the last key. With `other. ` in the box and
    /// a Delete on its way, such a read is `other.`, just what the Delete leaves. It was taken for the app having
    /// caught up, and the states before it were let go. After a second Delete the old `other. ` was then
    /// news, and its capital was typed over the line above (`weirdOther. `). The space still behind the caret is what
    /// tells: a key that changes the text changes the whole of it, and a caret that moves does not.
    private func showsNothingOfTheLastEdit(_ read: String) -> Bool {
        guard let old = readAtTheLastEdit, read.utf8.count != old.before.utf8.count,
              let context = focusModel.snapshot.context, context.precedingText == read,
              read.utf8.count + context.trailingText.utf8.count == old.before.utf8.count + old.after.utf8.count else { return false }
        return read + context.trailingText == old.before + old.after
    }

    private func noteReadAtTheLastEdit(_ event: CapturedInputEvent) {
        readAtTheLastEdit = nil
        guard event.kind == .textMutation, keys.text != nil, let read = focusModel.snapshot.context,
              read.selection.length == 0, !keys.holds(read.precedingText) else { return }
        readAtTheLastEdit = (read.precedingText, read.trailingText)
    }

    /// Return is followed as if it emptied the field, so the states the keys remember from the line
    /// above lack the text over that line, and a read of them is not known for one
    /// (`TextFromKeys.isEarlierState`). Two lines typed quickly into an app 400 ms behind: the read
    /// `on ` of the first was taken for news, and its capital was typed over the end of the second
    /// (`could ` became `couOn `). Until a read has shown what Return did, one has to end with
    /// what was typed on the new line.
    private func isFromBeforeTheNewLine(_ read: String) -> Bool {
        guard textBeforeUnconfirmedReturn != nil, let line = keys.text, !line.isEmpty else { return false }
        return !TextFromKeys.ends(read, with: line)
    }

    func isBehindTheKeys(_ precedingText: String) -> Bool {
        // An arrow or a click: the read that comes first is often from before it. Believed, the
        // keys went on from the old place.
        if keys.isFromBeforeTheUnknown(precedingText), isWithinTheQuiet { return true }
        // The space after a word is the exception to the rule below: the chat apps leave it out
        // of the field for seconds (`TextFromKeys.isMissingOnlyTheSpaceAtTheEnd`). Believed, that
        // read put the strip back on the finished word, offering its endings, until the space
        // came in and took the strip away under the writer's Tab.
        if keys.isMissingOnlyTheSpaceAtTheEnd(precedingText) { return true }
        // Only for a moment after the key. A host that still has not shown a key after this long
        // is not going to (the app took the key for something else), and the field is then right
        // and the keys are wrong.
        if isWithinTheLongestLag, keys.isEarlierState(precedingText) || keys.isShortOfTheKeys(precedingText)
            || isFromBeforeTheNewLine(precedingText) || showsNothingTypedYet(precedingText)
            || showsNothingOfTheLastEdit(precedingText) { return true }
        // Within that moment an old state is waited out as it is, so a freeze only has to be looked for after it.
        return !isWithinTheLongestLag && isFrozen(at: precedingText)
            || isStillAsBeforeTheMove(precedingText) || hasShownNothingSinceTheLastEdit
    }

    /// Whether the app has stopped telling about its text: `read` is a state the keys passed several
    /// changes ago, and the last key is still recent.
    ///
    /// A work chat app does this for seconds at a time and then shows everything at once. The rule for
    /// one missing key ("after this long the app took it for something else") was applied to it as
    /// well: 1.2 s into a pause the old text was believed, the strip went back to a word written
    /// long ago, and the next Tab was counted on that text. One key can go to the app's own menu.
    /// Three in a row, with every one before them shown, is an app that is not reporting.
    private func isFrozen(at read: String) -> Bool {
        guard isWithinTheLongestFreeze, let changes = keys.changesSince(read) else { return false }
        return changes >= Self.fewestChangesOfAFreeze
    }

    private static let fewestChangesOfAFreeze = 3

    /// Whether the app was frozen when the writer clicked or pressed an arrow, and still shows that same
    /// old text. Half a second after a click a read is taken to be from after it, and in a frozen app it
    /// is not: a pick made then took out the letters the old text ended in, of a line that had long
    /// gone on.
    ///
    /// Only for a move that changes no text. After an undo or a cut an old state can be the text now.
    /// And only with the same text behind the caret as before the move, or none: an old state followed by
    /// other text is the caret put back into the line by that very click.
    private func isStillAsBeforeTheMove(_ read: String) -> Bool {
        guard hasOnlyMovedTheCaret, keys.wasLeftBehindBeforeTheUnknown(read),
              let context = focusModel.snapshot.context, context.precedingText == read,
              isFromBeforeTheMoveIfOld(context),
              let last = [lastKeyUptimeForLag, lastPointerDownUptime].compactMap({ $0 }).max() else { return false }
        return DispatchTime.now().uptimeNanoseconds &- last < longestFreezeNanoseconds
    }

    /// The text is not known, and the app has shown nothing new since the last key that changed it. Which old
    /// text that is cannot be told from the states here (Return and a Delete, then a click), only that a
    /// key went into it afterwards.
    private var hasShownNothingSinceTheLastEdit: Bool {
        guard keys.text == nil, let edit = lastEditKeyUptime, let shown = frozenCaret.changedAt, shown < edit else { return false }
        return DispatchTime.now().uptimeNanoseconds &- edit < longestFreezeNanoseconds
    }

    private var lastEditKeyUptime: UInt64?

    /// The text became unknown by a click or an arrow, which leave it as it was.
    private var hasOnlyMovedTheCaret = false {
        didSet { textBehindTheCaretBeforeTheMove = hasOnlyMovedTheCaret ? focusModel.snapshot.context?.trailingText : nil }
    }

    /// What stood behind the caret when an arrow or a click moved it. Typing leaves it as it was and the move
    /// does not, so a read that still has it is from before the move, wherever in the text the caret was.
    private var textBehindTheCaretBeforeTheMove: String?

    /// Whether an old text before the caret in `context` can only be an old read, and not the caret put
    /// back into the line: nothing follows it, or what followed it before the move.
    private func isFromBeforeTheMoveIfOld(_ context: FocusedInputSnapshot) -> Bool {
        context.trailingText.allSatisfy(\.isNewline) || context.trailingText == textBehindTheCaretBeforeTheMove
    }

    private var isWithinTheLongestFreeze: Bool {
        guard let lastKey = lastKeyUptimeForLag else { return false }
        return DispatchTime.now().uptimeNanoseconds &- lastKey < longestFreezeNanoseconds
    }

    func alreadyShows(typed: String, in precedingText: String) -> Bool? {
        // Asked at the key before this controller hears it. When a read already showed the key's
        // character and the keys were settled on that read, the read is the text with this key,
        // not one key short of it: answered "no", the spelling side judged a doubled letter.
        if !typed.isEmpty, shownBeforeHeard.hasPrefix(typed), keys.holds(precedingText) { return true }
        return keys.isAhead(precedingText, by: typed)
    }

    func textAfterKeys(typing typed: String) -> String? {
        guard let text = keys.text, let context = focusModel.snapshot.context, !context.isSecure,
              context.focusChangeSequence == field?.sequence,
              keys.holds(context.precedingText) || keys.isEarlierState(context.precedingText) else { return nil }
        // After Return the text is followed as empty, which is a guess until the field says so
        // (Return may have picked a name from the app's own list, and the line goes on). The
        // strip can be drawn on a guess. A fix typed from the keys cannot: it would put a
        // capital in the middle of that line. A field still reading as it did before Return
        // has not said anything yet.
        // Nor has one that is still a letter or two short of that line (an earlier state
        // like any other): taken as news, it let the capital through.
        if let before = textBeforeUnconfirmedReturn {
            // Nor has one from before a fix on that line, which is no beginning of it (`can
            // beleive` of `can believe `): only the new line's own text is an answer.
            guard context.precedingText.isEmpty
                || !before.hasPrefix(context.precedingText)
                && (text.hasPrefix(context.precedingText)
                    // Nor one from before the Deletes that came before Return: it begins with the line
                    // as it was sent and is a letter longer, like a line with something added.
                    || context.precedingText.hasPrefix(before) && !keys.isEarlierState(context.precedingText))
            else { return nil }
            if context.precedingText.count > before.count, context.precedingText.hasPrefix(before) {
                caretRectInTheEmptyField = nil
            }
            textBeforeUnconfirmedReturn = nil
        }
        return text + typed
    }

    var isSilencedForThisWord: Bool { isSuppressed }

    /// The mouse went down while no strip is up. (With a strip up the panel reports the click
    /// itself, and tells a click on one of its words from a click anywhere else.)
    ///
    /// A click can put the caret somewhere else or select text, and no key says so. Until the
    /// field is read again the keys typed before it describe a place the caret may have left:
    /// a strip was drawn for the old place, a Backspace over a selection was counted as one
    /// letter, and a fix typed from the keys would have gone in at the new place.
    ///
    /// A strip still held back for the language model was predicted for the old place too, and
    /// drawn a moment after the click it would take the next Tab there.
    func notePointerDown() {
        pointerDowns &+= 1
        if field != nil, isEnabled() { onWriterReturned?() }
        if keys.text != nil { hasOnlyMovedTheCaret = true }
        lastPointerDownUptime = DispatchTime.now().uptimeNanoseconds
        shownBeforeHeard = ""
        endGrace()
        // Escape was for the word at the old place. Left in force, the first word typed where the
        // writer clicked drew no strip, and nothing said why.
        isSuppressed = false
        // With the strip up the click may be on the strip itself, which the tap reports like any
        // other. What lets its pick type in front of a word (`my wo|name`) must survive that. A
        // click elsewhere takes the strip down through `onClickOutside`, which forgets it.
        guard showing == nil else { return }
        forgetTheWordBegunHere()
        awaitTimeout?.cancel()
        awaitTimeout = nil
        awaited = nil
        textHeldTooLong = nil
        forgetTextFromKeys()
        settleOnTheFieldOnceQuiet()
    }

    private func forgetTheWordBegunHere() {
        wordTypedAtTheCaret = ""
        spaceTypedInFrontOfText = false
    }

    /// How long after a key or a click the field is taken to show what it did. The slowest app
    /// measured publishes a third of a second late.
    private static let quietBeforeTheFieldIsTrusted: TimeInterval = 0.4

    /// The last key or click is too recent for a read to be surely from after it.
    private var isWithinTheQuiet: Bool {
        guard let last = [lastKeyUptimeForLag, lastPointerDownUptime].compactMap({ $0 }).max() else { return false }
        return DispatchTime.now().uptimeNanoseconds &- last < UInt64(Self.quietBeforeTheFieldIsTrusted * 1_000_000_000)
    }

    /// The last key is recent enough for the slowest app to be still at work on it.
    private var isWithinTheLongestLag: Bool {
        guard let lastKey = lastKeyUptimeForLag else { return false }
        return DispatchTime.now().uptimeNanoseconds &- lastKey < Self.longestHostLagNanoseconds
    }

    /// After a key whose effect the keys cannot tell (an arrow, Return, Command+A) or a click,
    /// the text before the caret is unknown, and nothing asks for a read: those keys schedule
    /// none. It stayed unknown until the first letter's own read came back, so the first letter
    /// of every new message, and of every word typed after the caret was moved, drew no strip
    /// for as long as the app took to publish it. The tracker goes on reading the field in that
    /// time. Once the key is old enough that a read cannot be from before it, the keys start
    /// again from what the field holds, and keep to it until the next key.
    private func settleOnTheFieldOnceQuiet() {
        settleOnTheField?.cancel()
        keysFollowTheField = false
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.settleOnTheField = nil
            guard self.keys.text == nil, !self.isKeyHeldDown else { return }
            // A key heard since began a wait of its own only if it left the text unknown. The text
            // can be lost after it all the same (the field gone for one poll), and this wait, begun
            // for an older key, then ended milliseconds after the newest: the read from before that
            // key was trusted, and a pick left the word's first letters in front of it (`undall`).
            guard !self.isWithinTheQuiet else {
                self.settleOnTheFieldOnceQuiet()
                return
            }
            // The wait is for a read taken after the key, and normally several were. Not when
            // this Mac was too busy to poll: the latest read is then still the one from before
            // the key, and a word was typed behind a tab nobody had seen.
            self.focusModel.refreshNow()
            guard self.keys.text == nil else { return }
            // "Old enough that a read cannot be from before it" does not hold for a snapshot
            // the tracker kept because it did not believe its latest read (a busy app, the
            // text back with a side missing): that snapshot can be from before the key, and
            // the keys would start again from text the key has already changed (an arrow to
            // the end of the line, everything selected and deleted). The wait starts over,
            // and ends with the first read that is believed.
            if let context = self.focusModel.snapshot.context { self.noteCaret(in: context) }
            let isStillOld = self.hasShownNothingSinceTheLastEdit
                || self.focusModel.snapshot.context.map { self.isStillAsBeforeTheMove($0.precedingText) } ?? false
            guard !self.focusModel.lastReadWasNotBelieved, !isStillOld else {
                self.settleOnTheFieldOnceQuiet()
                return
            }
            // An app frozen in the middle of a word is quiet too. Trusted after 0.4 s, `untill w` was
            // taken for the text while the `i` was on its way, and a pick left `puntil w`.
            if let read = self.focusModel.snapshot.context?.precedingText, self.keys.stopsInTheMiddleOfTheTyped(read),
               self.isWithinTheLongestLag {
                self.settleOnTheFieldOnceQuiet()
                return
            }
            self.keysFollowTheField = true
            self.settleKeys(onQuietRead: self.focusModel.snapshot.context)
        }
        settleOnTheField = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietBeforeTheFieldIsTrusted, execute: work)
    }

    private func settleKeys(onQuietRead context: FocusedInputSnapshot?) {
        // Not on a read with a selection: the text before it is not what the next key adds to
        // (Delete removes the selection, not the letter before it), and a strip or a pick
        // counted from there deletes the wrong letters.
        finishEditCheckIfTooOld()
        guard keysFollowTheField, let context, !context.isSecure, context.focusChangeSequence == field?.sequence,
              context.selection.length == 0, editToCheck == nil, awaited == nil else { return }
        keys.settle(on: context.precedingText)
        lastCaretRect = context.caretRect
        if isEnabled() { onCaretAtRest?(context.precedingText) }
        if context.precedingText.allSatisfy(\.isWhitespace) { forgetTheTextThatWasHere() }
    }

    /// The field has been read and holds no text: the message was sent, or the writer selected
    /// everything and deleted it. That read never reaches `noteTypedText` (there is nothing to
    /// predict from), so what was remembered of the old text stayed: a paste count that kept the
    /// next short message from being learned, and the discarded line, learned at the next Return.
    func noteFieldHasNoText() {
        let emptyRead = focusModel.snapshot.context.flatMap {
            $0.focusChangeSequence == field?.sequence && $0.precedingText.isEmpty ? $0 : nil
        }
        // Also when the writer has typed since and this read is behind them: the caret of the
        // empty field is nearer to where they are typing than the end of the text that was here.
        if let emptyRead {
            caretRectInTheEmptyField = emptyRead.caretRect
            lastCaretRect = emptyRead.caretRect
        }
        guard !isBehindTheKeys("") else { return }
        keys.settle(on: "")
        // The text is known now, so the wait that ends in `settleKeys` has nothing left to say, and an empty
        // box was the one place where the caret could come to rest untold.
        if emptyRead != nil, isEnabled() { onCaretAtRest?("") }
        // The field has said the line is gone. Kept, the line went on turning away the caret
        // of every read that was a start of it, and the next message often starts the same.
        textBeforeUnconfirmedReturn = nil
        forgetTheTextThatWasHere()
    }

    var lineSentByReturn: String? { textBeforeUnconfirmedReturn }

    private func forgetTheTextThatWasHere() {
        keysSincePaste = nil
        isPastedLineBehindReturn = false
        lastNotedText = ""
    }

    private func forgetTextFromKeys() {
        shownBeforeHeard = ""
        readAtTheLastEdit = nil
        wordTypedAtTheCaret = ""
        spaceTypedInFrontOfText = false
        // The next key is no longer "the key after the pick" either.
        pickedText = nil
        textBeforeUnconfirmedReturn = nil
        keys.settle(on: nil)
    }

    func noteFixTyped(_ typed: String, replacing replaced: String, after stem: String) {
        let fix = PickLeftover.Pick(stem: stem, prefix: replaced, typed: typed)
        guard !fix.expected.isEmpty else { return }
        keys.jump(to: fix.expected, through: fix.statesOnTheWay)
        watch(fix, what: "fix")
        showNextWord(afterFix: fix.expected)
    }

    /// The strip for the word after a fix, drawn the moment the fix is typed.
    ///
    /// The Space that ends a word about to be fixed draws no strip (`predictAhead` stands back
    /// for the fix), and nothing drew one afterwards: the next word's strip waited for the
    /// field to be read, and that read waits for the fix's own keys to land. In a week of
    /// typing, half the words after a fix had their strip more than 100 ms after the key
    /// (2 in 100 otherwise), and they were nine in ten of all strips later than 200 ms. A
    /// pick has always drawn its next strip at once, from the text it leaves; a fix leaves a
    /// text just as well known.
    ///
    /// Marked stale like every strip drawn ahead of the field: a pick from it reads the field
    /// first, and the read that follows confirms it or replaces it.
    private func showNextWord(afterFix text: String) {
        guard isEnabled(), !isSuppressed, !idle.hasRunOut, !isComposingIME(), !isAnotherPanelUp(),
              let sequence = field?.sequence, let caretRect = lastCaretRect,
              !isCaretInsideAWord(givenTextNow: text), let prediction = predict(text) else { return }
        showOrAwait(Showing(prediction: prediction, caretRect: caretRect, focusChangeSequence: sequence, isStale: true), for: text)
    }

    private var frozenCaret = FrozenCaret()

    /// The slowest a host is believed to be about a key. Publishing has been measured at up to
    /// 400 ms; three times that leaves room for a busy moment.
    private static let longestHostLagNanoseconds: UInt64 = 1_200_000_000

    func noteTypedText(_ read: String, caretRect: CGRect, focusChangeSequence: UInt64) {
        // A read still in the form Accessibility gave it answers for each character with a call, and
        // its end is looked at some twenty times from here on. Nothing is copied when it is native.
        var precedingText = read
        precedingText.makeContiguousUTF8()
        let context = focusModel.snapshot.context
        let isOfThisField = context?.focusChangeSequence == focusChangeSequence
        enterField(sequence: focusChangeSequence, element: isOfThisField ? context?.elementIdentifier : nil)
        if isTextSelected(inField: focusChangeSequence) {
            hide(because: "text is selected")
            return
        }
        if checksLastEdit(in: precedingText) { return }
        // A slow host publishes a burst of keys one state at a time, and any of those states can
        // arrive here as "the text after the key". Taken as that, it put the strip back to a word
        // the writer had already finished (the completions of `r` standing over `read/`), and
        // made the record of this word start over. The strip already shows what the keys left;
        // the read that catches up with them is the one that counts.
        guard !isBehindTheKeys(precedingText) else { return }
        // A key is being held: the field is passing through one state per repeat, and the read
        // asked for when the key is let go is the one to draw from (`noteKeyHeldDown`).
        guard !isKeyHeldDown else { return }
        forgetThePaste(ifSentBy: precedingText)
        logReadThatSteppedBack(precedingText)
        noteTokenFinished(between: lastNotedText, and: precedingText)
        lastNotedText = precedingText
        shownBeforeHeard = charactersShownBeforeTheirKeys(in: precedingText)
        keys.settle(on: precedingText)
        // Return added a line here, it did not send one: the caret of this field when it was
        // empty is the top of the document, and the next Return's first letter was given a
        // strip up there.
        if let sent = textBeforeUnconfirmedReturn, precedingText.count > sent.count, precedingText.hasPrefix(sent) {
            caretRectInTheEmptyField = nil
        }
        textBeforeUnconfirmedReturn = nil
        lastCaretRect = caretRect
        stripUse.note(readTook: focusModel.lastReadMilliseconds)
        let unanswered = focusModel.fieldKeptThroughUnansweredReadCount
        stripUse.note(readsLeftUnanswered: unanswered - unansweredReadsNoted)
        unansweredReadsNoted = unanswered
        if let use = stripUse.typed(precedingText) { onStripUse?(use) }
        noteWordFinishedWithoutStrip()
        learnFinishedSentence(in: precedingText)
        // `idle.hasRunOut`: this is also called when no key was pressed (screen text became ready,
        // a setting changed), and a strip that went away because the writer stopped must not be
        // put back by that.
        //
        // An input method that is composing publishes its unfinished letters as field text
        // (`ni` on the way to a Chinese word). A strip of English words for them covered the
        // input method's own list until the next key took it down again.
        guard isEnabled(), !isSuppressed, !idle.hasRunOut, !caretIsInsideAWord, !isComposingIME() else {
            hide(because: "the strip is off, was dismissed, was left alone, the caret is inside a word, or an input method is composing")
            return
        }
        if confirmStripDrawnAhead(for: precedingText, caretRect: caretRect) { return }
        guard let prediction = predict(precedingText) else {
            hide(because: "nothing to predict for this text")
            return
        }
        showOrAwait(Showing(prediction: prediction, caretRect: caretRect, focusChangeSequence: focusChangeSequence), for: precedingText)
    }

    /// Return was pressed behind a pasted line, and `read` is the first believed read since. An
    /// empty field says the line was sent, and the paste went with it.
    private func forgetThePaste(ifSentBy read: String) {
        guard isPastedLineBehindReturn else { return }
        isPastedLineBehindReturn = false
        if read.allSatisfy(\.isWhitespace) { keysSincePaste = nil }
    }

    /// The text before a selection is not what the next key adds to: Delete takes the selection
    /// and nothing before it. Followed as the text, a double click on a word, a Delete and a Tab
    /// came out with a letter doubled (`ccalendar`).
    private func isTextSelected(inField sequence: UInt64) -> Bool {
        guard let read = focusModel.snapshot.context, read.focusChangeSequence == sequence else { return false }
        return read.selection.length > 0
    }

    /// What `read` shows after the text the keys left, when that is a few characters a moment
    /// after a key: keys the app has and that have not been heard here yet (`shownBeforeHeard`).
    /// Empty for any other read. Only the ends of the texts are compared, as everywhere a read
    /// is held against the keys.
    private func charactersShownBeforeTheirKeys(in read: String) -> String {
        guard let typed = keys.text, !keys.holds(read), let lastKey = lastKeyUptimeForLag,
              DispatchTime.now().uptimeNanoseconds &- lastKey < Self.longestHostLagNanoseconds else { return "" }
        for count in 1 ... TextFromKeys.mostKeysDuringOneRead where TextFromKeys.isSameText(String(read.dropLast(count)), typed) {
            return String(read.suffix(count))
        }
        return ""
    }

    /// Whether `event` types the next character a read already showed (`shownBeforeHeard`).
    /// Any other key ends what is remembered: the keys and the read part ways there.
    private func takeCharacterShownBeforeHeard(for event: CapturedInputEvent) -> Bool {
        guard let next = shownBeforeHeard.first else { return false }
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        guard keys.text != nil, event.kind == .textMutation, !event.isRepeat, Self.isPlainTyping(event, modifiers: modifiers),
              event.characters.count == 1, event.characters.first.map(InvisibleTextBreaks.readable) == next else {
            shownBeforeHeard = ""
            return false
        }
        shownBeforeHeard.removeFirst()
        return true
    }

    /// A week of the writer's record has one word in twelve logged twice: its strip was drawn
    /// again, for the word without its space, after a read had already shown the space. Which
    /// path draws it cannot be told from the record. This line says when a read that is believed
    /// is the read before it with its last characters gone, and is not what the keys left
    /// (after a Delete it is). Counts only, never the text.
    private func logReadThatSteppedBack(_ read: String) {
        let last = lastNotedText
        // Cheapest first: on nearly every read the keys hold it and nothing more is asked. The
        // whole-text length and prefix tests ran first and cost a millisecond on a long field.
        guard let typed = keys.text, !keys.holds(read), last.utf16.count > read.utf16.count, last.hasPrefix(read) else { return }
        let sinceKey = lastKeyUptimeForLag.map { (DispatchTime.now().uptimeNanoseconds &- $0) / 1_000_000 }
        let isWhole = focusModel.snapshot.context?.textIsWhole ?? true
        let steps = "by \(last.count - read.count), keys ahead by \(typed.count - read.count)"
        let timing = "ms since key \(sinceKey.map(String.init) ?? "none"), text whole \(isWhole)"
        CotabbyLogger.suggestion.debug("Read stepped back: \(steps), \(timing)")
    }

    /// The usual case since the strip is drawn from the keys: by the time the field is read, the
    /// strip for exactly this text is already up, or held back for the language model. Then
    /// nothing is predicted or drawn a second time. The strip is only told that the field now
    /// holds its text, so a pick need not read the field again, and where the caret really is.
    ///
    /// Compared by their ends, as the keys compare reads (`TextFromKeys.isSameText`). In a note
    /// longer than the window read before the caret, each key moves the window's front by a
    /// character, so the read never equals the keys' text as a whole: every read predicted and
    /// drew the strip a second time.
    private func confirmStripDrawnAhead(for text: String, caretRect: CGRect) -> Bool {
        if let held = awaited, TextFromKeys.isSameText(held.text, text) {
            awaited?.showing.isStale = false
            awaited?.showing.caretRect = caretRect
            return true
        }
        guard awaited == nil, let current = showing, TextFromKeys.isSameText(shownText, text) else { return false }
        showing?.isStale = false
        if current.caretRect != caretRect {
            showing?.caretRect = caretRect
            redraw()
        }
        return true
    }

    /// Asks a read of the field whether the last blind edit landed (`PickLeftover`). When it
    /// shows the typed word with some of the replaced characters still in front of it, the app
    /// dropped Backspaces of the edit: the leftover, the word and whatever the writer has typed
    /// since are deleted, and the word and those keys are typed again. True when this read is
    /// not to be taken as the text the writer left: a repair was typed, or the read shows the
    /// edit without the writer's last keys and the next one will tell.
    ///
    /// The writer's keys since the edit do not end the check. They used to: the check was for
    /// the first read with no key pressed, and a writer who picks a word types the next one at
    /// once, so most picks were never looked at. The keys are known (`keys`), which is enough to
    /// tell the edit's own result from what was typed after it.
    ///
    /// While the edit's own keys are still landing the field is passing through its in-between
    /// states and the question waits for the next read.
    ///
    /// The age limit comes first. It used to come after the wait for the edit's own keys and for
    /// a read that is not a state the keys passed through, and a check could stay open for
    /// many seconds after an automatic fix while every read was one of those. An open check
    /// keeps the keys from catching up with the field (`settleKeys`, `catchUpWithTheKeys`), and
    /// the strip was drawn for the first letter of each word and then not again until a pause.
    func checksLastEdit(in read: String) -> Bool {
        finishEditCheckIfTooOld()
        guard let edit = editToCheck else { return false }
        if didNotLand(edit, showing: read) {
            finishCheck(of: edit, as: "notLanded")
            keys.settle(on: read)
            return false
        }
        guard SyntheticEventPoster.secondsUntilSettled == 0, !keys.isEarlierState(read) else { return false }
        let pick = edit.pick
        // What the writer's own keys have added since. Unknown after a key whose effect the key
        // does not tell, or after the writer deleted into the edit: then nobody can say what
        // the field should hold, and the edit is left as it is.
        guard let now = keys.text, now.hasPrefix(pick.expected), now.count - pick.expected.count <= PickLeftover.longestTail else {
            // The app lost a Backspace of the edit, and the writer is deleting already. This read is
            // older than those Deletes. The spelling side took it for a new slip (`aachieve `), and
            // the fix, counted on it, took three characters of the text before the word.
            if case .leftover = PickLeftover.landing(of: pick, in: read) { keys.alsoPassed(read) }
            finishCheck(of: edit, as: "unverified")
            return false
        }
        let tail = String(now.dropFirst(pick.expected.count))
        switch PickLeftover.landing(of: pick, in: read, followedBy: tail) {
        case .landed:
            finishCheck(of: edit, as: "landed", keys: tail.count)
            return false
        case .other:
            finishCheck(of: edit, as: "other", keys: tail.count)
            return false
        case .onItsWay:
            guard edit.readsOnItsWay < Self.mostReadsOnItsWay else {
                finishCheck(of: edit, as: "unverified", keys: tail.count)
                return false
            }
            editToCheck?.readsOnItsWay += 1
            return true
        case let .leftover(kept):
            return repairs(edit, leaving: kept, followedBy: tail)
        }
    }

    private func noteCaret(in context: FocusedInputSnapshot) {
        frozenCaret.noteRead(
            context.precedingText, caretRect: context.caretRect, frame: context.inputFrameRect, at: DispatchTime.now().uptimeNanoseconds
        )
    }

    /// Ends the check of an edit the moment a read shows it whole, with as many of the keys typed since
    /// as the app has got to. Asked of every read, not only of one that has caught up with the keys
    /// (`checksLastEdit`): in an app that is late, or frozen, a writer who types on never gives one,
    /// and the check ran its full time and ended unverified though the field had shown the word.
    private func confirmTheEditShown(by context: FocusedInputSnapshot?) {
        guard let edit = editToCheck, let context, context.focusChangeSequence == field?.sequence, let now = keys.text,
              now.hasPrefix(edit.pick.expected), PickLeftover.shows(
                edit.pick, in: context.precedingText, followedBy: String(now.dropFirst(edit.pick.expected.count))
              ) else { return }
        finishCheck(of: edit, as: "landed", keys: now.count - edit.pick.expected.count)
    }

    /// Deletes what an edit that lost Backspaces left (`kept` characters, the word, the writer's
    /// keys since) and types the word and those keys again. False when nothing was typed.
    private func repairs(_ edit: EditToCheck, leaving kept: Int, followedBy tail: String) -> Bool {
        let pick = edit.pick
        guard !edit.isRepair, let backspaces = PickLeftover.backspaces(removing: kept, of: pick, followedBy: tail),
              inserter.replace(deletingUTF16Count: backspaces, with: pick.typed + tail) else {
            finishCheck(of: edit, as: "leftover", left: kept, keys: tail.count)
            return false
        }
        CotabbyLogger.suggestion.debug("Edit repaired: \(kept) character(s) were left in front of the word")
        finishCheck(of: edit, as: "repaired", left: kept, keys: tail.count)
        let repair = PickLeftover.Pick(stem: pick.stem, prefix: pick.prefix.prefix(kept) + pick.typed + tail, typed: pick.typed + tail)
        // The field as it stands now is a state on the way too: read again before the repair
        // shows, it is the app being behind, not a second leftover.
        keys.jump(to: repair.expected, through: [repair.stem + repair.prefix] + repair.statesOnTheWay)
        watch(repair, what: "repair")
        focusModel.invalidateTransientCaretCaches()
        return true
    }

    /// The longest an edit waits for a read that settles it, and the most reads that may show it
    /// without the writer's last keys before the check is given up. Past either, a strip that
    /// waited for the check would stand still while the writer types.
    private static let longestEditCheckNanoseconds: UInt64 = 3_000_000_000
    private static let mostReadsOnItsWay = 4

    private func watch(_ pick: PickLeftover.Pick, what: String) {
        if let unsettled = editToCheck {
            // A word typed after a pick that no read has confirmed yet (two Tabs in a row, in an
            // app that publishes late) deletes nothing, so it has nothing to leave behind, and
            // the pick before it still does. Its check used to be given up here, and a doubled
            // first letter from that pick then stayed in the text. The check is kept, and this
            // word counts as text typed since (`checksLastEdit` reads it from the keys).
            //
            // The same holds for the Tab after that one. Its word stands on text that begins with
            // what the unconfirmed pick left, two words on and not one, and asking for the two to
            // be equal gave the first pick's check up at the third Tab: the one pick in the
            // chain that deleted letters was then never looked at. As far as the check can
            // still retype what came after (`PickLeftover.longestTail`), it is kept.
            //
            // "Deletes nothing" was asked as "has no letters typed", and since a pick types
            // only the rest of its word that is nine picks in ten with letters too: a fix that
            // lost a Backspace, then two letters and a Tab before any read, and the doubled
            // letter of the fix stayed.
            if pick.typed.hasPrefix(pick.prefix), !unsettled.pick.prefix.isEmpty, pick.stem.hasPrefix(unsettled.pick.expected),
               pick.stem.count - unsettled.pick.expected.count + pick.typed.count <= PickLeftover.longestTail {
                return
            }
            finishCheck(of: unsettled, as: "unverified")
        }
        editToCheck = EditToCheck(pick: pick, what: what, typedAt: DispatchTime.now().uptimeNanoseconds)
    }

    /// A check tells the edit's own result from what the writer typed since by the keys' text.
    /// After a key whose effect the keys do not know (Command+A, an arrow) there is none, and the
    /// check can only end unverified (`checksLastEdit`). It used to wait for the spelling pass to
    /// ask, and that pass waits for the field to show the keys, which could not be told while the
    /// check kept the keys from catching up: after a fix, Command+A and Delete, the next message
    /// had no strip and its slips were fixed late or not at all, until the check ran out.
    private func finishEditCheckTheKeysCannotTell() {
        guard let edit = editToCheck, keys.text == nil else { return }
        finishCheck(of: edit, as: "unverified")
    }

    /// The check of `edit` is over; the training record hears how it ended.
    /// The field still shows exactly the text from before the edit, with its keys all sent and
    /// longer ago than the slowest app takes to show a key: the app never applied it. Waited
    /// out as an earlier state of the keys, it left the keys on the edit's text while the field
    /// held the old one, and the next strip was drawn, and picked from, for text that was not
    /// there.
    ///
    /// A fix typed in place of the Space that ended the word replaces text the keys heard with
    /// that Space (`teh `) while the app, from which the Space was kept, never had it: the field
    /// it leaves unfixed reads `teh`. That read is taken the same way. It used to be waited out
    /// as an earlier state until the check gave up three seconds later, unverified, with the
    /// keys on the fix's text all that time.
    private func didNotLand(_ edit: EditToCheck, showing read: String) -> Bool {
        guard SyntheticEventPoster.secondsUntilSettled == 0,
              DispatchTime.now().uptimeNanoseconds &- edit.typedAt >= Self.longestHostLagNanoseconds,
              !edit.pick.prefix.isEmpty else { return false }
        // An app that dropped the edit still shows what was typed after it. One that shows none of
        // that either is not reporting (`isFrozen`), and its old text says nothing about the edit.
        if let now = keys.text, !TextFromKeys.isSameText(now, edit.pick.expected), isWithinTheLongestFreeze { return false }
        let before = edit.pick.stem + edit.pick.prefix
        if TextFromKeys.isSameText(read, before) { return true }
        return edit.what == "fix" && before.last == " " && TextFromKeys.isSameText(read, String(before.dropLast()))
    }

    /// An edit check older than `longestEditCheckNanoseconds` is given up wherever it is next
    /// asked about, not only when a read gets as far as checking it (`checksLastEdit`).
    private func finishEditCheckIfTooOld() {
        guard let edit = editToCheck, DispatchTime.now().uptimeNanoseconds &- edit.typedAt >= Self.longestEditCheckNanoseconds else {
            return
        }
        finishCheck(of: edit, as: "unverified")
    }

    private func finishCheck(of edit: EditToCheck, as result: String, left: Int? = nil, keys typedSince: Int? = nil) {
        editToCheck = nil
        var note = TrainingNote(kind: "edit", how: result)
        note.what = edit.what
        note.word = edit.pick.typed.trimmingCharacters(in: .whitespaces)
        note.before = StripUseTracker.sentenceSoFar(edit.pick.stem)
        note.left = left
        note.keys = typedSince
        note.after = Int((DispatchTime.now().uptimeNanoseconds &- edit.typedAt) / 1_000_000)
        onNote?(note)
    }

    /// What this controller remembers about a text belongs to the field it was read in. When
    /// another field has focus, or none, all of it goes: carried over, an Escape would silence the
    /// first word typed in the next field, a strip held back for the language model would be drawn
    /// over it, the Space after a pick would be swallowed there, and Return there would learn the
    /// old field's line as sent.
    ///
    /// Called from both places a field is named: the focus stream, and `noteTypedText`, in case
    /// text for a new field arrives before that field's snapshot has been delivered here.
    ///
    /// Which field is "another" takes both of a field's names. The sequence number also moves on
    /// when a field only changes its frame, and a message box that grows a line as it fills, or
    /// slides when the page above it reflows, does that in the middle of a sentence; read as a
    /// new field, each such change took the strip down and forgot the text typed so far. The
    /// Accessibility element is the other name: the same element under a new number is the same
    /// field, and everything is kept. (Some hosts hand out a new element for a field that stays
    /// where it is, which is why the number is asked first.) A pick does not rest on this
    /// judgment: it types only into a field that reads back the text the strip was drawn for.
    private func enterField(sequence: UInt64?, element: String?) {
        guard sequence != field?.sequence else {
            if field?.element == nil { field?.element = element }
            return
        }
        if let sequence, let element, element == field?.element {
            field?.sequence = sequence
            showing?.focusChangeSequence = sequence
            awaited?.showing.focusChangeSequence = sequence
            // The strip kept for a late Tab is this field's too. Left with the old number
            // it was refused when a message box grew by a line during its second.
            graceStrip?.strip.focusChangeSequence = sequence
            return
        }
        field = sequence.map { Field(sequence: $0, element: element) }
        keysSincePaste = nil
        isPastedLineBehindReturn = false
        isSuppressed = false
        pickedText = nil
        if let unsettled = editToCheck { finishCheck(of: unsettled, as: "unverified") }
        lastNotedText = ""
        keys.loseTheField()
        readAtTheLastEdit = nil
        lastCaretRect = nil
        frozenCaret = FrozenCaret()
        caretRectInTheEmptyField = nil
        textHeldTooLong = nil
        textBeforeUnconfirmedReturn = nil
        hide(because: "focus moved")
        if field != nil {
            if isEnabled() { onWriterReturned?() }
            settleOnTheFieldOnceQuiet()
        }
    }

    /// Shows the strip now, or holds it for a moment when the language model is about to say which
    /// order the words belong in.
    ///
    /// Why wait: the table answers in under a millisecond and the model about 20 ms later. Drawing
    /// both would put one word in the first slot and swap it for another before the writer has
    /// finished reading it. The strip already on screen stays as it is during the wait (it is marked
    /// stale, so a pick re-reads the field), and if the model takes longer than `languageModelWait`
    /// the table's order is shown after all. The model only has to be waited for once per word: the
    /// letters typed afterwards reuse its answer.
    ///
    /// The wait is counted from the first key that was held, once per word. It used to start
    /// over at every key, and the answer is "pending" for every letter of a word until it
    /// lands, so a writer typing faster than the wait saw no strip for the whole word whenever
    /// the model was slow (a long text to read again, a pass that could not be stopped). And
    /// once the wait has run out and the table's order is on screen, the rest of that word is
    /// drawn key by key like any strip: holding again left the first letter's words standing
    /// over the second and third.
    private func showOrAwait(_ next: Showing, for text: String) {
        let isPending = isLanguageModelPending(text)
        let waitIsOver = Self.isSameWord(text, goingOnFrom: textHeldTooLong)
        if !isPending || !waitIsOver {
            textHeldTooLong = nil
        } else if let held = textHeldTooLong, text.count < held.count {
            // Deleted back inside the word: the letters typed next go on from here.
            textHeldTooLong = text
        }
        guard isPending, !waitIsOver else {
            awaitTimeout?.cancel()
            awaitTimeout = nil
            awaited = nil
            show(next, for: text)
            return
        }
        let isSameHold = awaitTimeout != nil && Self.isSameWord(text, goingOnFrom: awaited?.text)
        awaited = (next, text)
        guard !isSameHold else { return }
        awaitTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.textHeldTooLong = self?.awaited?.text
            self?.showAwaited()
        }
        awaitTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + languageModelWait(), execute: timeout)
    }

    /// True when `text` and `earlier` are the same word at two moments: one is the other with
    /// more of its letters (or they are equal). The language model's answer is asked for once
    /// per word, so this is "the same answer is still being waited for".
    ///
    /// In both directions. Only letters added counted, so a Backspace inside a word that was
    /// being held started the whole wait again, and after the wait had run out it brought
    /// the hold back: type, delete a letter, type, and the strip did not come until the
    /// writer stopped.
    ///
    /// The word at the end of each text is compared, and the text in front of it by its end
    /// only (`TextFromKeys.comparedTailLength`). Asked of the whole texts, it was never true in
    /// a note longer than the window read before the caret: each key moves the window's front,
    /// so every read started the wait over and the next letter was held again.
    private static func isSameWord(_ text: String, goingOnFrom earlier: String?) -> Bool {
        guard let earlier else { return false }
        let (word, before) = splitAtTheLastWord(text)
        let (earlierWord, earlierBefore) = splitAtTheLastWord(earlier)
        let (shorter, longer) = word.count <= earlierWord.count ? (word, earlierWord) : (earlierWord, word)
        let tail = TextFromKeys.comparedTailLength
        return longer.hasPrefix(shorter) && before.suffix(tail) == earlierBefore.suffix(tail)
    }

    /// The letters (and apostrophes) that end `text`, and what stands in front of them.
    private static func splitAtTheLastWord(_ text: String) -> (word: Substring, before: Substring) {
        let length = text.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "\u{2019}" }.count
        return (text.suffix(length), text.dropLast(length))
    }

    /// Draws the strip that was held back, predicted again so it has the model's order if the
    /// answer came in the meantime.
    private func showAwaited() {
        awaitTimeout?.cancel()
        awaitTimeout = nil
        guard let held = awaited else { return }
        awaited = nil
        // The writer moved the ring on the strip that is up while this one waited. Drawn now it
        // put the ring back on its own first word, and Tab typed a word they had not chosen.
        guard arrowedSlot == nil else { return }
        // The focus stream only speaks when a snapshot changes, so `enterField` may not have
        // heard of a move yet; the strip was held for one field and is drawn in no other.
        guard !idle.hasRunOut, !isComposingIME(),
              focusModel.snapshot.context?.focusChangeSequence == held.showing.focusChangeSequence else { return }
        var next = held.showing
        if let prediction = predict(held.text) {
            next = Showing(
                prediction: prediction, caretRect: next.caretRect,
                focusChangeSequence: next.focusChangeSequence, isStale: next.isStale
            )
        }
        show(next, for: held.text)
    }

    /// The language model has a new answer (`WordLanguageModelService.onReady`). A strip that was
    /// waiting for it is drawn. One already on screen is drawn again if the order changed, unless
    /// the writer has moved the highlight: the words must not change under it.
    /// One pass of the language model took this long; kept with the word being typed.
    func noteLanguageModelPass(milliseconds: Int) {
        stripUse.note(modelPassTook: milliseconds)
    }

    /// The writer changed which words may be offered (Don't Suggest on the strip's menu) while
    /// the strip is up. The words on it were chosen before, and Tab would still have typed the
    /// one they had just said never to offer, until the next key drew the strip again.
    func redrawAfterWordListChange() {
        guard let current = showing else { return }
        arrowedSlot = nil
        guard let prediction = predict(shownText), !prediction.words.isEmpty else {
            hide(because: "the words on the strip were taken off it")
            return
        }
        var next = Showing(prediction: prediction, caretRect: current.caretRect, focusChangeSequence: current.focusChangeSequence)
        next.isStale = current.isStale
        next.followsPick = current.followsPick
        show(next, for: shownText)
    }

    func redrawWithLanguageModel() {
        if awaited != nil {
            showAwaited()
            return
        }
        guard let current = showing, arrowedSlot == nil, pendingDecision == nil,
              let prediction = predict(shownText), prediction.words != current.prediction.words else { return }
        // The strip after a pick is drawn at once, in the table's order, so the next Tab has a
        // word. The model's order may replace it only while nobody can have read it yet: later,
        // the first word changed under the writer's eyes and Tab typed the one they had not seen.
        let hasBeenRead = DispatchTime.now().uptimeNanoseconds &- wordsShownAtUptime > Self.longestUnreadStripNanoseconds
        if current.followsPick, hasBeenRead { return }
        var next = Showing(prediction: prediction, caretRect: current.caretRect, focusChangeSequence: current.focusChangeSequence)
        next.isStale = current.isStale
        next.followsPick = current.followsPick
        show(next, for: shownText)
        // With letters typed the model's order is taken however late it comes: the first answer after
        // a rest is slow, and the table alone puts `walking` before `walked`. But a finger on its
        // way to Tab is going for the word that stood there (`wordTheWriterSaw`).
        if hasBeenRead { wordsBeforeALateAnswer = (current.prediction.words, DispatchTime.now().uptimeNanoseconds) }
    }

    /// The word in a slot, or the one that stood there a moment ago when a late answer of the model
    /// has just changed the order, with no key pressed: nobody reacts to a change that fast.
    private func wordTheWriterSaw(inSlot slot: Int) -> String? {
        let now = word(inSlot: slot)
        guard let before = wordsBeforeALateAnswer, before.words.indices.contains(slot),
              DispatchTime.now().uptimeNanoseconds &- before.changedAt < Self.reactionNanoseconds,
              showing?.prediction.words.contains(before.words[slot]) == true else { return now }
        return before.words[slot]
    }

    var replacesGhostText: Bool { isEnabled() }

    func isOffering(_ word: String) -> Bool {
        let wanted = word.lowercased()
        return showing?.prediction.words.contains { $0.lowercased() == wanted } ?? false
    }

    private var isKeyHeldDown: Bool {
        DispatchTime.now().uptimeNanoseconds < keyHeldUntilUptimeNanoseconds
    }

    /// A key-down that macOS repeated because the key is held (Delete through a line, a letter
    /// leaned on). The strip comes down and stays down until the key is let go, then the field
    /// is read once.
    ///
    /// Why not follow each repeat like a typed key: there are thirty a second. Each one drew a
    /// strip for a text that lasted 30 ms, with other words and another width, and started the
    /// reads of the field that follow a key, so the strip strobed and the main thread had no
    /// time left for the writer's next real key. The text itself is still followed
    /// (`observe` applies every repeat to `keys`), so nothing is lost by not drawing.
    private func noteKeyHeldDown() {
        let quiet = UInt64(heldKeyQuiet * 1_000_000_000)
        keyHeldUntilUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds + quiet
        hide(because: "a key is being held down")
        keyReleasedCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.keyReleasedCheck = nil
            self.keyHeldUntilUptimeNanoseconds = 0
            // An app does not delete or type one character for each repeat it is sent, so the
            // text the repeats add up to is a guess. The read asked for now is what counts, and
            // it must not be turned away as the field from before the last repeats. Except the
            // one read that is surely from the middle of them: the guess with more text after
            // it, which is an app that has not caught up (`settleAfterAHeldKey`).
            if !self.isHoldSettled { self.keys.settleAfterAHeldKey() }
            self.onHeldKeyReleased?()
            self.readAgainOnceQuietAfterAHeldKey()
        }
        keyReleasedCheck = check
        isHoldSettled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + heldKeyQuiet, execute: check)
    }

    /// An app that acted on fewer repeats than it was sent never shows the guess, and its
    /// field would be turned away for good. Once the field has been quiet for as long as the
    /// slowest app takes, whatever it holds is the text: it is read once more with the guess
    /// dropped. Not when the writer typed meanwhile (their key asks for its own read) or the
    /// first read was believed.
    private func readAgainOnceQuietAfterAHeldKey() {
        let key = keysSeen
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietBeforeTheFieldIsTrusted) { [weak self] in
            guard let self, self.keysSeen == key, self.keys.text == nil, self.showing == nil, !self.isKeyHeldDown else { return }
            self.keys.settle(on: nil)
            self.onHeldKeyReleased?()
        }
    }

    func hidePredictions(because reason: String) {
        hide(because: reason)
    }

    /// `reason` goes to the debug log: a strip that is gone when Tab is pressed types a tab into the
    /// writer's text, and the log has to say which of the many reasons took it down.
    /// A word was finished with no strip drawn for it: the record says why, in the words the
    /// debug log uses (`noStrip`). Without it, the strip that "did not show up" left no trace.
    private func noteWordFinishedWithoutStrip() {
        guard stripUse.takeWordFinishedWithoutStrip() else { return }
        onNote?(TrainingNote(kind: "noStrip", how: lastHideReason ?? "never drawn"))
        lastHideReason = nil
    }

    private func hide(because reason: String) {
        lastHideReason = reason
        if showing != nil { CotabbyLogger.suggestion.debug("Word strip hidden: \(reason)") }
        awaitTimeout?.cancel()
        awaitTimeout = nil
        awaited = nil
        pendingDecision = nil
        arrowedSlot = nil
        guard showing != nil else { return }
        // The word Tab would have typed: the one the ring was drawn on. None in a one-line
        // field or a code editor, where no ring is drawn and Tab is the app's.
        let ringedWord = ringedSlotOnScreen.flatMap { word(inSlot: $0) } ?? ""
        let textBefore = shownText.dropLast(showing?.prediction.prefix.count ?? 0)
        lastGone = GoneStrip(reason: reason, uptime: DispatchTime.now().uptimeNanoseconds, word: ringedWord, textBefore: textBefore)
        showing = nil
        ringedSlotOnScreen = nil
        panel.hide()
        onCaptureStateChanged?()
    }

    /// The idle timer's hide: the strip goes from the screen, and stays good for Tab for one
    /// more second where Tab takes a word at all (`GraceStrip`).
    private func hideLeftAlone() {
        guard var strip = showing, let ringed = ringedSlotOnScreen else {
            hide(because: "left alone too long")
            return
        }
        // Set first, so `isCapturing` never reads false in between and the tap is not torn
        // down and made again around this.
        strip.isStale = true
        graceStrip = GraceStrip(strip: strip, arrowedSlot: arrowedSlot, ringedSlot: ringed)
        hide(because: "left alone too long")
        let ends = DispatchWorkItem { [weak self] in self?.endGrace() }
        graceEnds = ends
        DispatchQueue.main.asyncAfter(deadline: .now() + tabGraceAfterIdleSeconds, execute: ends)
    }

    private func endGrace() {
        guard graceStrip != nil else { return }
        graceEnds?.cancel()
        graceEnds = nil
        graceStrip = nil
        if showing == nil { onCaptureStateChanged?() }
    }

    /// Tab during the second of grace: the strip is the controller's again for this one key.
    /// It is stale, so the pick reads the field before it types (`refreshIfStale`).
    ///
    /// Option with the digit of a word that was on it counts the same. Left to the app, that
    /// key typed a symbol (Option+2 is a trademark sign) where the writer meant the second word.
    private func takeBackGraceStrip(for event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        guard let grace = graceStrip, !event.isRepeat, grace.strip.focusChangeSequence == field?.sequence,
              Self.picks(event, from: grace.strip) else { return false }
        graceEnds?.cancel()
        graceEnds = nil
        graceStrip = nil
        showing = grace.strip
        arrowedSlot = grace.arrowedSlot
        ringedSlotOnScreen = grace.ringedSlot
        return true
    }

    /// True for the keys that pick a word of `strip`: a plain Tab, or Option with the digit
    /// of a word that is on it.
    private static func picks(_ event: CapturedInputEvent, from strip: Showing) -> Bool {
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        if event.keyCode == KeyCode.tab { return modifiers.isEmpty }
        return modifiers == .option
            && KeyCode.digits.firstIndex(of: event.keyCode).map(strip.prediction.words.indices.contains) == true
    }

    /// A plain Tab with no strip up, soon after one was: the record hears which strip and why
    /// it had gone. `after` is the time since, in milliseconds.
    private func noteTabWithNoStrip(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) {
        guard event.keyCode == KeyCode.tab, modifiers.isEmpty, !event.isRepeat else { return }
        // A strip that was ready and waiting for the language model's order: that is the one
        // this Tab met. It used to be filed under whatever strip had gone before it, or not
        // at all, and the wait left nothing behind for the record.
        if let held = awaited {
            var note = TrainingNote(kind: "tabPassed", how: "heldForModel")
            note.word = held.showing.prediction.words.first ?? ""
            note.before = StripUseTracker.sentenceSoFar(String(held.text.dropLast(held.showing.prediction.prefix.count)))
            onNote?(note)
            lastGone = nil
            return
        }
        guard let gone = lastGone else { return }
        let since = DispatchTime.now().uptimeNanoseconds &- gone.uptime
        lastGone = nil
        guard since < Self.tabStillMeansTheStripNanoseconds else { return }
        CotabbyLogger.suggestion.debug("Tab with no strip: it went \(since / 1_000_000) ms ago (\(gone.reason))")
        var note = TrainingNote(kind: "tabPassed", how: gone.reason)
        note.word = gone.word
        note.before = StripUseTracker.sentenceSoFar(String(gone.textBefore))
        note.after = Int(since / 1_000_000)
        onNote?(note)
    }

    // MARK: - Keys

    func observe(_ event: CapturedInputEvent) -> Bool {
        stripUse.note(keyHeardAfter: event.heardAfterMilliseconds)
        guard !claims(event) else { return true }
        // The key goes on to the app. A strip held back for the language model was predicted for
        // the text before it, so it is stale like one on screen, and the text the field is
        // expected to hold moves on with the key.
        awaited?.showing.isStale = true
        noteInTheKeys(event)
        noteReadAtTheLastEdit(event)
        noteWordTypedAtTheCaret(event)
        if keys.text == nil { settleOnTheFieldOnceQuiet() }
        if event.kind == .textMutation { lastTypingKeyUptime = DispatchTime.now().uptimeNanoseconds }
        notePasteOrTyping(event)
        return false
    }

    private func noteWordTypedAtTheCaret(_ event: CapturedInputEvent) {
        let plainKey = event.kind == .textMutation && event.flags.isDisjoint(with: [.maskCommand, .maskControl])
        let isSpace = plainKey && event.characters.count == 1 && event.characters.first.map(InvisibleTextBreaks.readable) == " "
        // Option+Delete cuts the whole word before the caret, and Command+Delete the line. Taken
        // as one Backspace, they left the word's first letters counted here, the word typed in
        // its place was counted on top of them (`gp`, cut, then `ge`, made `gge`), and the caret
        // read as inside a word: no strip, and no new word for the spelling side.
        if event.kind == .textMutation, event.keyCode == KeyCode.delete, !event.flags.isDisjoint(with: [.maskAlternate, .maskCommand]) {
            wordTypedAtTheCaret = ""
            spaceTypedInFrontOfText = false
        } else if plainKey, event.keyCode == KeyCode.delete {
            wordTypedAtTheCaret = String(wordTypedAtTheCaret.dropLast())
            spaceTypedInFrontOfText = false
        } else if plainKey, !event.characters.isEmpty, event.characters.allSatisfy(Self.isWordCharacter) {
            wordTypedAtTheCaret += event.characters
        } else {
            spaceTypedInFrontOfText = isSpace && (!wordTypedAtTheCaret.isEmpty || spaceTypedInFrontOfText)
            wordTypedAtTheCaret = ""
        }
    }

    /// See `WordPredictionPresenting.isNewWordTyped`. Asked by the spelling side, which can ask
    /// at the key before this controller has counted it, so one letter more than counted is
    /// the key being heard.
    func isNewWordTyped(before precedingText: String) -> Bool {
        let letters = String(precedingText.reversed().prefix(while: Self.isWordCharacter).reversed())
        guard !letters.isEmpty else { return false }
        return (!wordTypedAtTheCaret.isEmpty && wordTypedAtTheCaret.hasPrefix(letters)) || wordTypedAtTheCaret == String(letters.dropLast())
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "'" || character == "’"
    }

    private func notePasteOrTyping(_ event: CapturedInputEvent) {
        if event.keyCode == KeyCode.pasteV, event.flags.contains(.maskCommand) {
            keysSincePaste = 0
            isPastedLineBehindReturn = false
        } else if event.kind == .textMutation, !event.isRepeat, event.flags.isDisjoint(with: [.maskCommand, .maskControl]) {
            // A key held down is one key: its repeats used to count, and a second of Backspace
            // made pasted text the writer's.
            keysSincePaste = keysSincePaste.map { $0 + 1 }
        }
    }

    /// Moves the text the field is expected to hold on by one key that went to the app.
    ///
    /// Return is the one key followed here and not in `text(_:afterTyping:)`, because what it
    /// does depends on the app. It used to make the text unknown, and nothing was known again
    /// until a read: in a chat app that is slow to report text, the whole first word after a
    /// sent message was typed with no strip, its slip was not fixed at the Space, and the
    /// first read to come back (often one letter of the word) was taken for the field, which
    /// left the keys a few letters short for the rest of the word.
    ///
    /// Whatever Return did, the text before the caret now ends at the start of a line, and
    /// the strip, the capital and a pick's count of letters are the same for "an empty field"
    /// as for "the old text and a line break". So the text is followed as empty. A read still
    /// showing the old line is then a state the keys have left (it is waited out), and a read
    /// that shows anything else (the old text with a new line under it) is believed at once, as
    /// before. Shift+Return adds a line wherever plain Return sends, so that one is exact.
    ///
    /// Not in a one-line field, where Return submits and the text usually stays, and not
    /// while an input method is composing, where Return only accepts its letters.
    private func noteInTheKeys(_ event: CapturedInputEvent) {
        guard !isKeyAlreadyInTheText else { return }
        if event.kind == .textMutation {
            let now = DispatchTime.now().uptimeNanoseconds
            lastEditKeyUptime = now
            frozenCaret.noteKey(at: now)
        }
        if keys.isWaitingForAnyRead {
            wholeTextAtTheFirstKey = focusModel.snapshot.context.flatMap {
                $0.selection.length == 0 ? $0.precedingText + $0.trailingText : nil
            }
        }
        if event.keyCode == KeyCode.delete, keys.text?.isEmpty == true, textBeforeUnconfirmedReturn != nil {
            textBeforeUnconfirmedReturn = nil
            return keys.deleteIntoTheUnknown()
        }
        guard let old = keys.text, !old.isEmpty, let next = Self.text(old, afterReturn: event),
              !isComposingIME(), !isInSingleLineField else {
            if keys.text != nil { hasOnlyMovedTheCaret = event.kind == .navigation }
            keys.apply(keepingStatesWhenUnknown: event.keyCode == KeyCode.delete) { Self.text($0, afterTyping: event) }
            if Self.text("", afterReturn: event) != nil, !isInSingleLineField, !isComposingIME() { keys.noteReturnIntoTheUnknown() }
            return
        }
        keys.jump(to: next)
        // The next line's first word is another word, even when it starts with the letters
        // this line was sent on.
        textHeldTooLong = nil
        textBeforeUnconfirmedReturn = next.isEmpty ? old : nil
        // The caret is no longer at the end of the old line. Where it is known to stand in an
        // empty field the strip can be drawn there at once; otherwise it waits for a read.
        if next.isEmpty { lastCaretRect = caretRectInTheEmptyField }
    }

    private var isInSingleLineField: Bool {
        focusModel.snapshot.context.map { Self.isSingleLine(role: $0.role, subrole: $0.subrole) } ?? false
    }

    /// The text after a plain Return (taken as empty, see `noteInTheKeys`) or Shift+Return (a
    /// line break); nil for any other key.
    private static func text(_ text: String, afterReturn event: CapturedInputEvent) -> String? {
        guard event.keyCode == KeyCode.returnKey || event.keyCode == KeyCode.keypadEnter, !event.isRepeat else { return nil }
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        if modifiers == .shift { return text + "\n" }
        return modifiers.isEmpty ? "" : nil
    }

    /// What Option+Delete leaves of `text`: the last word and the spaces after it are gone.
    /// Only where every app agrees, a run of letters or digits standing after a space or at
    /// the start. With an apostrophe, a hyphen or other marks in the way, apps cut at different
    /// places, and nil leaves it to the next read.
    ///
    /// This is the writer's own way of taking a word back. It used to make the text unknown,
    /// so the word typed in its place got no strip until the app had reported it, which in a
    /// slow app is after its last letter.
    static func text(afterDeletingTheLastWordOf text: String) -> String? {
        var rest = Substring(text)
        while rest.last == " " { rest.removeLast() }
        let word = rest.reversed().prefix { $0.isLetter || $0.isNumber }.count
        guard word > 0 else { return nil }
        rest.removeLast(word)
        guard rest.last.map({ $0 == " " || $0.isNewline }) ?? true else { return nil }
        return String(rest)
    }

    /// What `text` before the caret becomes when `event` reaches the field, or nil when the key
    /// alone does not tell. Only plain typing is followed: a character, with or without Shift,
    /// Option+Space, Delete, and Option+Delete of a plain word. Escape changes no text. Everything else (an
    /// arrow, Tab, a shortcut, input that composes several characters) may move the caret or
    /// edit in a way only the host knows, and the next settled read has to say what the field
    /// holds. Return is followed by `noteInTheKeys`.
    private static func text(_ text: String, afterTyping event: CapturedInputEvent) -> String? {
        if event.keyCode == KeyCode.escape { return text }
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        if event.kind == .textMutation, event.keyCode == KeyCode.delete, modifiers == .option {
            return Self.text(afterDeletingTheLastWordOf: text)
        }
        guard event.kind == .textMutation, isPlainTyping(event, modifiers: modifiers) else { return nil }
        if event.keyCode == KeyCode.delete { return String(text.dropLast()) }
        // One character that a field shows as typed. Return, Tab, forward delete and the function
        // keys also arrive as one "character" (a control code or a private-use one), and what
        // those do to the text is the host's business.
        guard event.characters.count == 1, let scalar = event.characters.unicodeScalars.first,
              event.characters.unicodeScalars.count == 1,
              ![.control, .privateUse, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
        else { return nil }
        // As a read of the field gives it back: any kind of space is the plain one
        // (`InvisibleTextBreaks`), so Option+Space compares equal to what the field then holds.
        return text + String(event.characters.map(InvisibleTextBreaks.readable))
    }

    /// Typing the field shows as typed: a key with no modifier, with Shift, or Option+Space.
    ///
    /// Option+Space types a no-break space, which a read gives back as a plain one
    /// (`InvisibleTextBreaks`). Taken for a shortcut, it took the strip down and left the text
    /// unknown until the next read, so the next word got no strip from the key and a Tab in a
    /// slow app's wait went to the app.
    private static func isPlainTyping(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        if modifiers.isEmpty || modifiers == .shift { return true }
        return modifiers == .option && event.characters.count == 1
            && event.characters.first.map(InvisibleTextBreaks.readable) == " "
    }

    /// The strip's own handling of a key: true when it takes the key from the app.
    private func claims(_ event: CapturedInputEvent) -> Bool {
        noteKeyHeard(event)
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        if event.isRepeat, let taken = claimsRepeat(of: event) { return taken }
        if claimSpaceBehindAQueuedPick(event, modifiers: modifiers) || claimPunctuationAfterPick(event, modifiers: modifiers) {
            return true
        }
        guard isStripUp(for: event, modifiers: modifiers) else { return false }
        if modifiers == .option, !isComposingIME(), let slot = KeyCode.digits.firstIndex(of: event.keyCode) {
            return claimWord(inSlot: slot, for: event)
        }
        guard Self.isPlainTyping(event, modifiers: modifiers) else {
            hide(because: "a shortcut key")
            return false
        }
        if modifiers.isEmpty, claimPickingKey(event) { return true }
        switch event.keyCode {
        case KeyCode.escape:
            isSuppressed = true
            hide(because: "Escape")
            return false
        // Home and End are counted with the arrows. Left to `followKeyLeftToTheApp`, they only
        // marked the strip stale, and its ring stood at the old caret: a Tab on it was taken,
        // the pick found the field changed, and the key did nothing the writer could see.
        case let code where KeyCode.arrows.contains(code) || KeyCode.caretJumps.contains(code)
            || code == KeyCode.returnKey || code == KeyCode.keypadEnter:
            hide(because: "an arrow or Return the strip does not take")
            return false
        // Shift+Tab is the app's (it moves focus back). The ring says "Tab types this word",
        // and it stood there while this Tab did something else.
        case KeyCode.tab where modifiers == .shift:
            hide(because: "Tab with Shift, which is the app's")
            return false
        default:
            followKeyLeftToTheApp(event)
            return false
        }
    }

    /// A key the strip does not take while it is up: the strip is for the text before it, and
    /// the next one is drawn from what the key types.
    private func followKeyLeftToTheApp(_ event: CapturedInputEvent) {
        // Tab is the app's in a one-line field or a code editor. Said in the log, because a Tab
        // that went on with a strip up is otherwise indistinguishable from one that was lost.
        if event.keyCode == KeyCode.tab {
            CotabbyLogger.suggestion.debug("Tab left to the app with a strip up: no ring drawn (Tab takes a word here: \(tabTakesWord))")
            noteTabLeftToTheAppWithAStripUp()
        }
        // Typing on gives up a word chosen with the arrows. Kept, it stopped the strip held for
        // the new text from replacing the old one (`showAwaited`), and the next Return or Tab
        // was taken for a word of the old strip.
        if event.kind == .textMutation { arrowedSlot = nil }
        showing?.isStale = true
        predictAhead(of: event)
    }

    /// The record's line for a Tab that went to the app while a strip was on screen: to the
    /// writer, "the word was shown and Tab did not type it". Nothing counted these, so
    /// nothing could say how often it happens or in which kind of field.
    ///
    /// `what` is one of three fixed words, never the field's role or the app: Tab is the
    /// field's own here (`singleLine`, `codeEditor`), or the field takes a word now and did
    /// not when the strip was drawn (`readChanged`), which is the case to go looking for.
    private func noteTabLeftToTheAppWithAStripUp() {
        var note = TrainingNote(kind: "tabPassed", how: "noRing")
        note.word = word(inSlot: 0) ?? ""
        note.before = StripUseTracker.sentenceSoFar(String(shownText.dropLast(showing?.prediction.prefix.count ?? 0)))
        if tabTakesWord {
            note.what = "readChanged"
        } else if let context = focusModel.snapshot.context, Self.isSingleLine(role: context.role, subrole: context.subrole) {
            note.what = "singleLine"
        } else {
            note.what = "codeEditor"
        }
        onNote?(note)
    }

    /// Whether a strip is on screen for this key to act on. When none is, the key is followed
    /// for the strip it may start.
    private func isStripUp(for event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        if showing == nil, !takeBackGraceStrip(for: event, modifiers: modifiers) {
            noteTabWithNoStrip(event, modifiers: modifiers)
            followKeyWithNoStripUp(event, modifiers: modifiers)
            return false
        }
        // An input method can be switched on from the menu bar with a strip up, and no key says
        // so. The strip's ring then promised a word for a Tab that is the input method's.
        if isComposingIME() {
            hide(because: "an input method is composing")
            return false
        }
        return true
    }

    /// A key-down macOS repeats because the key is held: true when the strip takes it from the
    /// app, false when it goes on, nil when it is handled like a key pressed once.
    private func claimsRepeat(of event: CapturedInputEvent) -> Bool? {
        // The key that picked a word, still down. Option held on a digit a moment too long makes
        // macOS repeat the digit: followed as a held letter, the repeat hid the strip under the
        // pick that was waiting for Option to be let go, and went on to the app as the symbol
        // Option makes of that digit. It still did after a pick that gave up waiting, because
        // by then no strip was up to say whose key it was. Tab held down picked a word at every
        // repeat, thirty a second. So the repeats are known by the key, not by the strip.
        if event.keyCode == heldPickKey {
            return claim(event) {}
        }
        guard event.kind == .textMutation else { return nil }
        noteKeyHeldDown()
        return false
    }

    /// What every key changes before anyone decides whose key it is.
    private func noteKeyHeard(_ event: CapturedInputEvent) {
        pendingDecision = nil
        if !event.isRepeat {
            heldPickKey = nil
            // Another key ends the hold. Left to the check a moment later, the text was made unknown
            // behind that key, and what it typed was forgotten with the rest.
            if !isHoldSettled {
                isHoldSettled = true
                keys.settleAfterAHeldKey()
            }
        }
        if let grace = graceStrip, !Self.picks(event, from: grace.strip) { endGrace() }
        keysSeen &+= 1
        isKeyAlreadyInTheText = takeCharacterShownBeforeHeard(for: event)
        lastKeyUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
        lastKeyUptimeForLag = lastKeyUptimeNanoseconds
        keysFollowTheField = false
        // Escape was for the word at the place the caret was. A key that moves the caret ends that
        // place, as a click does, like the Space that ends the word.
        if [KeyCode.space, KeyCode.returnKey, KeyCode.keypadEnter].contains(event.keyCode)
            || KeyCode.arrows.contains(event.keyCode) || KeyCode.caretJumps.contains(event.keyCode) {
            isSuppressed = false
        }
        // Escape silences the strip for the word being typed. Deleting that word back to the
        // space before it ends it as surely as a space after it does: the word typed in its
        // place used to get no strip, for an Escape pressed on a word that no longer existed.
        // Option+Delete and Command+Delete cut the word (or the line) whatever the keys know.
        if isSuppressed, event.keyCode == KeyCode.delete {
            let cutsTheWord = !event.flags.isDisjoint(with: [.maskAlternate, .maskCommand])
            let left = keys.text.flatMap { Self.text($0, afterTyping: event) }
            if cutsTheWord || left.map({ $0.last.map(\.isWhitespace) ?? true }) == true { isSuppressed = false }
        }
        // Return on a word the writer arrowed to types that word; it does not send the line.
        // Shift+Return counts too: in a chat box it starts the next line of the same message, and
        // the line it ends is as finished as one that was sent. Only plain Return used to count,
        // which recorded the last line of a message and dropped every line before it. So does
        // Command+Return, which sends in the apps where plain Return starts a new line.
        //
        // Only a plain Return takes the arrowed word (`claimPickingKey`). Shift+Return and
        // Command+Return with a word arrowed to go to the app all the same, and the line they
        // ended or sent was not learned.
        let picksArrowedWord = arrowedSlot != nil && ShortcutModifierMask(eventFlags: event.flags).isEmpty
        if event.keyCode == KeyCode.returnKey, !picksArrowedWord,
           event.flags.isDisjoint(with: [.maskAlternate, .maskControl]) {
            learnSentLine()
            // The paste count is not cleared here: where Return does not empty the field (an
            // editor, a note), the pasted line is still its text, and the next read learned it
            // as a finished sentence. The read that shows the field empty clears it.
            isPastedLineBehindReturn = keysSincePaste != nil
        }
    }

    /// A key while no strip is on screen (nothing to complete a moment ago, or the writer had
    /// stopped). It may start a word, and the strip for that is drawn now.
    ///
    /// One case comes first. A strip can be held back for the language model while nothing is
    /// on screen, and a key that is not typing (Return, Escape, an arrow, a shortcut) ends it:
    /// that strip was for the text before the key. Left alone it came up a moment later over a
    /// message that had just been sent, and Escape did not silence the word.
    private func followKeyWithNoStripUp(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) {
        if awaited != nil, event.kind != .textMutation || !Self.isPlainTyping(event, modifiers: modifiers) {
            if event.keyCode == KeyCode.escape { isSuppressed = true }
            hide(because: "a key that is not typing, while the strip waited for the language model")
            return
        }
        predictAhead(of: event)
    }

    /// Draws the strip for the text this key leaves in the field, from the key itself, without
    /// waiting for the host to publish it to Accessibility (30–400 ms in the apps that are slow
    /// at it, often longer than the gap to the writer's next key).
    ///
    /// Every key is followed, not only the first after a read: `keys.text` is the last read
    /// with each key since applied, so a burst of ten letters is ten exact steps, and it is nil
    /// as soon as one key's effect is not known. Every character is followed, not only letters:
    /// after `-` or `/` the next word is predicted as after a space, and after a period or a
    /// digit there is nothing to complete. When there is nothing to complete, or the text is not
    /// known, the strip comes down. It used to stay as it was, which left the completions of the
    /// word before a hyphen standing over the word after it.
    ///
    /// The strip drawn here is marked stale: a pick reads the field first and acts only if the
    /// field shows this text (`refreshIfStale`). The read that follows the key confirms the strip
    /// (`confirmStripDrawnAhead`) or replaces it.
    private func predictAhead(of event: CapturedInputEvent) {
        guard event.kind == .textMutation, isEnabled(), !isSuppressed else { return }
        // The letters an input method is composing are not the text: a strip for them offers
        // English words for the romanized sounds of Japanese or Korean, with a ring on a word
        // that Tab, the input method's own key, will not type.
        guard !isComposingIME() else {
            hide(because: "an input method is composing")
            return
        }
        // The spelling gate is about to fix this word or put its bar up, and either one hides this
        // strip. Redrawing it here would show for a few milliseconds and be thrown away, and the
        // redraw (a window-server round trip) is main-thread time taken from the fix itself. With
        // the bar or the sentence card still up from the key before, the strip waits for the read
        // that takes that panel down; two panels would stack.
        guard !isSpellingPending(), !isAnotherPanelUp() else { return }
        // Each way out has its own words: the reason is what the log and the record say about a
        // Tab that found no strip, and "one of three things" told nobody which to fix.
        let textNow = isKeyAlreadyInTheText ? keys.text : keys.text.flatMap { Self.text($0, afterTyping: event) }
        guard let text = textNow, let sequence = field?.sequence, let caretRect = showing?.caretRect ?? lastCaretRect else {
            hide(because: "what the last key did to the text is not known yet")
            return
        }
        guard !isCaretInsideAWord(givenTextNow: text) else {
            hide(because: "the field reads as having a letter after the caret")
            return
        }
        guard let prediction = predict(text) else {
            hide(because: "the last key left nothing to complete")
            return
        }
        showOrAwait(Showing(prediction: prediction, caretRect: caretRect, focusChangeSequence: sequence, isStale: true), for: text)
    }

    func decideCaptureKey(_ keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision {
        guard let pending = pendingDecision, pending.keyCode == keyEvent.keyCode else {
            return .notHandled
        }
        pendingDecision = nil
        return pending.consume ? .consume : .passThrough
    }

    /// The unmodified keys that pick from the strip: Tab types the highlighted word, the arrows
    /// move the highlight when the app has no use for them (see the file overview), and Return
    /// types the highlighted word once the arrows have moved it.
    private func claimPickingKey(_ event: CapturedInputEvent) -> Bool {
        // While an input method is composing, these keys are its own: Tab and Return choose
        // among its candidates, the arrows move inside what is being composed. Nothing Cotabby
        // types would land as typed either.
        guard !isComposingIME() else { return false }
        let hasArrowed = arrowedSlot != nil
        switch event.keyCode {
        case KeyCode.tab where ringedSlotOnScreen != nil || hasArrowed:
            return claimHighlightedWord(event)
        // `where` binds to one pattern only, so each key carries its own condition.
        case KeyCode.returnKey where hasArrowed, KeyCode.keypadEnter where hasArrowed:
            return claimHighlightedWord(event)
        case KeyCode.right where forwardArrowStepsAlongTheStrip, KeyCode.down where hasArrowed && forwardArrowStepsAlongTheStrip:
            return claimStep(event, by: 1)
        case KeyCode.left where backwardArrowStepsAlongTheStrip, KeyCode.up where backwardArrowStepsAlongTheStrip:
            return claimStep(event, by: -1)
        default:
            return false
        }
    }

    /// An arrow that moves the highlight. The highlight moves now, so the next key (another
    /// arrow, Tab, Return) finds it where the writer sees it. If the key turns out to have
    /// reached the app as well (the tap that keeps keys from it was switched off), the caret has
    /// moved there too, and the strip steps aside as it does for any arrow it did not take: a
    /// highlight on the second word over a caret that is now somewhere else promised a pick
    /// into the wrong place.
    private func claimStep(_ event: CapturedInputEvent, by delta: Int) -> Bool {
        moveHighlight(by: delta)
        let stepAside = { self.hide(because: "an arrow the strip took reached the app as well") }
        let taken = claim(event, ifTheKeyReachedTheApp: stepAside, action: {})
        stepClaim = claimsMade
        return taken
    }

    /// The number of the last claim that was an arrow's step (see `noteClaimedKeyReachedTheApp`).
    private var stepClaim: Int?

    /// Whether Right (and Down, once the writer is choosing) steps to the next word.
    ///
    /// At the end of the field the caret has nowhere to go, so the arrow is the strip's and the
    /// highlight wraps round. With a line below, the arrow is the strip's until the last word:
    /// one more press steps the caret onto that line, so a writer who meant the caret all along
    /// is held for as many presses as the strip has words and no longer. With text after the
    /// caret on its own line the first arrow is the caret's.
    ///
    /// "The end of its line" lets blank space stand between the caret and the line break
    /// (`CaretLinePosition.isAtEndOfLine`), which the rule for a pick's own space does not
    /// (`caretEndsItsLine`): a line left with a space at its end read as text to the right,
    /// and on that line the arrows did nothing.
    private var forwardArrowStepsAlongTheStrip: Bool {
        if nothingFollowsTheCaret { return true }
        let isFreeToStep = CaretLinePosition.isAtEndOfLine(trailingText: trailingTextBeyondTheKeys)
            || isFinishingAWordInsideTheLine || arrowedSlot != nil
        guard isFreeToStep else { return false }
        guard let words = showing?.prediction.words else { return false }
        return (arrowedSlot ?? (tabTakesWord ? 0 : -1)) < words.count - 1
    }

    /// The strip completes letters the writer is typing in the middle of a line, as when a slip
    /// is cut and the word begun again (`can be simpli| here`). Right then steps along the
    /// strip as it does at the end of a line, and gives the caret back at the last word.
    ///
    /// The first Right used to be the caret's whenever text followed on the line. In two notes
    /// the writer, fixing a word mid-sentence, pressed Right to reach the word they wanted: the
    /// caret jumped into the next word, the strip went, and the Tab after it typed a tab into
    /// the sentence. Halfway through a word nobody moves the caret one character to the right;
    /// a writer who did is held for as many presses as the strip has words, and no more.
    private var isFinishingAWordInsideTheLine: Bool {
        (keys.text ?? shownText)?.last?.isLetter == true
    }

    /// Whether Left and Up step back a word: once the writer is choosing, and not from the first
    /// word. There the key is the caret's again and the strip steps aside. It used to go round
    /// to the last word, so after one Right pressed by mistake no arrow would move the caret
    /// for as long as the strip stood.
    ///
    /// Except on a first word reached by going round from the last: the writer has just come
    /// from the other end, is plainly choosing, and Left takes them back there. That only
    /// happens where nothing follows the caret, so the arrow had nowhere to move it anyway.
    private var backwardArrowStepsAlongTheStrip: Bool {
        guard let slot = arrowedSlot else { return false }
        return slot > 0 || isOnTheFirstWordByWrapping
    }

    private func redraw() {
        guard let current = showing else { return }
        ringedSlotOnScreen = arrowedSlot ?? (tabTakesWord ? 0 : nil)
        panel.showWordStrip(
            words: current.prediction.words,
            selectedIndex: ringedSlotOnScreen,
            caretRect: current.caretRect
        )
    }

    /// The slot the ring was on when the strip was last drawn; nil with no strip, or with one
    /// drawn without a ring (a one-line field or a code editor, before an arrow is pressed).
    ///
    /// Tab is decided by this and not by asking again what kind of field has focus. The ring is
    /// the promise the writer sees. The kind of field is read from the app, and one read that
    /// comes back wrong while the strip stands (another element answering for the field, see
    /// `UnansweredReadGrace.believesField`) used to turn that Tab into the app's key with the
    /// ring still on the word.
    private var ringedSlotOnScreen: Int?

    /// Nothing follows the caret on its line, so the Right arrow has nowhere to take it and can
    /// move the highlight instead. With text to the right the key stays caret movement.
    private var caretEndsItsLine: Bool {
        guard let next = trailingTextBeyondTheKeys.first else { return true }
        return next.isNewline
    }

    /// The text after the caret, or none when the read caught the caret from before the writer's
    /// last keys: the letters after it are then those keys, not text that was already there
    /// (`TextFromKeys.isCaretBehindItsText`). Only the check for a caret inside a word knew
    /// this. Taken as text of the line by the other two, the letters made a Tab type its word
    /// with no space after it and take down the strip for the next word.
    private var trailingTextBeyondTheKeys: String { trailingText(beyondKeysThatLeft: nil) }

    private func trailingText(beyondKeysThatLeft textNow: String?) -> String {
        guard let context = focusModel.snapshot.context else { return "" }
        let trailing = context.trailingText
        return keys.isCaretBehindItsText(before: context.precedingText, after: trailing, textNow: textNow) ? "" : trailing
    }

    /// Only blank space follows the caret in the whole field, so the Right arrow has nowhere to
    /// take it and the highlight can go round and round. At the end of a line with text on the
    /// next one, Right steps onto that line once the highlight has reached the last word.
    ///
    /// A line break is somewhere to go, also when the lines below are empty (a note that ends
    /// in blank lines). Counted as blank space, it had the highlight go round for as long as
    /// the strip stood, and Right never reached the line below.
    private var nothingFollowsTheCaret: Bool {
        trailingTextBeyondTheKeys.allSatisfy { $0.isWhitespace && !$0.isNewline }
    }

    /// Steps the highlight along the strip, wrapping at either end. The first Right goes to the
    /// second word where Tab already means the first, and to the first word where nothing is
    /// highlighted yet (single-line fields and code editors).
    private func moveHighlight(by delta: Int) {
        guard let words = showing?.prediction.words, !words.isEmpty else { return }
        let current = arrowedSlot ?? (tabTakesWord ? 0 : -1)
        let next = (current + delta + words.count) % words.count
        arrowedSlot = next
        isOnTheFirstWordByWrapping = delta > 0 && next < current
        panel.setSelectedIndex(next)
        onPickForeseen?(shownText.dropLast(showing?.prediction.prefix.count ?? 0) + words[next] + " ")
    }

    /// Tab or Return on the highlighted word.
    private func claimHighlightedWord(_ event: CapturedInputEvent) -> Bool {
        guard let word = wordTheWriterSaw(inSlot: arrowedSlot ?? 0) else { return false }
        heldPickKey = event.keyCode
        guard !isPickQueued else { return claim(event) {} }
        isPickQueued = true
        // Tab on the first word, with no arrow pressed, asks for "the best word for my letters"
        // more than for the word in that slot (see `type`); the letters it completed are kept
        // to tell whether the writer has typed further into the same word since.
        let lettersAtTheKey = arrowedSlot == nil ? showing?.prediction.prefix : nil
        // The keys heard up to this one: a key heard before the pick runs came after it, and the
        // pick tells those apart from letters typed before it (see `type`).
        let keysAtTheKey = keysSeen
        let prefixAtTheKey = showing?.prediction.prefix
        let isOnASlip = lettersAtTheKey != nil && showing?.prediction.isPrefixNoWord == true
        isPickQueuedForTheNextTurn = true
        return claim(event) {
            self.isPickQueued = false
            self.isPickQueuedForTheNextTurn = false
            self.commit(word: word, tab: TabAtTheKey(
                letters: lettersAtTheKey, keysSeen: keysAtTheKey, prefix: prefixAtTheKey, isOnASlip: isOnASlip
            ))
        }
    }

    /// A Space heard after a Tab or Return whose pick has not run yet: on a busy Mac the writer's
    /// habit Space can be heard before the main queue's turn for the pick comes. It went to the
    /// app, the keys and the strip moved on to the next word, and the pick then found the word
    /// finished and typed nothing (`I want to g `).
    ///
    /// The Space is taken and waits behind the pick on the main queue. If the pick typed its word
    /// and space, the Space is the habit one after it and is dropped, as it is after any pick
    /// (`claimPunctuationAfterPick`). If not (the pick typed nothing, or joined text after the
    /// caret with no space of its own), the Space is the writer's and is typed here, since the
    /// key was kept from the app.
    private func claimSpaceBehindAQueuedPick(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        guard isPickQueuedForTheNextTurn, event.kind == .textMutation, event.keyCode == KeyCode.space,
              modifiers.isEmpty || modifiers == .shift else { return false }
        return claim(event, ifTheKeyReachedTheApp: { self.noteKeysMayHaveGoneUnheard() }, action: {
            guard self.pickedText == nil else {
                self.pickedText = nil
                return
            }
            guard self.inserter.insert(" ") else { return }
            self.keys.apply { Self.text($0, afterTyping: event) }
            self.noteWordTypedAtTheCaret(event)
            // The strip on screen is for the text before the space. The one after it is drawn
            // from the keys, as after a fix, when they know the text.
            self.hide(because: "a Space was typed after a pick that typed no space")
            if let text = self.keys.text { self.showNextWord(afterFix: text) }
        })
    }

    /// Option+digit on a slot. The key is taken even when the slot is empty, so the chord never
    /// types its own character (`¡`, `™`) while a strip is up. The pick waits for Option to be let
    /// go, and the language model may reorder the strip in that time, so the word in the slot now
    /// is what is carried (see `commit(word:)`).
    private func claimWord(inSlot slot: Int, for event: CapturedInputEvent) -> Bool {
        let word = wordTheWriterSaw(inSlot: slot)
        heldPickKey = event.keyCode
        guard !isPickQueued else { return claim(event) {} }
        isPickQueued = true
        let keysAtTheKey = keysSeen
        let prefixAtTheKey = showing?.prediction.prefix
        return claim(event) {
            ModifierRelease.perform {
                self.isPickQueued = false
                guard let word else { return }
                // Option still down after the longest wait (held to pick the next word too,
                // say). A word that replaces typed letters is refused by the inserter then; one
                // that follows a space used to be typed anyway and arrived as Option symbols.
                guard !ModifierRelease.isChangingTypedText else {
                    self.miss(.notTyped, word: word)
                    return
                }
                self.commit(word: word, tab: TabAtTheKey(letters: nil, keysSeen: keysAtTheKey, prefix: prefixAtTheKey))
            }
        }
    }

    /// A click on a word picks it. The second click of a double-click does not: by then the
    /// strip under the pointer holds the words for after the pick, and the click would type
    /// the first of those as well.
    private func pickClicked(slot: Int) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- lastClickPickUptime >= Self.clickPickQuietNanoseconds, !isComposingIME(), let word = word(inSlot: slot) else { return }
        lastClickPickUptime = now
        commit(word: word)
    }

    private var lastClickPickUptime: UInt64 = 0
    /// Shorter than a deliberate second click on the next word, longer than a double-click.
    private static let clickPickQuietNanoseconds: UInt64 = 350_000_000

    private func word(inSlot slot: Int) -> String? {
        guard let words = showing?.prediction.words, words.indices.contains(slot) else { return nil }
        return words[slot]
    }

    /// Types `word` if the strip still offers it. A pick from the keyboard is carried as the word,
    /// not its slot: the strip can show other words by the time the pick runs (keys typed since it
    /// was drawn, or the language model's answer arriving), and a slot number would then type a
    /// word the writer never chose.
    ///
    /// By the time this runs the key that picked has been taken from the app, so a pick that
    /// types nothing is a key that did nothing at all. Each way the field can disagree with the
    /// strip therefore has an answer other than giving up at once:
    ///
    /// - The field lacks the last letters (`FieldCheck.behind`) and they were typed a moment ago:
    ///   the app has them and has not told Accessibility yet. The pick is typed from the keys.
    ///   Its Backspaces and letters queue behind the writer's own keys, so they reach the app in
    ///   the right order whether or not it has published anything. This used to wait for the
    ///   field, up to 1.2 s, and the wait ended without a word as soon as the writer typed on,
    ///   which in an app that publishes late (the one this writer works in all day) was the
    ///   usual way a Tab came to nothing.
    /// - The field holds text the keys did not leave (`FieldCheck.changed`): often a read taken
    ///   while a key was landing, with the text from before it and the caret from after. It is
    ///   read once more a moment later.
    /// - Another edit of Cotabby's own is still landing (`PickMiss.editInFlight`): the pick is
    ///   tried once more when it has.
    ///
    /// What is left is recorded with its reason (`miss`), so a week's record says which of them
    /// still happens.
    private func commit(word: String, attempt: Int = 0, tab: TabAtTheKey = .none) {
        aKeyMayHaveGoneUnheard = false
        switch refreshIfStale(isSecondLook: attempt > 0) {
        case .current:
            type(word, attempt: attempt, tab: tab)
        case .heldByKeys:
            type(word, attempt: attempt, fromKeys: true, tab: tab)
        case .behind where appMayStillPublishTheLastKeys:
            guard bringStripUpToTheKeys() else {
                let keysKnown = keys.text != nil
                CotabbyLogger.suggestion.debug("Pick: the field is behind the keys, which leave no word (keys known: \(keysKnown))")
                miss(.fieldChanged, word: word)
                return
            }
            type(word, attempt: attempt, fromKeys: true, tab: tab)
        case .behind:
            missLeavingAStripForTheField(.hostNeverCaughtUp, word: word)
        case .changed where attempt == 0:
            retryPick(of: word, after: secondsUntilTheFieldCanBeReadAgain, tab: tab)
        case .changed:
            missLeavingAStripForTheField(.fieldChanged, word: word)
        }
    }

    /// A pick given up because the field does not hold what the keys left. The writer pressed
    /// Tab, waited out the second read, got no word, and was then left with no strip either.
    /// The field has just been read, and that read is all there is to go on: the keys start
    /// again from it and the strip is drawn for it, so the next Tab has a word that fits.
    ///
    /// Not from a snapshot the tracker kept because it did not believe its latest read, and
    /// not from one with a selection: the keys would start from text that may be gone, and the
    /// next Tab would count its letters against it. The strip goes instead.
    private func missLeavingAStripForTheField(_ reason: PickMiss, word: String) {
        notePickMiss(reason, word: word)
        guard let current = showing, let context = focusModel.snapshot.context, !context.isSecure,
              context.focusChangeSequence == current.focusChangeSequence,
              !focusModel.lastReadWasNotBelieved, context.selection.length == 0 else {
            hide(because: "a pick typed nothing (\(reason.rawValue))")
            return
        }
        keys.settle(on: context.precedingText)
        guard !caretIsInsideAWord, let prediction = predict(context.precedingText) else {
            hide(because: "a pick typed nothing (\(reason.rawValue))")
            return
        }
        show(
            Showing(prediction: prediction, caretRect: context.caretRect, focusChangeSequence: current.focusChangeSequence),
            for: context.precedingText
        )
    }

    /// What a Tab or Return carries to its pick, which runs a turn of the main queue later.
    private struct TabAtTheKey {
        /// For a Tab on the first word with no arrow pressed, the letters the strip on screen
        /// completed when the key was pressed; nil for a pick of one particular word (a digit, a
        /// click, an arrowed slot).
        let letters: String?
        /// The keys heard (`keysSeen`) up to and with the Tab or Return; nil for a pick that is
        /// not one of theirs.
        let keysSeen: UInt64?
        /// The letters the strip completed at the key, for any pick (`letters` is only for a Tab on
        /// the first word). A pick that finds more of them by the time it runs typed over a key
        /// that came after it.
        let prefix: String?
        /// The letters in `letters` are no word (`NextWordPrediction.isPrefixNoWord`).
        var isOnASlip = false

        static let none = TabAtTheKey(letters: nil, keysSeen: nil, prefix: nil)
    }

    private func type(_ word: String, attempt: Int, fromKeys: Bool = false, tab: TabAtTheKey = .none) {
        let lettersAtTheKey = tab.letters
        // A key heard after the Tab and before its pick ran is the next word's (a busy main thread
        // hears it first). Its letter is not one "typed between seeing the word and pressing Tab".
        let keyFollowedTheTab = tab.keysSeen.map { $0 != keysSeen } ?? false
        guard let current = showing else {
            miss(.wordGone, word: word)
            return
        }
        // The word picked is on the strip for the text as it now stands, `get` on the one for `ge`, and
        // typing the rest of it would put the letter that followed the key inside the word picked.
        if keyFollowedTheTab, let atTheKey = tab.prefix, atTheKey != current.prediction.prefix {
            notePickMiss(.keyFollowed, word: word)
            hide(because: "a pick typed nothing (\(PickMiss.keyFollowed.rawValue))")
            return
        }
        // The strip was just made the one for the text as it stands (`refreshIfStale`,
        // `bringStripUpToTheKeys`), and the word asked for may not be on it: the writer typed a
        // letter between seeing the word and pressing Tab. A word that still completes those
        // letters is what they asked for, on the strip or not (a longer prefix reorders the
        // five that fit).
        let asked = word
        var word = word
        if !current.prediction.words.contains(word), !Self.completes(current.prediction.prefix, with: word) {
            // A word that does not complete them is no longer what they are typing. For a Tab
            // on the first word that is the usual way a Tab "did nothing": the writer types
            // `rep` and Tab in one motion, the strip for `rep` is still held back for the
            // language model, and the one on screen is the strip for `re` with another word
            // first. The key was taken, nothing was typed, and they pressed Tab again, which
            // typed the first word for `rep`. That second Tab is what the first one meant, so
            // the first one does it. Only while they are further into the same word: after a
            // space the strip is for the next word, which nobody asked for.
            //
            // Not with a key heard after the Tab: an `e` typed after Tab on `go` for `g` made
            // the letters `ge`, and the pick typed `get`, a word the writer never ringed, with
            // their `e` in it. Then the pick types nothing, and is recorded as a key that followed.
            guard !keyFollowedTheTab, let before = lettersAtTheKey, let top = current.prediction.words.first,
                  Self.isFurtherIntoTheSameWord(current.prediction.prefix, than: before) else {
                // A pick of one particular word, or a Tab that came after the word's space: the
                // strip stays up, now with the words for the text as it stands, so the next key
                // has something true to pick. The second is recorded apart, to learn how often a
                // writer presses Space and Tab faster than the next strip is drawn.
                let finishedSince = lettersAtTheKey?.isEmpty == false && current.prediction.prefix.isEmpty
                if finishedSince, !keyFollowedTheTab, tab.isOnASlip, typeOverTheFinishedSlip(word, tab: tab, fromKeys: fromKeys) { return }
                let reason: PickMiss = keyFollowedTheTab ? .keyFollowed : (finishedSince ? .wordFinished : .wordGone)
                notePickMiss(reason, word: word)
                return
            }
            word = top
        }
        // Read before the pick moves the strip on to the next word.
        let textBeforeTheWord = String(shownText.dropLast(current.prediction.prefix.count))
        switch commit(word, fromKeys: fromKeys) {
        case nil:
            // Written once the word is typed, so the record counts Tabs this saved and not ones
            // that went on to fail for another reason (those are a `pickMiss`).
            if word != asked { notePickedTopWord(word, before: textBeforeTheWord) }
        case .editInFlight where attempt == 0:
            // With the word asked for, not the one put in its place: the second try works that
            // out again from the strip it finds.
            retryPick(of: asked, after: SyntheticEventPoster.secondsUntilSettled + 0.01, tab: tab)
        case let reason?:
            miss(reason, word: word)
        }
    }

    /// Space and Tab pressed in one motion on a slip: `word` stood first on the strip for its letters, and
    /// the strip for the next word had not been drawn yet. Types it over the slip and its space.
    ///
    /// The Tab used to be taken and nothing typed, since the word had been finished. But the only strip the
    /// writer had seen was the slip's, with the ring on this word, and they typed the slip again and pressed the
    /// same two keys again. A finished word that is a word stays as it is: there, nobody asked for another.
    ///
    /// - Returns: false when the field does not end in that slip and one space, or the edit was refused.
    private func typeOverTheFinishedSlip(_ word: String, tab: TabAtTheKey, fromKeys: Bool) -> Bool {
        guard let current = showing, let letters = tab.letters else { return false }
        let slip = shownText.suffix(letters.count + 1)
        guard slip.last == " ", slip.dropLast().lowercased() == letters.lowercased(),
              shownText.dropLast(slip.count).last.map(Self.isWordCharacter) != true else { return false }
        // The strip as it would stand if the space were one of the letters: the pick then deletes both.
        var overTheSlip = Showing(
            prediction: NextWordPrediction(prefix: String(slip), words: [word]),
            caretRect: current.caretRect, focusChangeSequence: current.focusChangeSequence
        )
        overTheSlip.isStale = current.isStale
        showing = overTheSlip
        guard commit(word, fromKeys: fromKeys) == nil else {
            showing = current
            return false
        }
        return true
    }

    /// - Parameter before: the text in front of the word, like a `pickMiss` carries: the export
    ///   places a note in its sentence by it, and a note with none was only ever placed at a
    ///   sentence's first word.
    private func notePickedTopWord(_ word: String, before: String) {
        var note = TrainingNote(kind: "pickTop", how: "lettersSince")
        note.word = word
        note.before = StripUseTracker.sentenceSoFar(before)
        onNote?(note)
    }

    /// Tries the pick of `word` once more after `delay`, unless the writer has typed on by then:
    /// the strip is then the one for their new text, and the word was asked for before it.
    /// `tab` goes with it: the second try is still the same Tab (see `type`).
    ///
    /// For a Tab, "typed on" counts from the Tab itself. A Space heard before the first try ran
    /// is typed by `claimSpaceBehindAQueuedPick` when that try typed nothing, and a word typed by
    /// this second try would then land after it.
    private func retryPick(of word: String, after delay: TimeInterval, tab: TabAtTheKey) {
        let key = tab.keysSeen ?? keysSeen
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard self.keysSeen == key else {
                self.notePickMiss(.keyFollowed, word: word)
                return
            }
            self.commit(word: word, attempt: 1, tab: tab)
        }
    }

    /// A pick typed nothing: the strip goes (its ring promised a word for Tab and Tab was
    /// taken), and the record hears why.
    private func miss(_ reason: PickMiss, word: String) {
        notePickMiss(reason, word: word)
        hide(because: "a pick typed nothing (\(reason.rawValue))")
    }

    private func notePickMiss(_ reason: PickMiss, word: String) {
        CotabbyLogger.suggestion.debug("Pick typed nothing: \(reason.rawValue)")
        var note = TrainingNote(kind: "pickMiss", how: reason.rawValue)
        note.word = word
        note.before = StripUseTracker.sentenceSoFar(String(shownText.dropLast(showing?.prediction.prefix.count ?? 0)))
        onNote?(note)
    }

    /// True while a field that lacks the writer's last letters is only late with them: they were
    /// typed within the longest time an app has been seen to take (`longestHostLagNanoseconds`).
    /// After that the app did something else with those keys, and the field is right.
    ///
    /// A field that lacks only the space after the last word is late with it however long ago
    /// it was typed (`TextFromKeys.isMissingOnlyTheSpaceAtTheEnd`). The word a pick types there
    /// goes in after that space, which the app has, and deletes nothing.
    private var appMayStillPublishTheLastKeys: Bool {
        if let read = focusModel.snapshot.context?.precedingText, keys.isMissingOnlyTheSpaceAtTheEnd(read) { return true }
        // Longer than an app is ever late with a key: the writer who presses Tab has their own text
        // and the strip in front of them, and the two agree. In an app that had stopped reporting,
        // the ones who had read the strip for a second first were the ones whose Tab did nothing.
        guard let typed = lastTypingKeyUptime else { return false }
        return DispatchTime.now().uptimeNanoseconds &- typed < longestFreezeNanoseconds
    }

    /// Makes the strip the one for the text the keys left, when it is still the one from a key
    /// before (a strip held back for the language model leaves the older one on screen). False
    /// when that text is not known or has nothing to complete.
    private func bringStripUpToTheKeys() -> Bool {
        guard let text = keys.text, let current = showing else { return false }
        guard text != shownText else { return true }
        guard let prediction = predict(text) else { return false }
        show(
            Showing(
                prediction: prediction, caretRect: current.caretRect,
                focusChangeSequence: current.focusChangeSequence, isStale: true
            ),
            for: text
        )
        return true
    }

    /// How long after a read that disagreed with the keys the field is read again before a pick
    /// is given up: longer than the gap between the two requests of one read (text, then caret)
    /// in a slow app, far shorter than anything the writer notices.
    private static let fieldRereadSeconds: TimeInterval = 0.03

    /// When the second look at the field for a pick is taken. After a slow read the field is
    /// left alone for twice the read's length (`FieldReadPacing`), and a second look inside that
    /// rest is answered with the same text as the first: in an app slow enough to need the
    /// second look, the 30 ms one never saw anything new and the pick was given up. So the
    /// second look waits out the rest.
    private var secondsUntilTheFieldCanBeReadAgain: TimeInterval {
        let lastRead = UInt64(max(0, focusModel.lastReadMilliseconds)) * 1_000_000
        let rest = TimeInterval(FieldReadPacing.rest(afterReadOf: lastRead)) / 1_000_000_000
        return max(Self.fieldRereadSeconds, rest + 0.005)
    }

    /// What a read of the field says about the strip, asked before a pick.
    private enum FieldCheck {
        /// The field holds the text the strip is for.
        case current
        /// The latest read shows less than a strip an earlier read confirmed, and the keys
        /// still hold all of its text (`readLostTextTheKeysStillHold`).
        case heldByKeys
        /// The field holds that text without its last few keys: the host has not published them.
        case behind
        /// Another field, other text, or text nobody can vouch for.
        case changed
    }

    /// Records that the tap should swallow this key and runs `action` one runloop turn later: posting
    /// synthetic keys from inside the tap callback for the key being handled is unreliable (see
    /// `EmojiPickerController`).
    ///
    /// `ifTheKeyReachedTheApp` is what to do when the key could not be kept from the app after
    /// all. Without one the claim was a pick, and the pick is given up and recorded as a miss.
    private func claim(
        _ event: CapturedInputEvent,
        ifTheKeyReachedTheApp: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) -> Bool {
        pendingDecision = PendingDecision(keyCode: event.keyCode, consume: true)
        claimsMade &+= 1
        keysSeenAtLastClaim = keysSeen
        keyCodeOfLastClaim = event.keyCode
        let mine = claimsMade
        DispatchQueue.main.async {
            // The tap can be off right now with no notice handled yet: macOS switched it off
            // while the main thread was busy, this block came up before the notice did, and
            // the key went to the app. The pick used to type its word on top of the tab
            // character the app had just typed, or after focus had left the field.
            guard self.claimWhoseKeyReachedTheApp != mine, !self.isConsumingTapOff() else {
                if let ifTheKeyReachedTheApp {
                    ifTheKeyReachedTheApp()
                } else {
                    self.isPickQueued = false
                    self.isPickQueuedForTheNextTurn = false
                    self.miss(.keyReachedTheApp, word: self.word(inSlot: self.arrowedSlot ?? 0) ?? "")
                }
                return
            }
            action()
        }
        return true
    }

    /// The key monitor found the tap that keeps keys from the app switched off at the moment a
    /// panel took a key: macOS does that to a tap whose app answered late, and lets every key
    /// through until the tap is switched on again. The key the strip took has therefore reached
    /// the app (Tab moved focus, or typed a tab), and the word is not typed on top of that: it
    /// would land after the tab, or in the control focus moved to. The record hears of it.
    ///
    /// Only the claim made at the last key heard is dropped; another panel may have taken this
    /// key, and an earlier claim of the strip's may still be waiting for its turn.
    ///
    /// The notice can also come after the claim has had its turn: the monitor learns it at the
    /// consuming tap's turn for the key when the tap was switched off in between. A pick has
    /// typed by then and nothing is to be done. A step has only moved the highlight, and the
    /// strip can still step aside for the caret the app moved, so it does that here.
    ///
    /// `keyCode` says which key, when the monitor knows. Without it the notice was only taken
    /// when no key had been heard since the claim, and on a slow main thread the next letter
    /// is heard before the consuming tap's turn for the Tab: the notice was dropped and the
    /// word typed after the tab character.
    func noteClaimedKeyReachedTheApp(keyCode: CGKeyCode? = nil) {
        let noKeySince = keysSeenAtLastClaim == keysSeen
        guard noKeySince || (keyCode != nil && keyCode == keyCodeOfLastClaim) else { return }
        claimWhoseKeyReachedTheApp = claimsMade
        if noKeySince, stepClaim == claimsMade, showing != nil {
            hide(because: "an arrow the strip took reached the app as well")
        }
    }

    /// macOS switched a key tap off (Cotabby answered one key too late) and has just been asked
    /// to switch it on again. Until that notice was handled every key went straight to the app
    /// and none was heard here, so the strip on screen may be for letters the field has moved
    /// past, and the record of the text is short by those keys. Nothing said so: the strip
    /// stayed up looking current, and a Tab on it counted its Backspaces against the old
    /// letters. It is marked stale, so a pick reads the field first, and the text is taken from
    /// the field again once it is quiet. The strip is not taken down; nothing flickers.
    ///
    /// Not while an edit of Cotabby's own is still to be checked. Forgetting the text then
    /// ended that check unverified, and a pick is exactly when a tap goes off (Backspaces, the
    /// word, a slow read after): the one letter a lost Backspace left stayed. The text is kept
    /// for the check; a key that did go unheard makes the next read disagree with it, which
    /// ends the check with no repair and starts the keys again from that read.
    func noteTapSwitchedOff(_ tap: String) {
        // Only the listening tap hears the keys. With the other tap off, or after a typing
        // hold that ran its full length, every key was still heard, and treating those as
        // lost keys made the next Tab wait for a second look it did not need.
        guard tap == "observer" else { return }
        noteKeysMayHaveGoneUnheard()
    }

    func noteKeysMayHaveGoneUnheard() {
        showing?.isStale = true
        awaited?.showing.isStale = true
        finishEditCheckIfTooOld()
        guard editToCheck == nil else { return }
        keys.settle(on: nil)
        settleOnTheFieldOnceQuiet()
    }

    /// Whether a read that is not the keys' text can still stand for it at a pick: it ends in
    /// the word the keys left, or the keys know no text and the pick's second look still holds
    /// the text the strip was drawn for, with every letter heard since.
    private func holdsTheWordTheKeysLeft(_ read: String, isSecondLook: Bool) -> Bool {
        if let typed = keys.text { return Self.endInTheSameWord(read, typed) }
        return isSecondLook && TextFromKeys.isSameText(read, shownText) && !keys.isShortOfTheKeys(read)
    }

    /// Keys typed since the strip was computed are in the field but not in the strip; re-read the
    /// field so a pick never lands on a prefix the writer has already extended.
    ///
    /// The re-read is only believed when it shows every key typed since (`keys`). A host
    /// that publishes late still reports the text before those keys; a strip rebuilt from that
    /// would count its backspaces against letters the field has already moved past (`wh` typed, `w`
    /// read back, one backspace takes the `h`: `wwhich`). Then the pick is dropped, and so it is
    /// after a key whose effect is not known. The strip comes back with the next settled read.
    ///
    /// `isSecondLook`: this is the pick's second read of the field, a rest after the first.
    /// With the text unknown to the keys (macOS had switched the listening tap off, or a
    /// click) and a strip the writer was shown, two reads a rest apart that both hold the
    /// strip's text are believed and the pick types. Waiting until the field has been quiet
    /// (0.4 s) was tried: a writer types the next word sooner than that, and their key ended
    /// the wait with no word typed. What such a read cannot rule out is a letter that went
    /// unheard and is not in the app's text yet, so this pick deletes its letters and types
    /// the whole word (`aKeyMayHaveGoneUnheard`): a letter nobody knew of is then left in
    /// front of the word, which the check after every edit finds and repairs. Typing only the
    /// rest would put the word's ending after that letter, with nothing to tell it by.
    @discardableResult
    private func refreshIfStale(isSecondLook: Bool = false) -> FieldCheck {
        guard let shown = showing else { return .current }
        if !shown.isStale {
            // A read confirmed this strip. If the latest read still shows its text, the pick
            // needs no other. If it does not, that read is not taken as the last word: it came
            // after the confirming one with no key between, and the usual reason is a read the
            // app answered in part (a busy chat app, the text before the caret back as empty).
            // The pick used to end there, "the field changed", with the word on screen and the
            // field exactly as the strip was drawn for. Reading again costs a few milliseconds
            // and only in that case.
            guard textToReplace(under: shown, fromKeys: false) == nil else { return .current }
            // A strip drawn after a pick has its own rule for a read that is behind
            // (`textToReplace`), and its text never came from a read. Anything else under it
            // is a missed pick, as it always was.
            guard !shown.followsPick else { return .current }
            if readLostTextTheKeysStillHold(under: shown) {
                CotabbyLogger.suggestion.debug("Pick: the last read lost text the keys still hold; typing from the keys")
                return .heldByKeys
            }
            CotabbyLogger.suggestion.debug("Pick: the last read does not show the strip's text; reading the field again")
        }
        focusModel.refreshNow()
        // `showing` is read again after the refresh: the read can hide the strip (another field)
        // or give its field a new number (`enterField`).
        guard let current = showing, let context = focusModel.snapshot.context,
              context.focusChangeSequence == current.focusChangeSequence else {
            CotabbyLogger.suggestion.debug("Pick: the strip is gone or the field is another one")
            return .changed
        }
        if !keys.holds(context.precedingText) {
            if keys.isEarlierState(context.precedingText) { return .behind }
            // The app changed something earlier in the line: curled a quote, made a dash of two
            // hyphens, corrected the word before. The whole text then never matched the keys,
            // on the second read no more than on the first, and the Tab typed nothing although
            // the word under the caret, which is all a pick touches, stood exactly as typed.
            guard holdsTheWordTheKeysLeft(context.precedingText, isSecondLook: isSecondLook) else {
                CotabbyLogger.suggestion.debug("Pick: the field holds text the keys did not leave (keys known: \(self.keys.text != nil))")
                return .changed
            }
            aKeyMayHaveGoneUnheard = keys.text == nil
            keys.settle(on: context.precedingText)
        }
        guard let prediction = predict(context.precedingText) else {
            CotabbyLogger.suggestion.debug("Pick: nothing to complete in the text the field holds")
            return .changed
        }
        show(
            Showing(prediction: prediction, caretRect: context.caretRect, focusChangeSequence: current.focusChangeSequence),
            for: context.precedingText
        )
        return .current
    }

    /// Whether the latest read is one the app answered in part, which shows less than the
    /// strip's text (nothing, or only its beginning), while the keys still hold all of it.
    ///
    /// The strip is one a read confirmed, so the field did show this text. The keys still hold
    /// it, so the writer has pressed nothing since that changes text: a letter or a Delete
    /// changes what the keys hold, and a click, an arrow or a shortcut makes it unknown. And the
    /// read says of itself that a text read went unanswered (`textIsWhole`). Reading again is
    /// no answer in the app where this happens: after a slow read the tracker rests
    /// (`FieldReadPacing`) and answers with the same snapshot, the second look comes a third of
    /// a second later, and a writer who has typed on by then has lost the pick. The keys are
    /// the better witness.
    ///
    /// A shorter read with every answer is not taken this way. It is what a caret moved back
    /// by something Cotabby did not see looks like, and a word typed there from the keys would
    /// land in the middle of the line.
    private func readLostTextTheKeysStillHold(under shown: Showing) -> Bool {
        guard let context = focusModel.snapshot.context, !context.isSecure, !context.textIsWhole,
              context.focusChangeSequence == shown.focusChangeSequence, keys.text == shownText else { return false }
        return shownText.hasPrefix(context.precedingText)
    }

    // MARK: - Commit

    /// True when `word` is a longer word that begins with the letters typed (case aside).
    /// Whether `letters` are the letters `earlier` with more typed after them (`rep` after `re`,
    /// `re` after nothing).
    /// Whether two texts end in the same word: the letters since the last white space, in any
    /// case and with a curled apostrophe read as a straight one, and the same kind of ending
    /// (both on a word, or both after a space).
    static func endInTheSameWord(_ one: String, _ other: String) -> Bool {
        func lastWord(_ text: String) -> String {
            let word = text.suffix(TextFromKeys.comparedTailLength).reversed().prefix { !$0.isWhitespace }
            return String(word.reversed()).lowercased()
                .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
        }
        return one.last?.isWhitespace == other.last?.isWhitespace && lastWord(one) == lastWord(other)
    }

    static func isFurtherIntoTheSameWord(_ letters: String, than earlier: String) -> Bool {
        letters.count > earlier.count && letters.lowercased().hasPrefix(earlier.lowercased())
    }

    /// What is left of `typed` to type after `letters`, or nil when `typed` does not begin with
    /// them as they stand (another case, a slip the strip looked past): then the letters have
    /// to go.
    static func rest(of typed: String, after letters: Substring) -> String? {
        guard typed.hasPrefix(letters), typed.count > letters.count else { return nil }
        return String(typed.dropFirst(letters.count))
    }

    static func completes(_ prefix: String, with word: String) -> Bool {
        !prefix.isEmpty && word.count > prefix.count && word.lowercased().hasPrefix(prefix.lowercased())
    }

    /// Types `word` over the letters typed so far. Nil when it was typed, otherwise
    /// why not. `fromKeys`: the field has not published the writer's last keys, and the text
    /// they left is taken from the keys themselves (see `commit(word:attempt:)`).
    private func commit(_ word: String, fromKeys: Bool) -> PickMiss? {
        guard let current = showing else { return .wordGone }
        let prefix = current.prediction.prefix
        guard let precedingText = textToReplace(under: current, fromKeys: fromKeys), precedingText.hasSuffix(prefix) else {
            logPickRefused(under: current, fromKeys: fromKeys)
            return .fieldChanged
        }
        guard !caretIsInsideAWord else { return .caretInsideWord }
        // In front of another word (`my wo|name`), the pick ends in a space that keeps the two
        // apart: `my word name`.
        let isInFrontOfAWord = trailingTextBeyondTheKeys.first.map(Self.isWordCharacter) ?? false
        wordTypedAtTheCaret = ""
        spaceTypedInFrontOfText = isInFrontOfAWord
        // With text already after the caret on its line, the pick types the word alone: that text
        // starts with the space or the mark that follows the word (`I want| to go` must not become
        // `I wanted  to go`).
        let addsSpace = caretEndsItsLine || isInFrontOfAWord
        let typed = addsSpace ? word + " " : word
        // The word picked is the letters already in the field, as typed (`need`, offered back by
        // the strip): only the space is missing. Deleting the word and typing it again would make
        // it flash out and back in for nothing, at twice the keys.
        let isAlreadyTyped = !prefix.isEmpty && addsSpace && String(precedingText.suffix(prefix.count)) == word
        let inserted: Bool
        // For the training record: a pick that sent no Backspace cannot leave a letter behind,
        // and counted together with the picks that can, it hid how often those do.
        var onlyAdded = true
        let retypesItsLetters = aKeyMayHaveGoneUnheard && !prefix.isEmpty
        aKeyMayHaveGoneUnheard = false
        if prefix.isEmpty || (isAlreadyTyped && !retypesItsLetters) {
            inserted = inserter.insert(isAlreadyTyped ? " " : typed)
        } else if !retypesItsLetters, let rest = Self.rest(of: typed, after: precedingText.suffix(prefix.count)) {
            // The letters in the field are the word's own first letters, exactly as the word
            // has them, which is nine picks in ten: only the rest is typed. Deleting them to
            // type them again cost two keys for every letter already there, made the word
            // flash out and back, and was the one place a pick sent Backspaces, which a web
            // editor now and then loses (`wwhich`).
            inserted = inserter.insert(rest)
        } else {
            // Backspace keys, counted on the letters as the field holds them (`BackspaceKeyCount`):
            // for letters with a decomposed accent the number depends on the host, and then
            // nothing is typed. Asked only where letters are deleted: before, a word typed in
            // full with such an accent could not even be given its space.
            guard let backspaces = BackspaceKeyCount.deleting(precedingText.suffix(prefix.count)) else { return .uncountable }
            inserted = inserter.replace(deletingUTF16Count: backspaces, with: typed)
            onlyAdded = false
        }
        guard inserted else {
            return SyntheticEventPoster.secondsUntilSettled > 0 ? .editInFlight : .notTyped
        }
        let slot = current.prediction.words.firstIndex(of: word)
        onStripUse?(stripUse.picked(slot: slot, word: word, shown: current.prediction.words, textBefore: precedingText))
        // Predict the following word from the text the field is about to hold, so the next pick is
        // available before the host has even published this one.
        let stem = String(precedingText.dropLast(prefix.count))
        let expected = stem + typed
        let pick = PickLeftover.Pick(stem: stem, prefix: String(precedingText.suffix(prefix.count)), typed: typed)
        keys.jump(to: expected, through: pick.statesOnTheWay)
        watch(pick, what: (fromKeys ? "pickFromKeys" : "pick") + (onlyAdded ? "Added" : ""))
        // Only a pick that typed a space leaves one for the next key to fight with, and only then
        // does a next word start at the caret.
        pickedText = addsSpace ? expected : nil
        if addsSpace, let next = predict(expected) {
            var following = Showing(prediction: next, caretRect: current.caretRect, focusChangeSequence: current.focusChangeSequence)
            following.followsPick = true
            show(following, for: expected)
        } else {
            hide(because: addsSpace ? "nothing to predict after the pick" : "the pick joined text that was already there")
        }
        focusModel.invalidateTransientCaretCaches()
        onCommitted?()
        return nil
    }

    /// The text before the caret that a pick may delete from and type after, or nil when the field
    /// is not known to hold what the strip was drawn for. A pick types blind (backspaces, then the
    /// word), so the letters it deletes must be the ones the strip showed a completion for.
    ///
    /// Normally that means the field reads back as `shownText`. If it does not, the caret was put
    /// elsewhere, the host changed the text, or another field has focus, and there is no pick.
    ///
    /// The one exception is a pick right after a pick (Tab, Tab). The strip is then already ahead
    /// of the host: it was predicted for the text the first pick leaves, which the host reports
    /// some time later. A field that still reads as an earlier part of that text is only behind
    /// Cotabby's own keys, and the next word is planned from `shownText`. That is safe because such
    /// a strip follows a space: nothing is deleted, the word is typed after keys already on their
    /// way. Planning from the lagging read instead would lose the first pick from the text the
    /// next strip and the punctuation fix are worked out from.
    ///
    /// "An earlier part of that text" was asked of the letters alone, and a first pick that
    /// changed its letters (`GE` to `Get`, a slip the strip looked past) leaves a field that
    /// reads as no part of the new text until the app has published it. The second Tab then
    /// typed nothing. The keys know every text the first pick passes through, the one before
    /// it included, and a read of any of them is the app on its way.
    private func textToReplace(under current: Showing, fromKeys: Bool) -> String? {
        guard let context = focusModel.snapshot.context, !context.isSecure,
              context.focusChangeSequence == current.focusChangeSequence else { return nil }
        // The app is behind the writer's keys, and the strip is the one for what they left.
        if fromKeys { return keys.text == shownText ? shownText : nil }
        if TextFromKeys.isSameText(context.precedingText, shownText) { return context.precedingText }
        let isOnItsWay = shownText.hasPrefix(context.precedingText) || keys.isEarlierState(context.precedingText)
        let isBehindOwnPick = current.followsPick && current.prediction.prefix.isEmpty && isOnItsWay
        return isBehindOwnPick ? shownText : nil
    }

    /// Why a pick found the field not to be the one its strip was drawn for, in counts and
    /// yes-or-no answers only (never the text): a week of "Tab did nothing" could not be told
    /// apart from the log, a read behind the keys from a field that had really changed.
    private func logPickRefused(under current: Showing, fromKeys: Bool) {
        let context = focusModel.snapshot.context
        let read = context?.precedingText ?? ""
        let facts = [
            "fromKeys \(fromKeys)", "stale \(current.isStale)", "followsPick \(current.followsPick)",
            "field \(context != nil)", "sameField \(context?.focusChangeSequence == current.focusChangeSequence)",
            "read \(read.count)", "shown \(shownText.count)", "keys \(keys.text?.count ?? -1)",
            "readStartsShown \(shownText.hasPrefix(read))", "shownStartsRead \(read.hasPrefix(shownText))",
            "keysAreShown \(keys.text == shownText)", "prefix \(current.prediction.prefix.count)",
            "sameButForCase \(read.lowercased() == shownText.lowercased())"
        ]
        CotabbyLogger.suggestion.debug("Pick refused: \(facts.joined(separator: ", "))")
    }

    /// A letter or digit right after the caret: the writer is editing inside a word. The strip
    /// only knows the letters before the caret, so a pick here would complete the left half and
    /// leave the rest standing (`Please wr|old` → `Please wrong old`). An apostrophe counts when
    /// a letter follows it (`don|'t`), not as a closing quote.
    ///
    /// Except a new word typed straight in front of another (`my wo|name is here`): the writer
    /// put the caret before `name` and is adding a word there, and the space comes after.
    /// The strip and Tab are wanted there like anywhere else, and the pick types its space.
    private var caretIsInsideAWord: Bool { isCaretInsideAWord(givenTextNow: nil) }

    /// Every letter of the word before the caret was typed here, in a row, since the caret
    /// last moved by other means. A click into `wr|old` and an `o` typed there is an edit inside
    /// a word: `wro` was not all typed. A read that has not caught up with the keys shows fewer
    /// letters than were typed, so it is enough that the typed letters start with them.
    ///
    /// `withKeyBeingHeard`: the text ends with the letter of a key that is being heard right now
    /// and is not yet counted in `wordTypedAtTheCaret`.
    private func isNewWordInFrontOfTheNext(before precedingText: String, withKeyBeingHeard: Bool) -> Bool {
        var letters = String(precedingText.reversed().prefix(while: Self.isWordCharacter).reversed())
        guard !letters.isEmpty else { return false }
        if withKeyBeingHeard { letters.removeLast() }
        return wordTypedAtTheCaret.hasPrefix(letters) && (withKeyBeingHeard || !wordTypedAtTheCaret.isEmpty)
    }

    /// `textNow`: the text with a key that is being heard right now, for the read that already
    /// shows that key's letter after a caret from before it (`isCaretBehindItsText`).
    private func isCaretInsideAWord(givenTextNow textNow: String?) -> Bool {
        let trailing = trailingText(beyondKeysThatLeft: textNow)
        guard let next = trailing.first else { return false }
        // A read from before the new word's first letter ends in the space in front of it and says
        // nothing about a new word. Judged by it, a pick made in an app that is a key late was
        // refused as one inside `name`. The keys know the letter.
        let read = focusModel.snapshot.context?.precedingText
        if let before = textNow ?? read.flatMap(textTheKeysLeft) ?? read,
           isNewWordInFrontOfTheNext(before: before, withKeyBeingHeard: textNow != nil) {
            return false
        }
        // The keys' text, not the read: after a pick the read can still show the letters before it.
        if spaceTypedInFrontOfText, (textNow ?? keys.text)?.last == " " { return false }
        if next.isLetter || next.isNumber { return true }
        return (next == "'" || next == "’") && trailing.dropFirst().first?.isLetter == true
    }

    /// The marks that belong against the word before them. A closing bracket is one: a word
    /// picked inside parentheses used to be closed as `(the word )`.
    ///
    /// The curly closing quote is one too. The straight quote is not: it also opens a quotation,
    /// and after `say hello ` it must stay behind the space.
    static let closingPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "”"]

    /// Another panel (the spelling bar) typed a word over the one in the field. When it typed
    /// the word's space too, the next key is treated like one after a strip pick.
    func notePickTyped(expectedText: String, addedSpace: Bool, edit: PickLeftover.Pick? = nil) {
        guard !expectedText.isEmpty else { return }
        // The strip for the next word is timed from this pick. Timed from the last key heard here, the
        // record gave it the second or two the writer had spent choosing on the bar.
        lastKeyUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
        if addedSpace { pickedText = expectedText }
        // That panel took the key that picked, so `observe` never saw it; the field has moved on
        // from the last settled read all the same.
        guard let edit, edit.expected == expectedText else {
            keys.jump(to: expectedText)
            return
        }
        keys.jump(to: edit.expected, through: edit.statesOnTheWay)
        watch(edit, what: "bar")
    }

    /// The text the writer's keys left, for another panel's pick whose read of the field is
    /// behind them (`isBehindTheKeys`). Nil when the keys do not tell the text, or when the read
    /// is not one they passed through: then nobody can say what the field holds. Changes nothing.
    func textTheKeysLeft(behind read: String) -> String? {
        guard let text = keys.text, keys.isEarlierState(read) else { return nil }
        return text
    }

    /// A closing mark on its way against a picked word (`movePickSpace`).
    private struct MarkMove {
        let mark: Character
        /// The text the field should end in before the move, and the same text before an
        /// earlier mark was moved, if this is the second mark in a row.
        let expected: String
        let earlier: String?
        let edit: EditToCheck?
        /// The field and the count of clicks at the key. The move runs a moment later, and a
        /// click into another field in between would be taken for the field the mark was typed in.
        let field: FocusedInputSnapshot?
        let pointerDowns: Int
        /// The keys heard up to the mark (`keysPastThePick`). A Backspace pressed before the mark is typed
        /// reaches the app first and takes the pick's space; the text then reads as the pick
        /// still on its way, and the move deleted the word's last letter in place of the space.
        let keysSeen: UInt64
        let spacesTaken: UInt64
        let marksTaken: UInt64

        var afterMove: String { String(expected.dropLast()) + String(mark) + " " }
    }

    /// Claims the very next key after a pick when it would fight the space the pick added: a closing
    /// mark moves in front of it (see `movePickSpace`), and a Space is swallowed, since the habit of
    /// pressing Space after a word would otherwise leave two.
    ///
    /// A moved mark leaves the field ending in a space again, so the text with the mark becomes
    /// the picked text and the key after it is treated the same way: a Space is swallowed, and a
    /// second mark (`).`, `?!`) is moved too. It used to go to the app and land behind the space,
    /// `(see above) .`.
    private func claimPunctuationAfterPick(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        let earlier = textBeforeLastMark
        let picked = pickedText
        pickedText = nil
        guard let picked, !isComposingIME(),
              DispatchTime.now().uptimeNanoseconds &- pickedAtUptime < longestPickFollowNanoseconds else { return false }
        // With Shift too: a writer who presses Shift early for the next word's capital gets a
        // plain space from Shift+Space, and it went to the app as a second one (`to  I`).
        if event.keyCode == KeyCode.space, modifiers.isEmpty || modifiers == .shift {
            spacesTakenAfterPicks &+= 1
            return claim(event) {}
        }
        guard picked.hasSuffix(" ") else { return false }
        guard modifiers.isEmpty || modifiers == .shift, event.characters.count == 1,
              let mark = event.characters.first, Self.closingPunctuation.contains(mark) else { return false }
        // The mark is typed by `movePickSpace`, a moment from now and in one of two ways, so what
        // the field holds is not known until it is read again; the strip on screen was predicted
        // for the text before the mark.
        showing?.isStale = true
        // The pick's check goes with the mark: the field is about to end in the word, the mark
        // and a space, and `movePickSpace` has that checked instead.
        let edit = editToCheck.flatMap { $0.pick.expected == picked ? $0 : nil }
        if edit != nil { editToCheck = nil }
        keys.settle(on: nil)
        marksTakenAfterPicks &+= 1
        let move = MarkMove(mark: mark, expected: picked, earlier: earlier, edit: edit,
                            field: focusModel.snapshot.context, pointerDowns: pointerDowns, keysSeen: keysPastThePick,
                            spacesTaken: spacesTakenAfterPicks, marksTaken: marksTakenAfterPicks)
        pickedText = move.afterMove
        textBeforeLastMark = picked
        return claim(event) { self.movePickSpace(move) }
    }

    /// Punctuation typed right after a pick belongs against the word, not after the space the pick
    /// added: `necessary .` becomes `necessary. `, as on a phone keyboard. Waits for the pick's own
    /// keys to land, and moves the space if the field ends as the pick left it or has not caught
    /// up with the pick yet; otherwise the mark is typed as is.
    ///
    /// "Has not caught up" matters in the apps that publish a key 30 to 400 ms late, and after a
    /// slow read, when the tracker rests and `refreshNow` hands back the text from before the
    /// pick. The read then lacks the space, and the mark used to be typed after it, every time:
    /// `necessary .`, the very thing this exists to prevent. The mark is the first key since the
    /// pick (`pickedText` is cleared by any key), and the Backspace that takes the space queues
    /// behind the pick's own keys, so a read that shows a state the pick passed through says
    /// "not yet", not "something else is there".
    ///
    /// A second mark waits for the first one's move to go out (`waits`): fired together, it
    /// read the field before the first mark was in it and was typed behind the space.
    private func movePickSpace(_ move: MarkMove, waits: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + SyntheticEventPoster.secondsUntilSettled + 0.01) { [weak self] in
            guard let self else { return }
            if SyntheticEventPoster.secondsUntilSettled > 0, waits < 2 {
                self.movePickSpace(move, waits: waits + 1)
                return
            }
            let (mark, edit) = (move.mark, move.edit)
            self.focusModel.refreshNow()
            // The writer clicked into another field while the mark waited for the pick to land.
            // Typed now, it would go into that field, which never asked for it. The same field
            // under a new number is not another field: a message box that grows a line when the
            // picked word wraps gets one (see `enterField`), and the mark, already taken from
            // the app, was then typed nowhere.
            //
            // A click since the key counts as another field as well. The read just asked for
            // may not have been made (the tracker rests after a slow read and hands back the
            // snapshot it has), and then both snapshots are the old field's while the keys
            // would go wherever the click put the caret.
            guard self.pointerDowns == move.pointerDowns,
                  Self.isSameField(self.focusModel.snapshot.context, move.field) else {
                if let edit { self.finishCheck(of: edit, as: "unverified") }
                if self.pickedText == move.afterMove { self.pickedText = nil }
                self.onCommitted?()
                return
            }
            let text = self.focusModel.snapshot.context?.precedingText ?? ""
            let keysNow = self.keysPastThePick
            // A chat app tells its text and its caret one after the other, and the caret can be from
            // before the pick's space while the space is there: then it stands right behind the caret.
            let isCaretBeforeTheSpace = keysNow == move.keysSeen && !text.hasSuffix(" ")
                && self.focusModel.snapshot.context?.trailingText.first == " "
            let toTheSpace = isCaretBeforeTheSpace ? text + " " : text
            let end = String(toTheSpace.suffix(min(toTheSpace.count, 24)))
            let endsAsPicked = toTheSpace.hasSuffix(" ")
                && (move.expected.hasSuffix(end) || move.earlier?.hasSuffix(end) == true)
            let isBehindThePick = keysNow == move.keysSeen && (edit.map { Self.isOnTheWay(text, to: $0.pick) } ?? false)
            // The writer's next letters may have gone to the app while the mark waited. They stand
            // between the pick's space and here: they are taken out with it and typed again, or the
            // one Backspace would take the last of them (`isn't w` became `isn't” `).
            let since = keysNow == move.keysSeen ? "" : self.keys.typedIntoTheUnknown ?? ""
            let isOnlyTyping = keysNow == move.keysSeen
                || !since.isEmpty && since.utf16.count == since.unicodeScalars.count
                && UInt64(since.count) == keysNow &- move.keysSeen
            let moved = isOnlyTyping && (endsAsPicked || isBehindThePick || !since.isEmpty)
                && self.inserter.replace(deletingUTF16Count: 1 + since.count, with: String(mark) + " " + since)
            if !moved {
                // With the Space that followed it, if that was kept from the app for the one a move types.
                let isSpaceOwed = self.spacesTakenAfterPicks != move.spacesTaken && self.marksTakenAfterPicks == move.marksTaken
                _ = self.inserter.insert(String(mark) + (isSpaceOwed ? " " : ""))
                // No space was typed after the mark, so a Space pressed next is the writer's.
                if self.pickedText == move.afterMove { self.pickedText = nil }
            }
            if let edit {
                self.recheck(edit, typedWith: mark, spaceMoved: moved)
            }
            self.focusModel.invalidateTransientCaretCaches()
            self.onCommitted?()
        }
    }

    /// A field that could not be read at the key (`before` is nil: one poll found no focused
    /// element, which happens between two good reads) is not known to be another one, and the
    /// mark, already taken from the app, is typed. Read as "another field", it was typed nowhere.
    private static func isSameField(_ now: FocusedInputSnapshot?, _ before: FocusedInputSnapshot?) -> Bool {
        guard let before else { return true }
        guard let now else { return false }
        if now.focusChangeSequence == before.focusChangeSequence { return true }
        return now.processIdentifier == before.processIdentifier && now.elementIdentifier == before.elementIdentifier
    }

    /// True when `read` is the field before `pick` or part-way through it.
    private static func isOnTheWay(_ read: String, to pick: PickLeftover.Pick) -> Bool {
        guard !read.isEmpty else { return false }
        return ([pick.stem + pick.prefix] + pick.statesOnTheWay).contains { TextFromKeys.isSameText($0, read) }
    }

    /// After a closing mark was moved against a picked word, the field is to end in the word,
    /// the mark and a space; the pick's check carries on for that text, so a pick that lost a
    /// Backspace is still found and put right (`tthe. `). When the mark was typed as is, the
    /// field was not what the pick left and nothing more can be said about it.
    private func recheck(_ edit: EditToCheck, typedWith mark: Character, spaceMoved: Bool) {
        guard spaceMoved else {
            finishCheck(of: edit, as: "unverified")
            return
        }
        let pick = edit.pick
        let typed = String(pick.typed.dropLast()) + String(mark) + " "
        let withMark = PickLeftover.Pick(stem: pick.stem, prefix: pick.prefix, typed: typed)
        let passed = [pick.stem + pick.prefix] + pick.statesOnTheWay + [pick.expected] + withMark.statesOnTheWay
        keys.jump(to: withMark.expected, through: passed)
        editToCheck = EditToCheck(pick: withMark, what: edit.what, typedAt: DispatchTime.now().uptimeNanoseconds)
    }

    // MARK: - Learning

    /// When the text ends with a finished sentence, feeds it to the personal model once, after
    /// `learnDelay` and only if the field still holds it as written: the sentence pass fixes a
    /// finished sentence moments later (`the the` → `the`), and learning before that would teach
    /// the mistake. A fixed sentence arrives here again as a new sentence and is learned instead.
    /// Sentences with words the dictionary does not know are skipped by the learner's caller.
    private func learnFinishedSentence(in text: String) {
        guard text.last?.isWhitespace == true, !isTextMostlyPasted else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let terminator = trimmed.last, ".!?".contains(terminator) else { return }
        // Every closing mark goes, not one: `No way!!!` left `No way!!` as the body, whose own
        // last mark then read as the end of the sentence before, and nothing was learned.
        let body = trimmed.dropLast(trimmed.reversed().prefix { ".!?".contains($0) }.count)
        let start = Self.sentenceStart(in: body)
        let sentence = body[start...].trimmingCharacters(in: .whitespaces)
        guard !sentence.isEmpty, sentence != lastLearnedSentence else { return }
        lastLearnedSentence = sentence
        // The sentence as the sentence pass sees it (punctuation kept, abbreviation-aware), so a
        // listener can match it against that pass's fixes. Nil for text the pass leaves alone.
        let finished = FinishedSentenceExtractor.extract(from: text)?.sentence
        settleAfterDelay(sentence, finished: finished, textBefore: text)
    }

    /// Learns `sentence` once `learnDelay` has passed, if it is still in the field as written or
    /// was sent in the meantime. Sending clears the field, which is not the writer taking the
    /// sentence back; without that exception a line sent within the delay was never learned.
    ///
    /// Learning proofreads the whole sentence word by word, which on a long sentence costs more
    /// than a keystroke can spare; it runs in a gap in the typing, as a sent line's does.
    private func settleAfterDelay(
        _ sentence: String, finished: String?, textBefore: String,
        after delay: TimeInterval? = nil, triesLeft: Int = WordPredictionController.mostWaitsForTheKeysToRest
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? learnDelay)) { [weak self] in
            guard let self else { return }
            let isStillThere = self.focusModel.snapshot.context?.precedingText.contains(sentence) == true
            guard isStillThere || self.sentSentence == sentence else { return }
            if self.learnDelay > 0, triesLeft > 0, self.isTypingRightNow {
                self.settleAfterDelay(
                    sentence, finished: finished, textBefore: textBefore,
                    after: min(self.learnDelay, Self.sentLineLearnDelay), triesLeft: triesLeft - 1
                )
                return
            }
            self.learn(sentence)
            if let finished { self.onSentenceSettled?(finished, textBefore) }
        }
    }

    /// Return ends the line being written. A chat line usually has no period, so it would never
    /// count as finished; it is learned at once because the field is often cleared on send. A line
    /// that does end in a period waits out `learnDelay` like any finished sentence (in an editor
    /// Return only starts a new line, and the sentence pass may still fix it), but is remembered as
    /// sent so that the field being cleared does not lose it.
    ///
    /// The line is `lastNotedText`, a read that can be a few keys old: most messages end with a
    /// word followed at once by Return, and a host that publishes late (Slack, Chrome) has not
    /// reported those last letters yet. It is learned all the same. Sent chat lines are the main
    /// thing the strip learns from, and the learner vouches for each word on its own
    /// (`PersonalPhraseModel.Vouching`), so a last word cut short (`jo` for `job`) is not counted
    /// while the rest of the line is. A line typed in another field is never learned here:
    /// `enterField` empties `lastNotedText` when focus moves.
    private func learnSentLine() {
        // The text as the keys left it when there is one: it has the last letters, which a host
        // that publishes late has not reported when Return follows the word at once. Read from the
        // field alone, one line in ten was saved with its last word cut short.
        guard !isTextMostlyPasted else { return }
        let text = keys.text ?? lastNotedText
        let line = (text.split(whereSeparator: \.isNewline).last.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespaces)
        let closingMarks = line.reversed().prefix { ".!?".contains($0) }.count
        let body = line.dropLast(closingMarks)
        let start = Self.sentenceStart(in: body)
        let sentence = body[start...].trimmingCharacters(in: .whitespaces)
        guard sentence.split(separator: " ").count >= 3 else { return }
        if closingMarks > 0 { sentSentence = sentence }
        guard sentence != lastLearnedSentence else { return }
        lastLearnedSentence = sentence
        guard closingMarks > 0 else {
            learnOnceTheKeysRest(sentence, textBefore: text, triesLeft: Self.mostWaitsForTheKeysToRest)
            return
        }
        let asWritten = line[start...].trimmingCharacters(in: .whitespaces)
        settleAfterDelay(
            sentence, finished: FinishedSentenceExtractor.extract(from: text + " ")?.sentence ?? asWritten, textBefore: text
        )
    }

    /// Learns a line that was sent, a moment later and not while keys are still coming.
    ///
    /// It was learned inside the handling of Return itself. Learning spell-checks each word of
    /// the line and runs the local proofreader over it: tens of milliseconds for a line with
    /// a few slips, during which Return had not reached the app, and the first keys of the
    /// next message queued behind it. Nothing needs the line that soon. The delay is the
    /// shorter of `learnDelay` and a quarter of a second, and is put off while the writer is
    /// typing, eight times at most.
    private func learnOnceTheKeysRest(_ sentence: String, textBefore: String, triesLeft: Int) {
        let wait = min(learnDelay, Self.sentLineLearnDelay)
        guard wait > 0 else {
            learn(sentence)
            onSentenceSettled?(sentence, textBefore)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            if triesLeft > 0, self.isTypingRightNow {
                self.learnOnceTheKeysRest(sentence, textBefore: textBefore, triesLeft: triesLeft - 1)
                return
            }
            self.learn(sentence)
            self.onSentenceSettled?(sentence, textBefore)
        }
    }

    private var isTypingRightNow: Bool {
        guard let lastKey = lastKeyUptimeForLag else { return false }
        return DispatchTime.now().uptimeNanoseconds &- lastKey < Self.keysAtRestNanoseconds
    }

    private static let sentLineLearnDelay: TimeInterval = 0.25
    /// Ten seconds of typing without a gap. Eight tries ran out about once in ten lines at
    /// five keys a second, and the line was then learned in the middle of the next one.
    private static let mostWaitsForTheKeysToRest = 40
    private static let keysAtRestNanoseconds: UInt64 = 150_000_000

    /// Where the last sentence of `body` begins. The strip's own rule: a mark ends a sentence
    /// only when white space follows it, so the dot in a file name, a version or a web address
    /// ends nothing (read as an end it made the saved "sentence" begin in the middle of
    /// `report.txt`), and neither does the dot of `e.g.` or `Dr.`, at which the learner used to
    /// cut a sentence and learn its tail as a sentence opener.
    private static func sentenceStart(in body: Substring) -> Substring.Index {
        NextWordPredictor.sentenceStart(of: body, dotNeedsASpace: true)
    }

    /// Where Tab already means something the writer relies on, the strip leaves it alone and every
    /// word takes Option+number: single-line fields (Tab moves to the next field) and code editors
    /// (Tab indents).
    ///
    /// Cotabby's own boxes (the feedback note's text, the settings preview) are the exception: the
    /// focus tracker lets the strip into them only, and Tab there would move to a button the writer
    /// does not want while typing. The note's box is a SwiftUI `TextField`, which reports itself as
    /// one line however many it shows, so without this its strip had no Tab.
    private var tabTakesWord: Bool {
        guard let context = focusModel.snapshot.context else { return true }
        if context.bundleIdentifier == Bundle.main.bundleIdentifier { return true }
        return !Self.isSingleLine(role: context.role, subrole: context.subrole)
            && AppSurfaceClassifier.classify(bundleIdentifier: context.bundleIdentifier) != .codeEditor
    }

    static func isSingleLine(role: String, subrole: String?) -> Bool {
        ["AXTextField", "AXSearchField", "AXComboBox"].contains(role) || subrole == "AXSearchField"
    }

    // MARK: - Presentation

    private func show(_ next: Showing, for text: String) {
        var next = next
        if let frozen = frozenCaret.milliseconds(at: DispatchTime.now().uptimeNanoseconds, with: text) {
            stripUse.note(fieldFrozenFor: frozen)
        }
        if next.isStale, let place = frozenCaret.caretRect(for: text, at: DispatchTime.now().uptimeNanoseconds) {
            next.caretRect = place
        }
        // A strip still held back for the model's answer was for an earlier text. Drawn when its
        // wait ran out, it replaced the strip for the next word after a pick with the completions
        // of the word just picked, and a Tab on those typed nothing.
        awaitTimeout?.cancel()
        awaitTimeout = nil
        awaited = nil
        let wasCapturing = isCapturing
        shownText = text
        if let use = stripUse.shown(next.prediction.words, for: text) { onStripUse?(use) }
        noteWordFinishedWithoutStrip()
        // A reason from before this strip says nothing about the next word that goes without one.
        lastHideReason = nil
        if next.prediction.words != showing?.prediction.words {
            arrowedSlot = nil
            wordsShownAtUptime = DispatchTime.now().uptimeNanoseconds
            wordsBeforeALateAnswer = nil
        }
        showing = next
        redraw()
        // Only a strip that came from a read. One drawn ahead is for the text its key leaves,
        // and the keys are told of that key after this: every Backspace was "one past" here,
        // twenty lines in one on-screen run and none of them the thing looked for.
        if !next.isStale, let typed = keys.text, typed.utf16.count > text.utf16.count, typed.hasPrefix(text) {
            // See `logReadThatSteppedBack`: the other way a finished word's strip can come back.
            CotabbyLogger.suggestion.debug("Strip drawn for a text the keys are past: by \(typed.count - text.count)")
        }
        // For the on-screen suite, whose key checks need the words that are on the strip: since the
        // strip learns the writer, a tool without that history no longer predicts them. Trace
        // level, so the line is only built under `-cotabby-debug`.
        CotabbyLogger.suggestion.trace("Word strip words: \(next.prediction.words.joined(separator: " · "))")
        if let keyTime = lastKeyUptimeNanoseconds {
            lastKeyUptimeNanoseconds = nil
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - keyTime) / 1_000_000
            CotabbyLogger.suggestion.debug("Word strip shown \(String(format: "%.1f", elapsed)) ms after the key")
            stripUse.note(stripShownAfter: Int(elapsed))
        }
        if !wasCapturing {
            onCaptureStateChanged?()
        }
    }

    /// How much text stood behind the caret at the last read, without the line breaks that end the field.
    private var lengthBehindTheCaretAtTheLastRead: Int?

    /// With the text unknown (a click, an arrow, another field) and a burst typed since, two
    /// reads that grow by the keys of that burst tell what the text is
    /// (`TextFromKeys.catchUp`). The next key then has its strip, and a word finished in the
    /// burst its spelling check, in an app that never catches up between two keys.
    ///
    /// The caret of that read is the nearest one known: the caret from before the click is
    /// somewhere else.
    private func catchUpWithTheKeys(on context: FocusedInputSnapshot?) {
        finishEditCheckIfTooOld()
        finishEditCheckTheKeysCannotTell()
        guard let context, context.focusChangeSequence == field?.sequence, context.selection.length == 0,
              editToCheck == nil else { return }
        let behind = context.trailingText.utf16.count - context.trailingText.reversed().prefix(while: \.isNewline).count
        // Typing leaves the text behind the caret as long as it was. A caret that moves on makes it shorter.
        let hasOnlyMoved = lengthBehindTheCaretAtTheLastRead.map { behind < $0 } ?? false
        lengthBehindTheCaretAtTheLastRead = behind
        // Asked only until a read has shown what Return did: later the start of the text cannot go missing.
        if textBeforeUnconfirmedReturn != nil || keys.text == nil, keys.loseTheStart(shownIn: context.precedingText) {
            lastCaretRect = context.caretRect
        } else if keys.catchUp(
            with: context.precedingText, isAtTheEnd: isFromBeforeTheMoveIfOld(context), hasOnlyMoved: hasOnlyMoved
        ) {
            lastCaretRect = context.caretRect
            drawTheStripForTheTextFound()
        } else if textBeforeUnconfirmedReturn == nil, !isComposingIME() {
            if keys.followTheApp(shownBy: context.precedingText) {
                lastCaretRect = context.caretRect
            } else {
                keys.doubt(with: context.precedingText)
            }
        }
    }

    /// The strip for a text that was unknown while its keys were typed. No key drew one, and it used to wait for the
    /// next key or for a read with every letter. A writer who pauses to look at the strip gives no next key, and
    /// an app whose last read has the caret a letter back never gives that read: no strip came at all.
    private func drawTheStripForTheTextFound() {
        guard showing == nil, awaited == nil, isWithinTheLongestLag, !isKeyHeldDown, !isSpellingPending(),
              let text = keys.text else { return }
        showNextWord(afterFix: text)
    }

    /// The read that shows what Return did, where it added a line (`TextFromKeys.placeNewLine`).
    /// Done as the read arrives, before anyone asks whether that read is behind the keys.
    private func placeTheNewLine(on context: FocusedInputSnapshot?) {
        guard let line = textBeforeUnconfirmedReturn, let context, context.focusChangeSequence == field?.sequence,
              context.selection.length == 0,
              keys.placeNewLine(in: context.precedingText, below: line) else { return }
        // The line above reads exactly as the keys left it, an edit on it included. Its check waited
        // for such a read and kept this one from being used.
        if let edit = editToCheck { finishCheck(of: edit, as: "landed") }
        // Return added a line here, it did not send one (see `noteTypedText`).
        textBeforeUnconfirmedReturn = nil
        caretRectInTheEmptyField = nil
        lastCaretRect = context.caretRect
    }

    /// After Return in a field never seen empty, the place of the caret is not known
    /// (`lastCaretRect`), and a strip cannot be drawn from the keys without one. It used to be
    /// learned only from a read that had caught up with the keys. A chat app that is always a key
    /// or two late never gives one while the writer types, so the whole next message was written
    /// with no strip. A read that is late but already of the new line has the caret a letter or
    /// two from where it is, which is what a strip drawn from a key goes by anyway.
    private func findTheCaretAfterReturn(in context: FocusedInputSnapshot?) {
        guard lastCaretRect == nil, let typed = keys.text, let context, context.focusChangeSequence == field?.sequence,
              context.textIsWhole, context.selection.length == 0, typed.hasPrefix(context.precedingText) else { return }
        if context.precedingText.isEmpty {
            caretRectInTheEmptyField = context.caretRect
        } else if let sent = textBeforeUnconfirmedReturn, sent.hasPrefix(context.precedingText) {
            // The next message can start like the one just sent: this may still be that one.
            return
        }
        lastCaretRect = context.caretRect
    }

    private func handleFocusSnapshot(_ snapshot: FocusSnapshot) {
        // Before anything that depends on a strip being up: Escape, a held-back strip and the
        // noted line outlive the strip, and must still end with their field. A secure field counts
        // as no field. The snapshot handed in is used, not `focusModel.snapshot`: a `@Published`
        // property tells its subscribers before it changes.
        let readable = snapshot.context.flatMap { $0.isSecure ? nil : $0 }
        enterField(sequence: readable?.focusChangeSequence, element: readable?.elementIdentifier)
        if let readable { noteCaret(in: readable) }
        confirmTheEditShown(by: readable)
        settleKeys(onQuietRead: readable)
        catchUpWithTheKeys(on: readable)
        placeTheNewLine(on: readable)
        findTheCaretAfterReturn(in: readable)
        guard let current = showing else { return }
        guard let context = readable, context.focusChangeSequence == current.focusChangeSequence else {
            isSuppressed = false
            hide(because: "focus moved")
            return
        }
        guard context.caretRect != current.caretRect else { return }
        // A read that still shows the line Return sent has that line's caret, at its end.
        // The strip for the first letter of the next line stands at the caret of the empty
        // field, and was pulled back there.
        if let sent = textBeforeUnconfirmedReturn, !context.precedingText.isEmpty, sent.hasPrefix(context.precedingText) { return }
        showing?.caretRect = context.caretRect
        redraw()
    }
}

extension WordPredictionController {
    /// The bundled list of words with many recorded misspellings (`commonly_misspelled_en.txt`).
    static func commonlyMisspelledWords(in bundle: Bundle = .main) -> Set<String> {
        guard let url = bundle.url(forResource: "commonly_misspelled_en", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(contents.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init))
    }

    /// The words of `prediction_words_en.txt`: everyday words the spelling dictionary and the
    /// n-gram table lack, which the language model can still offer.
    static func supplementWords(in bundle: Bundle = .main) -> Set<String> {
        let urls = [bundle.url(forResource: "prediction_words_en", withExtension: "txt"), TechnicalVocabulary.stripListURL(in: bundle)]
        return Set(WordLanguageModelCore.entries(in: urls.compactMap { $0 }).map(\.word))
    }

    /// The usual capitals of the bundled software terms (`github` → `GitHub`), empty when that
    /// vocabulary is off.
    static func technicalCapitals(in bundle: Bundle = .main) -> [String: String] {
        guard let url = TechnicalVocabulary.stripListURL(in: bundle),
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return TechnicalVocabulary.capitals(inStripList: contents)
    }

    static let enabledDefaultsKey = "cotabbyWordPredictionsEnabled"

    /// On unless the writer turned it off in Settings → Writing.
    static var isEnabledInDefaults: Bool {
        UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool ?? true
    }

    /// The production predictor: the bundled n-gram table, dictionary completions from the SymSpell
    /// index the spelling engine already loaded, and the writer's learned phrases. Returns a closure
    /// that predicts nothing if the model file is missing, so a broken bundle only loses the strip.
    static func makePredictor(
        model: NextWordModel?,
        symSpellCorrector: SymSpellCorrector,
        phrases: PersonalPhraseModel,
        vocabulary: PersonalVocabulary? = nil,
        languageModel: WordLanguageModelService? = nil,
        americanSpellings: AmericanSpellings? = nil,
        myWords: MyWords? = nil,
        recentWords: RecentWords? = nil
    ) -> (String) -> NextWordPrediction? {
        guard let sources = makeSources(
            model: model, symSpellCorrector: symSpellCorrector, phrases: phrases, vocabulary: vocabulary,
            languageModel: languageModel, americanSpellings: americanSpellings, myWords: myWords, recentWords: recentWords
        ) else { return { _ in nil } }
        return { NextWordPredictor.predict(textBefore: $0, sources: sources) }
    }

    /// Everything the strip predicts from, put together once. Its own function so the training
    /// record can ask the same tables and counts for the two-word preview's word
    /// (`NextWordPredictor.preview`) without loading the word lists a second time. Nil, said
    /// in the log, when the app was built without the next-word table.
    static func makeSources(
        model: NextWordModel?,
        symSpellCorrector: SymSpellCorrector,
        phrases: PersonalPhraseModel,
        vocabulary: PersonalVocabulary? = nil,
        languageModel: WordLanguageModelService? = nil,
        americanSpellings: AmericanSpellings? = nil,
        myWords: MyWords? = nil,
        recentWords: RecentWords? = nil
    ) -> NextWordPredictor.Sources? {
        guard let model else {
            CotabbyLogger.app.error("Next-word model missing from the bundle; word predictions are off.")
            return nil
        }
        let hardWords = commonlyMisspelledWords()
        let supplement = supplementWords()
        let capitals = technicalCapitals()
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { symSpellCorrector.completions(of: $0, limit: $1) },
            personal: { phrases.nextWords(after: $0) },
            personalWords: { phrases.words(startingWith: $0) },
            fuzzyCompletions: { symSpellCorrector.fuzzyCompletions(of: $0, limit: $1) },
            nearMisses: { symSpellCorrector.nearMissCompletions(of: $0, limit: $1) },
            isHardToSpell: { hardWords.contains($0) },
            languageModel: { languageModel?.scores(forTextBefore: $0) },
            // The whole dictionary, not only the table's own words: `misbehaves` and `gracile`
            // are English the table never counted, and two such words used to silence the strip
            // as "another language" for the next words. Words of other languages are not in it.
            isKnownWord: { supplement.contains($0) || symSpellCorrector.isDictionaryWord($0) },
            americanSpellings: americanSpellings
        )
        // The writer's own terms are counted in lowercase (`PersonalPhraseModel.Vouching`); their
        // vocabulary remembers how they write them (`Kubernetes`).
        sources.usualCapitals = { capitals[$0] ?? vocabulary?.preferredCasing(of: $0) }
        sources.personalTotal = { phrases.totalWords }
        sources.personalSpread = { phrases.spread(of: $0) }
        sources.generalCount = { symSpellCorrector.count(of: $0) }
        sources.isListedWord = { myWords?.contains($0) ?? false }
        sources.recentWords = { prefix in
            let recent = recentWords?.matches(startingWith: prefix) ?? []
            return recent.isEmpty ? (myWords?.token(startingWith: prefix)).map { [$0] } ?? [] : recent
        }
        sources.isCommonWord = { recentWords?.isCommon($0) ?? false }
        sources.isNeverSuggested = { myWords?.isNeverSuggested($0) ?? false }
        return sources
    }
}
