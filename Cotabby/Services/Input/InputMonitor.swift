import ApplicationServices
import Combine
import Foundation
import Logging

/// File overview:
/// Owns the global input event taps used to detect typing, navigation, dismissal keys, `Tab`
/// acceptance, and compatibility-relevant pointer presses. This is the boundary between raw
/// CGEvents and Cotabby's smaller input-event vocabulary.
///
/// `CapturedInputEvent` now lives in `Models/InputModels.swift` so the rest of the app can depend
/// on the semantic event type without importing this event-tap implementation.

/// Snapshot of the key data `InputMonitor` needs after a raw `CGEvent` enters the tap callback.
///
/// Keeping this as a tiny value type lets unit tests exercise tap ownership without constructing
/// synthetic CoreGraphics events. That matters because app-hosted macOS tests can crash in CGEvent
/// allocation/teardown even when the production code path is correct.
struct InputMonitorKeyEvent {
    let keyCode: CGKeyCode
    let characters: String
    let flags: CGEventFlags
    /// How long the key had been waiting when Cotabby was handed it (see
    /// `CapturedInputEvent.heardAfterMilliseconds`).
    var heardAfterMilliseconds = 0
    /// True for the key-downs macOS makes up while a key is held (see `CapturedInputEvent.isRepeat`).
    var isRepeat = false

    init(keyCode: CGKeyCode, characters: String = "", flags: CGEventFlags = []) {
        self.keyCode = keyCode
        self.characters = characters
        self.flags = flags
    }
}

/// The consuming tap has three possible outcomes for a key-down event.
///
/// `notHandled` means the key was not one of Cotabby's configured accept keys. `passThrough`
/// means it was an accept key but Cotabby declined to consume it. `consume` means the coordinator
/// accepted successfully and the original key event should be swallowed.
enum InputMonitorAcceptTapDecision: Equatable {
    case notHandled
    case passThrough
    case consume
}

/// Spelling's claim on the Space that finishes a misspelled word, as three questions the monitor
/// asks the coordinator. With them the fix is typed in place of the Space: the app never holds
/// the misspelled word with a space after it, so its own autocorrect has nothing to change while
/// Cotabby's Backspaces are on their way.
struct FixInPlaceOfKey {
    /// Asked after every key heard: is a word being typed that may be fixed at the Space after
    /// it? While it is, the consuming tap stays installed, so it is there when that Space comes.
    var mayComeAtNextKey: @MainActor () -> Bool
    /// Asked right after a key has been heard: can a fix be typed in place of this key?
    var isReady: @MainActor () -> Bool
    /// Called by the consuming tap for that same key, when no panel wanted it. Types the fix,
    /// space included, and returns true; the key is then kept from the app.
    var type: @MainActor () -> Bool
    /// Asked while a key is held behind that fix after the Space went to the app after all:
    /// will the read of the field still type the fix? While it will, the held key waits, or it
    /// lands in front of the fix's Backspaces. Defaults to no, for a fix that only goes in place.
    var mayStillComeByTheRead: @MainActor () -> Bool = { false }
}

/// Installs two taps:
/// - A steady-state `.listenOnly` observer at the head of the chain. Listen-only taps do not gate
///   event delivery on the callback's return, so a slow main actor cannot stall input in unrelated
///   apps (DaVinci Resolve's Spacebar play/pause is the canonical victim of an active tap here — see
///   issue #328). It handles ordinary typing, navigation, dismissal, and pointer observation.
/// - A narrow `.defaultTap` accept tap at the tail, installed only while a suggestion is visible.
///   This is the only path that consumes events, so it also owns acceptance side effects. Keeping
///   insertion and consumption in the same callback prevents the coordinator from hiding the overlay
///   before the tap has decided what to do with the original key.
///
/// The same active tap also holds the writer's keys back for the fraction of a second Cotabby spends
/// deleting and retyping text (see `holdTypingWhileEditsDrain`), then replays them in order. A fix
/// is a run of backspaces counted against the text as it was; a real key landing in the middle of
/// that run shifts every backspace after it onto the wrong character.
@MainActor
final class InputMonitor {
    var onEvent: ((CapturedInputEvent) -> Bool)?
    var onSuppressedSyntheticInput: (() -> Void)?
    /// macOS switched one of the keyboard taps off, with why (`timeout`: Cotabby took too long
    /// over a key; `userInput`). Until the tap is back on, which is at once, keys pass Cotabby
    /// by: a Tab meant for the word strip goes to the app. Reported so the training record can
    /// say how often that happens on a given Mac.
    /// `how`: `timeout`, `userInput` or `holdOverdue`. `tap`: which one went off, `observer`
    /// (keys go unheard) or `accept` (Tab and the arrows go to the app), or `hold` for a
    /// typing hold that ran its full length. The two taps fail in different ways for the
    /// writer, and the record could not tell them apart.
    var onTapDisabled: ((_ how: String, _ tap: String) -> Void)?
    /// A panel took a key at a moment the consuming tap could not keep it from the app, so the
    /// app has the key as well. The word strip drops the pick it had queued for that key.
    var onClaimedKeyReachedTheApp: ((_ keyCode: CGKeyCode) -> Void)?
    /// Whether the consuming tap is unable to hold a key back right now. Tests set it; the app
    /// asks the tap itself (`isConsumingTapOff`).
    var isConsumingTapOffOverride: (() -> Bool)?

    /// Reports physical pointer-down locations from the existing listen-only tap. The Calendar AX
    /// compatibility guard uses this to pause focus-tree reads before Calendar handles its fragile
    /// date/time disclosure click. No pointer event is consumed or modified.
    var onPointerDown: (@MainActor (CGPoint) -> Void)?
    /// How many clicks in a row a left click makes, as macOS counts them by the writer's own
    /// double-click speed. Separate from `onPointerDown`, whose listeners care only that the caret
    /// may have moved.
    var onClickCount: (@MainActor (Int) -> Void)?

    /// While an emoji capture session is active, the picker controller decides per key whether the
    /// active tap should swallow it (navigation, Return/Tab, Escape) or let it reach the field
    /// (query characters). `.notHandled` means no capture is active, so the accept tap falls through
    /// to its normal accept-key logic. The decision is computed by the observer pass for the same
    /// event, so this closure is a fast, side-effect-free read.
    var emojiCaptureKeyDecider: (@MainActor (InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision)?

    /// See `FixInPlaceOfKey`. Hearing a key and deciding its fate can be two callbacks (see
    /// `observeKeyDown`), and "ready" has to be about the same key that is then taken, so the
    /// answer is kept with the key's timestamp in `keyWithFixReady`.
    var fixInPlaceOfKey: FixInPlaceOfKey?
    private var keyWithFixReady: CGEventTimestamp?
    /// How held keys are put back. Tests replace it: the real one posts key events to the Mac.
    var replayHeldKeys: ([CGEvent], @escaping () -> Void) -> Void = { HeldKeyReplayer.post($0, completion: $1) }
    /// The third reason to keep the consuming tap installed, next to a visible suggestion and
    /// an open panel: a word is being typed whose Space may be taken for a fix. Without it the
    /// tap was only there while a panel happened to be up, which in an app that is slow to
    /// report text (where the strip shows least) is rarely.
    /// Readable from tests, which have no real tap to look at.
    private(set) var fixInterceptionActive = false

    /// True while the tap that can keep a key from the app is installed.
    var isConsumingTapInstalled: Bool { acceptTap != nil }

    /// True while that tap is installed and switched on: a key pressed now can be kept from
    /// the app. Installed alone is not enough, macOS switches a slow tap off and leaves it there.
    ///
    /// Asked while a key is being heard, the answer is for that key, not for the moment. A
    /// Space pressed before the tap was made (the first word after a pause, typed while the
    /// main thread was inside a slow read) is heard when the tap already stands, and a fix
    /// was then left "to be typed in place of the Space" by a tap that Space never passes:
    /// the word kept its slip, or the sentence its small first letter. That key is the app's,
    /// and the fix takes the other road (`SuggestionCoordinator.routeFixFromKeys`).
    var canConsumeKeysNow: Bool {
        if let keyBeingHeardAt { return !isConsumingTapOff(forKeyAt: keyBeingHeardAt) }
        return !isConsumingTapOff
    }
    /// The stamp of the key the listening tap is handing to the app's parts right now.
    private var keyBeingHeardAt: CGEventTimestamp?

    /// When the consuming tap last came on (made, or switched back on), on the clock key events
    /// are stamped with. A key pressed before this went to the app without passing the tap,
    /// whatever the tap's state is by the time the key is heard. See `isConsumingTapOff(forKeyAt:)`.
    var consumingTapOnSince: CGEventTimestamp = 0
    /// The key the consuming tap is acting on although the app has it already, so the hold
    /// does not park it. See `hearKeyTheAppAlreadyHas`.
    private var keyTheAppAlreadyHas: CGEventTimestamp?

    /// Reads the current word-accept binding atomically at event time.
    var acceptanceBindingProvider: @MainActor () -> (keyCode: CGKeyCode, modifiers: ShortcutModifierMask) = {
        (48, [])
    }

    /// Reads the current full-accept binding (key code + required modifiers) from the model at event time.
    var fullAcceptanceBindingProvider: @MainActor () -> (keyCode: CGKeyCode, modifiers: ShortcutModifierMask) = {
        (CGKeyCode(UInt16.max), [])
    }

    /// Reads the global-toggle hotkey at event time. `disabledKeyCode` (UInt16.max) means unbound;
    /// the dedicated toggle tap is torn down whenever the provider returns that sentinel so users
    /// who never set the hotkey pay no per-keystroke cost.
    var globalToggleKeyCodeProvider: @MainActor () -> CGKeyCode = { CGKeyCode(UInt16.max) }

    /// Modifier mask required alongside the global-toggle hotkey. Empty means the bare key.
    var globalToggleKeyModifiersProvider: @MainActor () -> ShortcutModifierMask = { [] }

    /// Fired when a key event matches the configured global-toggle hotkey. Wired to flip the
    /// `isGloballyEnabled` setting; the keystroke is then consumed so the host app never sees it.
    var onGlobalToggleHotkey: (@MainActor () -> Void)?

    /// When false, the observer passes keystrokes through without classifying or notifying the
    /// coordinator. This eliminates per-keystroke overhead in apps where Cotabby will never act
    /// (terminals, globally disabled, per-app disabled).
    var shouldProcessEventsProvider: @MainActor () -> Bool = { true }

    /// Fail-open authorization for routing a matching accept key into the active accept tap.
    /// The tap still consumes only when the coordinator successfully accepts the event; this
    /// preflight keeps stale or misinstalled taps from even attempting acceptance.
    var shouldConsumeAcceptKeyProvider: @MainActor @Sendable () -> Bool = { false }

    private let permissionProvider: @MainActor () -> Bool
    private let suppressionController: InputSuppressionController

    private var observerTap: CFMachPort?
    private var observerRunLoopSource: CFRunLoopSource?

    private var acceptTap: CFMachPort?
    private var acceptRunLoopSource: CFRunLoopSource?

    /// Dedicated consuming tap for the global-toggle hotkey. Lives independently of the accept tap
    /// because it must fire even when no suggestion is visible — and even when Cotabby is globally
    /// disabled, since the whole purpose of the hotkey is to flip that switch back on.
    private var toggleTap: CFMachPort?
    private var toggleRunLoopSource: CFRunLoopSource?

    /// Tracks whether the consuming tap currently owns accept-key semantics. This is separate
    /// from "a suggestion exists": the observer should only suppress accept-key callbacks when a
    /// real default tap can make the consume/pass-through decision for that same physical key.
    ///
    /// Internal instead of private so unit tests can exercise observer routing without installing
    /// global event taps.
    var isAcceptTapOwningAcceptKeys = false

    /// The two independent reasons to keep the active tap installed. A visible suggestion needs to
    /// consume the accept key; an in-progress emoji capture needs to consume navigation and commit
    /// keys. Tracking them separately means neither feature removes the tap while the other still
    /// needs it, and the tap is gone entirely when both are idle (the issue #328 invariant).
    private var suggestionInterceptionActive = false
    /// Internal (not private) for the same reason as `isAcceptTapOwningAcceptKeys`: tests stage the
    /// "emoji capture open" state directly to exercise observer routing without installing real taps.
    /// Production only mutates this through `setCaptureInterceptionActive(_:)`.
    var captureInterceptionActive = false

    /// True while one of Cotabby's deleting edits is still going out and the writer's own key-downs
    /// are being collected instead of delivered. Internal so tests can stage it without real taps.
    var isHoldingTyping = false
    /// True when the hold began for a key heard before the fix for the Space ahead of it was
    /// typed (`holdBehindAFixStillToBeTyped`), until the hold ends.
    private var isHoldingBehindAFix = false
    private var heldKeyDowns: [CGEvent] = []
    private var isReplayingHeldKeys = false
    private var holdStartedUptime: TimeInterval = 0
    /// The replayed key-down that has been posted and has not had its turn at the consuming
    /// tap yet, counted (0 or 1), and when it was posted.
    ///
    /// Held keys used to be replayed as one batch, 4 ms apart, with nothing waiting for what
    /// each of them set off. A replayed Space whose fix was then typed, or a replayed Tab
    /// that picked a word, had the next replayed letter already queued behind it: that letter
    /// reached the app before the fix's Backspaces, which then took it and left the first
    /// letter of the slip (`tthe`), or it landed in front of the picked word. A replay is
    /// never held again, so nothing stopped it. Now one key goes out per round, and the next
    /// only after this one has passed the tap and whatever it started has gone out too.
    private var replayedKeyDownsStillToPass = 0
    private var replayPostedUptime: TimeInterval = 0
    /// A replayed key that has not shown at the tap after this long is not coming (the tap was
    /// remade under it); the rest of the writer's keys must not wait for it.
    private static let longestWaitForAReplayedKey: TimeInterval = 0.15
    /// Key-downs of the edit the hold is for that have not come through the consuming tap yet.
    ///
    /// The hold used to end when posting the edit was expected to be over (so many keys, so many
    /// milliseconds). That is a guess about another queue, and about the path from there to this
    /// tap. When the guess was early, the hold ended with the edit's later keys still on their
    /// way: the writer's next key was let through and reached the app between two Backspaces of
    /// a fix. Keys reach a tap in the order they will reach the app, so the one exact sign that
    /// the edit is ahead of everything the writer types next is that its last key has been here.
    /// Counted only while the consuming tap can see keys at all; the overdue release clears it.
    private(set) var ownKeyDownsStillToPass = 0
    /// One note per hold: an overdue hold with keys to replay comes through its release twice.
    private var didNoteOverdueHold = false
    /// The two taps see the same key-down in separate callbacks, and the hold can start or end
    /// between them. These sets are their handshake, keyed by the event's timestamp: the observer
    /// notes each key it left for the active tap to hold, the active tap notes each key it held
    /// before the observer saw it, and whichever comes second clears the note. A key is then never
    /// both acted on now and replayed later.
    private var keyDownsLeftForHolding: Set<UInt64> = []
    private var keyDownsAlreadyHeld: Set<UInt64> = []
    /// The key-downs the observer acted on and the active tap has not seen yet. If a hold
    /// starts before the active tap sees one of them, the key is let through: the handlers have
    /// counted it as typed, and replaying it after the edit would type it in the wrong place
    /// and have it heard twice.
    ///
    /// Only the last one was remembered. With the main thread behind, the observer is handed
    /// a letter and the Tab after it before the active tap is handed the letter: the Tab's
    /// pick started a hold, the letter was no longer "the last key", and it was kept back and
    /// typed after the picked word (`the rep` and Tab gave `thereport p`).
    private var keyDownsActedOn = RecentKeyDowns()
    /// The key-downs the listening tap was handed lately, whatever it did with them. A key-down
    /// that reaches the consuming tap and is not among them has not been through the listening
    /// tap yet (see `observeKeyDown`).
    private var keyDownsSeenByObserver = RecentKeyDowns()
    /// Key-downs the consuming tap handled on the listening tap's behalf, each of which that tap
    /// must skip when its own turn for the key comes. More than one can be waiting: with the run
    /// loop behind, the consuming tap is handed the next key before the listening tap has had
    /// its turn for the one before, and a single remembered key made the earlier one count twice.
    private var keyDownsObservedByConsumingTap = RecentKeyDowns()
    /// Whether an inline panel takes the last key-down from the app, decided when the panels
    /// heard the key (`observeKeyDown`) and used by the consuming tap for that same key.
    /// What the panels decided for each key the listening tap has heard and the consuming tap
    /// has not yet had its turn for, oldest first.
    ///
    /// One slot was kept, for "the key". But keys reach the two taps in batches when the main
    /// thread was busy: the listening tap hears a Tab and the letter after it before the
    /// consuming tap is handed the Tab. The letter's answer replaced the Tab's, the panels were
    /// asked again and had moved on, and the Tab went to the app while the word it picked was
    /// being typed.
    private var captureDecisions: [(timestamp: UInt64, decision: InputMonitorAcceptTapDecision)] = []
    private static let mostCaptureDecisions = 16

    private func takeCaptureDecision(forKeyAt timestamp: UInt64) -> InputMonitorAcceptTapDecision? {
        guard let index = captureDecisions.lastIndex(where: { $0.timestamp == timestamp }) else { return nil }
        return captureDecisions.remove(at: index).decision
    }
    /// Marks a replayed key-down. Unlike the synthetic marker this one means "the writer typed this":
    /// both taps treat a replayed key exactly like a fresh one, except that it is never held again.
    nonisolated static let replayedEventUserData: Int64 = 0x436F_7461_6262_7A
    /// Past this the hold is released whatever the state, so a bug here can delay typing but never
    /// swallow it. The longest allowed rewrite takes about half a second to post.
    private static let maximumHoldSeconds: TimeInterval = 1.5
    /// Pause between the last key of Cotabby's edit and the first replayed key.
    private static let holdReleaseMarginSeconds: TimeInterval = 0.012

    init(
        permissionProvider: @escaping @MainActor () -> Bool,
        suppressionController: InputSuppressionController
    ) {
        self.permissionProvider = permissionProvider
        self.suppressionController = suppressionController
    }

    /// Installs the observer tap and begins listening for global keyboard activity.
    func start() {
        CotabbyLogger.app.info("Input monitor starting")
        refresh()
    }

    /// Removes both taps and stops observing keyboard events.
    func stop() {
        CotabbyLogger.app.info("Input monitor stopping")
        destroyAcceptTap()
        destroyToggleTap()
        destroyObserverTap()
    }

    /// Re-evaluates whether the observer tap should exist after a permission change.
    /// The accept tap is also torn down if permission was revoked; it gets re-installed lazily
    /// the next time the coordinator presents a suggestion.
    func refresh() {
        if permissionProvider() {
            installObserverTapIfNeeded()
            refreshToggleTap()
        } else {
            destroyAcceptTap()
            destroyToggleTap()
            destroyObserverTap()
        }
    }

    /// Installs or removes the global-toggle tap to match the binding. `boundKeyCode` is the
    /// binding when the caller has just been told of it: a `@Published` property tells its
    /// subscribers before it stores the new value, so reading the provider then still gives the
    /// old binding, and a shortcut set after a launch with none never got its tap.
    func refreshToggleTap(boundKeyCode: CGKeyCode? = nil) {
        isToggleTapWanted = false
        guard permissionProvider() else {
            destroyToggleTap()
            return
        }
        if (boundKeyCode ?? globalToggleKeyCodeProvider()) == Self.disabledKeyCode {
            destroyToggleTap()
        } else {
            isToggleTapWanted = true
            installToggleTapIfNeeded()
        }
    }

    /// Keeps the toggle tap's existence in step with the binding for as long as the returned
    /// subscription lives, so a writer who never binds the shortcut pays nothing per keystroke.
    func followGlobalToggleKey(_ keyCodes: some Publisher<CGKeyCode, Never>) -> AnyCancellable {
        keyCodes.removeDuplicates().sink { [weak self] keyCode in
            self?.refreshToggleTap(boundKeyCode: keyCode)
        }
    }

    /// Whether the last `refreshToggleTap` found a shortcut bound and asked for its tap.
    /// Readable from tests, which have no real tap to look at.
    private(set) var isToggleTapWanted = false

    private static let disabledKeyCode: CGKeyCode = CGKeyCode(UInt16.max)

    /// How long the accept tap lingers (fail-open) after the overlay hides before its mach port is
    /// invalidated. A final-chunk accept runs *inside* this tap's own callback: it posts the
    /// synthetic insertion to `.cghidEventTap` and then hides the overlay, which routes back here to
    /// tear the tap down. Invalidating the mach port in that same run-loop turn pulls the tap out of
    /// the session tap chain before the just-posted synthetic keystroke drains through it, so the
    /// last accepted word never reaches the host (non-final words keep the overlay visible and never
    /// hit this path, which is why only the final word failed to commit). Deferring the invalidation
    /// one short hop lets the synthetic event finish delivery first. This is the invariant PR #385
    /// ("Fix last tab issue") protected before the two-tap ownership rewrite dropped it.
    private static let acceptTapTeardownDelaySeconds: TimeInterval = 0.05
    /// The tap stays installed until the keyboard has been quiet this long. Keys still queued inside
    /// an event tap when it is invalidated are lost, and suggestions appear and vanish on nearly every
    /// keystroke, so tearing the tap down mid-burst dropped real letters (`,world` → `,`).
    ///
    /// It was one second, and that left a hole at the start of a sentence. The strip keeps the
    /// tap up for five seconds after the last key (`InlinePanelIdleTimer`), but a strip that was
    /// taken down (the field was emptied, a message was sent) let the tap go after one. The
    /// first key of the next sentence asks for it again, on the main thread, and when that
    /// thread is inside a slow read of the field the first word and its Space are through
    /// before the tap exists: the fix that is typed in place of the Space (a capital, a slip)
    /// cannot be, and the word stays as typed. Five seconds is what the tap already stays for
    /// under a standing strip, so no key waits on this tap that did not already.
    private static let acceptTapIdleTeardownSeconds: TimeInterval = 5.0
    private var lastKeyDownUptime: TimeInterval = 0

    /// Suggestion-overlay reason for the active tap. The coordinator calls this when a suggestion
    /// becomes visible or hidden, so Cotabby only enters the synchronous event path while there is
    /// something to accept.
    func setAcceptInterceptionActive(_ active: Bool) {
        suggestionInterceptionActive = active
        updateAcceptTapState()
    }

    /// Emoji-capture reason for the active tap. The emoji controller calls this when a `:query`
    /// capture opens or closes, so the tap can consume navigation and commit keys for the duration.
    func setCaptureInterceptionActive(_ active: Bool) {
        captureInterceptionActive = active
        updateAcceptTapState()
    }

    private func setFixInterceptionActive(_ active: Bool) {
        guard fixInterceptionActive != active else { return }
        fixInterceptionActive = active
        updateAcceptTapState()
    }

    /// Whether anything wants the consuming tap installed right now.
    private var wantsConsumingTap: Bool {
        permissionProvider()
            && (suggestionInterceptionActive || captureInterceptionActive || isHoldingTyping || fixInterceptionActive)
    }

    /// Installs the active tap when either reason wants it and tears it down otherwise. Recomputes
    /// accept-key ownership: only a visible suggestion claims the accept key at the observer layer.
    /// When the tap exists solely for emoji capture, the observer must keep routing the accept key
    /// (Tab) to the coordinator so the emoji controller — not the suggestion accept path — acts on it.
    private func updateAcceptTapState() {
        let wantsTap = wantsConsumingTap
        // Only a visible suggestion claims the accept key at the observer layer. When the tap exists
        // solely for emoji capture, the observer must keep routing the accept key (Tab) to the
        // coordinator so the emoji controller — not the suggestion accept path — acts on it. Setting
        // this synchronously (even on teardown) lets the fail-open preflight resume passing keys
        // through immediately.
        isAcceptTapOwningAcceptKeys = wantsTap && suggestionInterceptionActive
        if wantsTap {
            installAcceptTapIfNeeded()
        } else {
            // Defer only the mach-port invalidation, so a final-chunk accept's synthetic insertion can
            // drain before the tap is removed (see `acceptTapTeardownDelaySeconds`). Re-check both
            // reasons at fire time so a suggestion or an emoji capture that re-armed the tap during the
            // delay keeps it installed.
            scheduleAcceptTapTeardown()
        }
    }

    /// Removes the tap once Cotabby's own paced keystrokes have all passed through it: keys still
    /// queued inside a tap when it is invalidated are lost, which dropped backspaces from fixes.
    private func scheduleAcceptTapTeardown() {
        let sinceLastKey = ProcessInfo.processInfo.systemUptime - lastKeyDownUptime
        let delay = max(
            Self.acceptTapTeardownDelaySeconds + SyntheticEventPoster.secondsUntilDrained,
            Self.acceptTapIdleTeardownSeconds - sinceLastKey
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard !self.wantsConsumingTap else { return }
            let keyboardQuiet = ProcessInfo.processInfo.systemUptime - self.lastKeyDownUptime >= Self.acceptTapIdleTeardownSeconds
            guard SyntheticEventPoster.secondsUntilDrained == 0, keyboardQuiet else {
                self.scheduleAcceptTapTeardown()
                return
            }
            self.destroyAcceptTap()
        }
    }

    // MARK: - Holding typing during a deleting edit

    /// Called just before Cotabby posts an edit that deletes text. From now until that edit has gone
    /// out, the writer's key-downs are collected by the active tap and replayed right after, in the
    /// order they were pressed. The active tap is installed for exactly that long, the same narrow
    /// way it is for a visible suggestion.
    ///
    /// `ownKeyDowns` is how many key-downs that edit is made of, when the caller knows: the hold
    /// then lasts until the consuming tap has seen that many of Cotabby's keys go past (see
    /// `ownKeyDownsStillToPass`). With a tap that is off or missing none would ever be seen, so
    /// none are waited for and the hold ends on the poster's clock as before.
    func holdTypingWhileEditsDrain(ownKeyDowns: Int = 0) {
        guard permissionProvider() else { return }
        if !isHoldingTyping {
            isHoldingTyping = true
            didNoteOverdueHold = false
            holdStartedUptime = ProcessInfo.processInfo.systemUptime
            ownKeyDownsStillToPass = 0
            updateAcceptTapState()
        }
        if ownKeyDowns > 0, !isConsumingTapOff {
            // An edit that joins a hold already running (set off by a replayed key) gets the
            // full length of a hold for its own keys, not what the first edit left of it.
            if ownKeyDownsStillToPass == 0 { holdStartedUptime = ProcessInfo.processInfo.systemUptime }
            ownKeyDownsStillToPass += ownKeyDowns
        }
        // One turn later the edit has been queued, so its length is known.
        DispatchQueue.main.async { [weak self] in self?.scheduleHoldRelease() }
    }

    private func scheduleHoldRelease() {
        let delay = SyntheticEventPoster.secondsUntilDrained + Self.holdReleaseMarginSeconds
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.releaseHeldTypingIfDrained()
        }
    }

    /// Replays what was held once Cotabby's own keys are out. Keys pressed while a replay is going
    /// out are held too and go out in the next round, so the order the writer typed in is kept.
    private func releaseHeldTypingIfDrained() {
        guard isHoldingTyping, !isReplayingHeldKeys else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let isOverdue = now - holdStartedUptime > Self.maximumHoldSeconds
        if replayedKeyDownsStillToPass > 0, now - replayPostedUptime > Self.longestWaitForAReplayedKey {
            replayedKeyDownsStillToPass = 0
        }
        // Also wait for any key the observer left for the active tap that has not arrived there yet,
        // and for the edit's own keys to have come through that tap: until the last of them has,
        // a key of the writer's that is let go can still land in the middle of the edit.
        let ownKeysAreOut = SyntheticEventPoster.secondsUntilDrained == 0 && ownKeyDownsStillToPass == 0
            && replayedKeyDownsStillToPass == 0
        // Behind a fix that could not go in place of the Space, a key also waits for the read to
        // type that fix: let go first, it reaches the app before the fix's Backspaces.
        let fixIsStillToCome = isHoldingBehindAFix && fixInPlaceOfKey?.mayStillComeByTheRead() == true
        guard isOverdue || (ownKeysAreOut && keyDownsLeftForHolding.isEmpty && !fixIsStillToCome) else {
            scheduleHoldRelease()
            return
        }
        if isOverdue, ownKeyDownsStillToPass > 0 {
            CotabbyLogger.app.debug("Typing hold ended overdue with \(ownKeyDownsStillToPass) of Cotabby's keys not seen")
            ownKeyDownsStillToPass = 0
        }
        // The hold ran its whole length: for all of it the writer's keys were collected and
        // nothing they typed appeared. One known way there is a key the observer left for the
        // active tap that the active tap never got (it was installed a moment too late), so the
        // wait for that key never ends by itself. Recorded so a week of typing shows how often.
        if isOverdue, !didNoteOverdueHold, !keyDownsLeftForHolding.isEmpty || SyntheticEventPoster.secondsUntilDrained > 0 {
            didNoteOverdueHold = true
            onTapDisabled?("holdOverdue", "hold")
        }
        guard !heldKeyDowns.isEmpty else {
            isHoldingTyping = false
            isHoldingBehindAFix = false
            keyDownsLeftForHolding.removeAll()
            // `keyDownsAlreadyHeld` is not emptied here: the observer's turn for a key that was
            // held can come after the release, and with its entry gone the key was acted on a
            // second time when it was replayed. Each entry goes when that turn comes.
            updateAcceptTapState()
            return
        }
        // One key a round (see `replayedKeyDownsStillToPass`). Overdue, the rest go at once:
        // a hold must end.
        let batch = isOverdue ? heldKeyDowns : [heldKeyDowns[0]]
        heldKeyDowns.removeFirst(batch.count)
        isReplayingHeldKeys = true
        if !isOverdue, !isConsumingTapOff {
            replayedKeyDownsStillToPass = 1
            replayPostedUptime = now
        }
        CotabbyLogger.app.debug("Replaying \(batch.count) key(s) typed during an edit, \(heldKeyDowns.count) still held")
        replayHeldKeys(batch) { [weak self] in
            self?.isReplayingHeldKeys = false
            self?.releaseHeldTypingIfDrained()
        }
    }

    private func isReplayed(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == Self.replayedEventUserData
    }

    /// Observer side of the handshake: true when this key-down belongs to the active tap (it was
    /// held already, or it will be), so the observer must not act on it now.
    private func isLeftForHolding(_ event: CGEvent) -> Bool {
        guard !isReplayed(event), event.timestamp != keyTheAppAlreadyHas else { return false }
        if keyDownsAlreadyHeld.remove(event.timestamp) != nil { return true }
        guard isHoldingTyping, !isKeyPastTheSwitchedOffConsumingTap(event.timestamp) else { return false }
        keyDownsLeftForHolding.insert(event.timestamp)
        return true
    }

    /// A key pressed while macOS had the consuming tap switched off went to the app and will never
    /// be handed to that tap, so nothing would take it off the list of keys left for it: the hold
    /// waited out its full length with every key the writer typed swallowed. Such a key is heard
    /// now. Judged by the tap that exists: a hold makes its own tap, so no tap yet is no verdict.
    private func isKeyPastTheSwitchedOffConsumingTap(_ timestamp: CGEventTimestamp) -> Bool {
        isConsumingTapSwitchedOff || isStampedBeforeConsumingTapCameOn(timestamp)
    }

    /// Active-tap side: keeps a copy of the writer's key-down for replay and reports whether the
    /// original should be swallowed. A key the observer already acted on is let through instead.
    private func hold(_ event: CGEvent) -> Bool {
        guard !isReplayed(event) else { return false }
        let wasLeftByObserver = keyDownsLeftForHolding.remove(event.timestamp) != nil
        let wasActedOn = !wasLeftByObserver && keyDownsActedOn.remove(event.timestamp)
        guard wasLeftByObserver || (isHoldingTyping && !wasActedOn), let copy = event.copy() else { return false }
        if !wasLeftByObserver {
            // Bounded: an observer turn that never comes would leave its entry for good.
            if keyDownsAlreadyHeld.count >= 64 { keyDownsAlreadyHeld.removeAll() }
            keyDownsAlreadyHeld.insert(event.timestamp)
        }
        copy.setIntegerValueField(.eventSourceUserData, value: Self.replayedEventUserData)
        heldKeyDowns.append(copy)
        return true
    }

    private func installObserverTapIfNeeded() {
        guard observerTap == nil else {
            return
        }

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let monitor = Unmanaged<InputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated {
                monitor.handleObserverTap(type: type, event: event)
            }
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            CotabbyLogger.app.warning("Failed to create CGEvent observer tap — Input Monitoring permission may be missing")
            return
        }
        CotabbyLogger.app.info("CGEvent observer tap installed (listen-only)")

        observerTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        observerRunLoopSource = source

        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func installAcceptTapIfNeeded() {
        // Ownership of the accept key is decided by `updateAcceptTapState`, not here, so this method
        // only guarantees the tap exists.
        guard acceptTap == nil else {
            return
        }

        let mask = (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let monitor = Unmanaged<InputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated {
                monitor.handleAcceptTap(type: type, event: event)
            }
        }

        // Tail-append so this tap runs *after* the head-inserted observer. The observer is
        // listen-only and intentionally ignores acceptance keys, so the default tap remains the
        // single place where accept insertion and original-key consumption are decided.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            CotabbyLogger.app.warning("Failed to create CGEvent accept tap")
            return
        }
        CotabbyLogger.app.info("CGEvent accept tap installed (active, accept-key only)")

        acceptTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        acceptRunLoopSource = source

        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        consumingTapOnSince = DispatchTime.now().uptimeNanoseconds
    }

    private func installToggleTapIfNeeded() {
        guard toggleTap == nil else {
            return
        }

        let mask = (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let monitor = Unmanaged<InputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated {
                monitor.handleToggleTap(type: type, event: event)
            }
        }

        // Head-inserted so the toggle hotkey is decided before any other tap (including the accept
        // tap) gets a chance to consume the keystroke. The callback returns `nil` only when the
        // event matches the bound hotkey, so unrelated keys still drain through to the rest of the
        // chain in their normal order.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            CotabbyLogger.app.warning("Failed to create CGEvent toggle tap")
            return
        }
        CotabbyLogger.app.info("CGEvent toggle tap installed (active, toggle-hotkey only)")

        toggleTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        toggleRunLoopSource = source

        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func destroyObserverTap() {
        if let source = observerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        observerRunLoopSource = nil

        if let tap = observerTap {
            CFMachPortInvalidate(tap)
        }
        observerTap = nil
    }

    private func destroyAcceptTap() {
        isAcceptTapOwningAcceptKeys = false
        guard acceptTap != nil || acceptRunLoopSource != nil else {
            return
        }
        if let source = acceptRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        acceptRunLoopSource = nil

        if let tap = acceptTap {
            CFMachPortInvalidate(tap)
        }
        acceptTap = nil
        CotabbyLogger.app.info("CGEvent accept tap removed")
    }

    private func destroyToggleTap() {
        guard toggleTap != nil || toggleRunLoopSource != nil else {
            return
        }
        if let source = toggleRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        toggleRunLoopSource = nil

        if let tap = toggleTap {
            CFMachPortInvalidate(tap)
        }
        toggleTap = nil
        CotabbyLogger.app.info("CGEvent toggle tap removed")
    }

    /// Active toggle tap: consumes a keystroke only when it matches the configured global-toggle
    /// hotkey. The match is intentionally evaluated against the providers (not a cached snapshot)
    /// so a settings change is picked up on the very next keystroke. Runs independently of
    /// `shouldProcessEventsProvider` because the hotkey must work even when Cotabby is globally
    /// disabled — that is its only job.
    func handleToggleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            CotabbyLogger.app.warning("Toggle tap was disabled by system, re-enabling")
            if let toggleTap {
                CGEvent.tapEnable(tap: toggleTap, enable: true)
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            if suppressionController.isSynthetic(event) {
                return Unmanaged.passUnretained(event)
            }

            let bound = globalToggleKeyCodeProvider()
            guard bound != Self.disabledKeyCode else {
                return Unmanaged.passUnretained(event)
            }

            let keyCode = keyCode(from: event)
            let modifiers = ShortcutModifierMask(eventFlags: event.flags)
            guard keyCode == bound, modifiers == globalToggleKeyModifiersProvider() else {
                return Unmanaged.passUnretained(event)
            }

            // Holding the chord a moment too long repeats it; one press is one flip. The repeat is
            // still taken, or the app would get the chord's key once the first press was consumed.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            onGlobalToggleHotkey?()
            CotabbyLogger.app.debug("Toggle tap consumed keyCode=\(keyCode) modifiers=\(modifiers.rawValue)")
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Listen-only observer: classifies the event and notifies the coordinator. The return value
    /// of `onEvent` is ignored here because a listen-only tap cannot drop or modify events.
    /// Consumption of the accept key is handled by the separate active accept tap.
    ///
    /// Internal so tests can lock down which tap owns acceptance without installing real global
    /// event taps.
    func handleObserverTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            CotabbyLogger.app.warning("Observer tap was disabled by system, re-enabling")
            onTapDisabled?(type == .tapDisabledByTimeout ? "timeout" : "userInput", "observer")
            if let observerTap {
                CGEvent.tapEnable(tap: observerTap, enable: true)
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            // The consuming tap was handed this key first and has done the work already.
            if keyDownsObservedByConsumingTap.remove(event.timestamp) {
                return Unmanaged.passUnretained(event)
            }
            keyDownsSeenByObserver.insert(event.timestamp)
            observeKeyDown(event)
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown:
            handleObserverPointerDown(at: event.location)
            if type == .leftMouseDown { onClickCount?(Int(event.getIntegerValueField(.mouseEventClickState))) }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Everything Cotabby does on hearing a key: the spelling work, the strip, and the decision
    /// whether an inline panel takes the key from the app (`pendingDecision` in the panels).
    ///
    /// Runs once per key, from whichever tap is handed the key first. The listening tap is ahead
    /// of the consuming tap in the system's chain, but both are served from one run loop, and when
    /// that run loop was busy and both taps have the key waiting, the consuming tap's turn can
    /// come first. It would then ask the panels about a key they had not heard of, be told "not
    /// ours", and pass it on: Tab on the word strip would go to the app. So the consuming tap
    /// calls this itself before it decides (`handleAcceptTap`), and the listening tap's later
    /// turn for the same key is skipped. A key is recognized by its timestamp, which is the
    /// event's own and the same in both taps.
    private func observeKeyDown(_ event: CGEvent) {
        lastKeyDownUptime = ProcessInfo.processInfo.systemUptime
        // Identity first: every event the inserter posts carries the synthetic marker, which
        // survives any counter race. The countdown alone proved leaky under rapid accept
        // bursts (async tap delivery interleaves chunks), and one leaked synthetic keydown
        // classified as typing is enough to invalidate the very suggestion being accepted. This
        // also subsumes the #668 paste-path concern: the synthetic Cmd-V carries the marker, so
        // identity suppresses it even if a racing real keystroke consumed its countdown token
        // first.
        //
        // The countdown is spent here and nowhere else. It used to be spent on unmarked keys
        // as well, "as a secondary gate", but every key Cotabby posts carries the marker, so
        // an unmarked key is always the writer's own. A key they pressed while a picked word
        // was still on its way (Tab again for the next word, or the next letter, queued behind
        // a slow read of the field) arrived ahead of that word's key, took its place in the
        // count and was dropped here unheard: no panel was asked about it, so a Tab went on to
        // the app with the ring on a word, and a letter never reached the strip's record of
        // the text. A paste posted past this tap left a count nothing would ever spend, and
        // the writer's next key within a second paid for it the same way.
        if suppressionController.isSynthetic(event) {
            _ = suppressionController.consumeIfNeeded()
            onSuppressedSyntheticInput?()
            return
        }

        holdBehindAFixStillToBeTyped(event)

        // A key the active tap is holding back has not been typed yet as far as the app is
        // concerned; it is acted on when it comes through again as a replayed key.
        if isLeftForHolding(event) {
            // A held key leaves no "heard" mark. Its replay carries the same stamp, and with
            // the mark left standing the consuming tap, handed the replay first, took it for a
            // key the panels had heard and asked them about a Tab they knew nothing of: the
            // Tab went to the app, and the strip then typed its word on top.
            _ = keyDownsSeenByObserver.remove(event.timestamp)
            return
        }
        keyDownsActedOn.insert(event.timestamp)

        // Short-circuit before classification when Cotabby won't act on events for the
        // current app. Even though this tap is listen-only, classification still does work
        // on the main actor that we should skip when nothing will use the result.
        guard shouldProcessEventsProvider() else {
            // Cotabby does nothing in this app: no tap is kept waiting for a Space here.
            setFixInterceptionActive(false)
            return
        }

        var keyEvent = InputMonitorKeyEvent(
            keyCode: keyCode(from: event),
            characters: event.unicodeString,
            flags: event.flags
        )
        keyEvent.heardAfterMilliseconds = Self.millisecondsWaited(since: event.timestamp)
        keyEvent.isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // A replayed key goes out now, through the tap as it stands now, whatever its stamp
        // says about when the writer pressed it.
        keyBeingHeardAt = isReplayed(event) ? nil : event.timestamp
        let heard = routeObserverKeyDown(keyEvent)
        keyBeingHeardAt = nil
        keyWithFixReady = fixInPlaceOfKey?.isReady() == true ? event.timestamp : nil
        setFixInterceptionActive(fixInPlaceOfKey?.mayComeAtNextKey() == true)
        // A tap that could not be made when it was first wanted (the system refused once) used
        // to be asked for again only when a panel came or went, so the strip stood there with
        // nothing able to take its Tab. Every key is a new chance.
        if wantsConsumingTap, acceptTap == nil { installAcceptTapIfNeeded() }
        guard heard != nil, let emojiCaptureKeyDecider else { return }
        // The panels have just heard the key, so whether one of them takes it from the app is
        // asked now, in the same turn, and kept for the consuming tap. Asked later, at that
        // tap's own turn, the answer could be gone: a panel that claimed Tab and then came down
        // in between (its pick ran, or the field changed) forgot the claim, and Tab went to the
        // app as well.
        let decision = emojiCaptureKeyDecider(keyEvent)
        captureDecisions.append((event.timestamp, decision))
        if captureDecisions.count > Self.mostCaptureDecisions { captureDecisions.removeFirst() }
        // Judged by its own press time, a key replayed after the tap was switched off and on
        // again during the hold counted as one the app had: its pick was dropped, and the tap
        // then swallowed the key all the same. Tab typed nothing.
        let appHasTheKey = isReplayed(event) ? isConsumingTapOff : isConsumingTapOff(forKeyAt: event.timestamp)
        if decision == .consume, appHasTheKey {
            CotabbyLogger.app.warning("A panel took a key while the consuming tap was off; the app has it too")
            onClaimedKeyReachedTheApp?(keyEvent.keyCode)
        }
    }

    /// A fix is ready in place of the Space, the consuming tap has not had its turn for that
    /// Space yet, and here is the writer's next key already. This happens whenever keys reach
    /// Cotabby in a batch: its main thread was inside a slow read of the field while the writer
    /// typed `we`, Space, `w`, and this tap is handed all three before the other tap is handed
    /// the first. Acting on the `w` used to throw the ready fix away (it is "the fix for the
    /// last key heard"), so the Space went through and the word was never fixed or given its
    /// capital, in exactly the apps that are slow.
    ///
    /// So the `w` waits its turn, the way a key typed during an edit does: typing is held from
    /// here, the consuming tap types the fix when the Space reaches it and collects the `w`
    /// behind it, and the `w` is replayed, and heard, after the fix. If the fix is not typed
    /// after all, the hold ends by itself a moment later and the key is replayed all the same.
    ///
    /// Only with the consuming tap on: with it off the Space has reached the app, no fix will
    /// be typed in its place, and nothing would collect the key that was left for it.
    ///
    /// And only a key that types on. A Backspace was aimed at the word as the writer typed it:
    /// replayed after a fix that added or dropped a letter it would cut the fixed word in the
    /// wrong place. A Tab or Option+digit replayed after the fix would pick from the next word's
    /// strip, which the fix draws and the writer had not seen when they pressed the key. Those
    /// keys are acted on at once, as before: the fix is given up and the Space goes through.
    private func holdBehindAFixStillToBeTyped(_ event: CGEvent) {
        guard let fixKey = keyWithFixReady, event.timestamp > fixKey, !isHoldingTyping, !isReplayed(event),
              Self.typesOn(event), !isConsumingTapOff(forKeyAt: fixKey) else { return }
        CotabbyLogger.app.debug("A key was heard before the fix for the key before it was typed; held behind the fix")
        holdTypingWhileEditsDrain()
        isHoldingBehindAFix = true
    }

    /// True for a key that adds to the text: a letter, a digit, a mark, a Space, Return. False
    /// for the keys that edit, move or command (Delete, Tab, Escape, the arrows and their
    /// neighbours, anything with Command, Control or Option).
    private static func typesOn(_ event: CGEvent) -> Bool {
        guard event.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate]) else { return false }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // 48 Tab, 51 Delete, 53 Escape, 117 Forward Delete, 115 to 126 Home, Page Up, End,
        // Page Down and the four arrows (with F-keys between them, which type nothing either).
        return ![48, 51, 53].contains(keyCode) && !(115...126).contains(keyCode)
    }

    /// True when a key a panel has just taken cannot be kept from the app. macOS switches a tap
    /// off when its app took too long over one key (the main thread was busy reading a slow
    /// app's text, say) and passes every key on until the tap is switched back on; the notice
    /// that this happened is handled in `handleAcceptTap`, but keys queued ahead of the notice
    /// are still handed to the callbacks here, which would act on them as if they could be
    /// consumed. Asked only for a key a panel took, so ordinary typing never pays for it.
    private var isConsumingTapOff: Bool {
        if let isConsumingTapOffOverride { return isConsumingTapOffOverride() }
        // No tap at all holds a key back as little as one that is switched off.
        guard let acceptTap else { return true }
        return !CGEvent.tapIsEnabled(tap: acceptTap)
    }

    /// The same question for one key: could the tap have kept this key from the app?
    ///
    /// The tap's state now is not its state when the key was pressed. Keys pressed while the
    /// tap was off (or before it was made) went straight to the app and wait only at the
    /// listening tap, behind the notice that switches the consuming tap back on. By the time
    /// they are heard the tap reads as on, a panel takes the Tab, and its word was typed on
    /// top of a Tab the app had already acted on. So a key stamped before the tap last came on
    /// counts as one the app has. A stamp from another clock (an event built by a tool, more
    /// than ten seconds "before") says nothing and is not judged by it.
    private func isConsumingTapOff(forKeyAt timestamp: CGEventTimestamp) -> Bool {
        isConsumingTapOff || isStampedBeforeConsumingTapCameOn(timestamp)
    }

    private func isStampedBeforeConsumingTapCameOn(_ timestamp: CGEventTimestamp) -> Bool {
        timestamp < consumingTapOnSince && consumingTapOnSince - timestamp < 10_000_000_000
    }

    /// True in the consuming tap's own callback when macOS has switched the tap off: the key
    /// in hand is the one that took too long (or one queued behind it), and the system has
    /// passed it on to the app already. Nothing this callback returns changes that.
    private var isConsumingTapSwitchedOff: Bool {
        if let isConsumingTapOffOverride { return isConsumingTapOffOverride() }
        guard let acceptTap else { return false }
        return !CGEvent.tapIsEnabled(tap: acceptTap)
    }

    /// The consuming tap's turn for a key the app already has. The key is heard (once, here or
    /// by the listening tap) and nothing more: every other thing this tap does assumes the key
    /// can still be kept back, and each went wrong when it could not.
    /// - A fix typed "in place of the Space" drops one Backspace for the Space it withheld.
    ///   The app had the Space, so the Backspaces stopped one short and the word came out with
    ///   its first letter doubled (`tthe`).
    /// - A key held for replay behind an edit was typed by the app and then typed again.
    /// - Ghost text accepted on a Tab the app had already moved focus with.
    private func hearKeyTheAppAlreadyHas(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let timestamp = event.timestamp
        let wasLeftForHolding = keyDownsLeftForHolding.remove(timestamp) != nil
        let wasClaimed = takeCaptureDecision(forKeyAt: timestamp) == .consume
        let wasHeard = keyDownsSeenByObserver.remove(timestamp)
        if wasLeftForHolding || !wasHeard {
            if !wasHeard { keyDownsObservedByConsumingTap.insert(timestamp) }
            keyTheAppAlreadyHas = timestamp
            observeKeyDown(event)
            keyTheAppAlreadyHas = nil
        } else if wasClaimed {
            CotabbyLogger.app.warning("A panel took a key the consuming tap was too late to keep; the app has it too")
            onClaimedKeyReachedTheApp?(CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)))
        }
        if keyWithFixReady == timestamp { keyWithFixReady = nil }
        return Unmanaged.passUnretained(event)
    }

    /// How long ago an event was made, in milliseconds: the time a key spent waiting for this
    /// run loop. An event's timestamp is on the uptime clock. Anything outside zero to ten
    /// seconds is a timestamp from another clock (an event built by a tool) and counts as none.
    nonisolated static func millisecondsWaited(
        since timestamp: CGEventTimestamp, now: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> Int {
        guard timestamp > 0, now >= timestamp, now - timestamp < 10_000_000_000 else { return 0 }
        return Int((now - timestamp) / 1_000_000)
    }

    /// Testable pointer path for the listen-only observer tap.
    ///
    /// Production enters through `handleObserverTap`; accepting a value here lets tests verify that
    /// pointer coordinates reach compatibility guards without allocating a CoreGraphics event in the
    /// app-hosted test process.
    func handleObserverPointerDown(at point: CGPoint) {
        onPointerDown?(point)
    }

    /// Testable observer path for semantic key snapshots.
    ///
    /// Production still enters through `handleObserverTap`; this method exists so tests can verify
    /// ownership rules without depending on CoreGraphics event allocation.
    func handleObserverKeyDown(_ keyEvent: InputMonitorKeyEvent) -> CapturedInputEvent? {
        guard shouldProcessEventsProvider() else {
            return nil
        }
        return routeObserverKeyDown(keyEvent)
    }

    /// Active accept tap: only consumes the configured accept keys, so the focused application
    /// never sees them when a suggestion is accepted. All other keys pass through unchanged.
    /// This tap owns acceptance because it can return `nil` for the exact key event that triggered
    /// insertion. The listen-only observer cannot do that safely.
    ///
    /// Internal so tests can verify that successful acceptance returns `nil` for the original key
    /// while declined acceptance passes that key through.
    func handleAcceptTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            CotabbyLogger.app.warning("Accept tap was disabled by system, re-enabling")
            onTapDisabled?(type == .tapDisabledByTimeout ? "timeout" : "userInput", "accept")
            // While it was off, keys went past unseen, Cotabby's own among them: a hold must not
            // go on waiting for keys that will never be counted here.
            ownKeyDownsStillToPass = 0
            replayedKeyDownsStillToPass = 0
            if let acceptTap {
                CGEvent.tapEnable(tap: acceptTap, enable: true)
                consumingTapOnSince = DispatchTime.now().uptimeNanoseconds
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            // The consuming tap has no suppression countdown of its own (the observer owns that), so
            // it recognizes Cotabby's synthetic insertion events by identity instead. Without this an
            // accept key bound to keyCode 0 (the inserter's placeholder virtualKey) would make the tap
            // swallow our own inserted text. Pass synthetic events straight through.
            if suppressionController.isSynthetic(event) {
                return letOwnKeyThrough(event)
            }

            // A later key is here and the key a fix was ready for never came through this tap
            // (it went past before the tap was made): nothing waits for that fix any longer.
            if let fixKey = keyWithFixReady, event.timestamp > fixKey, !isReplayed(event) {
                keyWithFixReady = nil
            }
            // Counted off only after this key has been dealt with below (a fix typed in its
            // place asks for its hold in there), so the count never reads zero in between.
            defer { noteReplayedKeyHasPassed(event) }

            if isConsumingTapSwitchedOff {
                return hearKeyTheAppAlreadyHas(event)
            }

            if hold(event) {
                // See `observeKeyDown`: a held key is not a heard one.
                _ = keyDownsSeenByObserver.remove(event.timestamp)
                return nil
            }

            // The panels must have heard of this key before they are asked whether it is theirs
            // (see `observeKeyDown`).
            if !keyDownsSeenByObserver.remove(event.timestamp) {
                CotabbyLogger.app.debug("A key reached the consuming tap first; handled there")
                keyDownsObservedByConsumingTap.insert(event.timestamp)
                observeKeyDown(event)
            }

            guard shouldProcessEventsProvider() else {
                return Unmanaged.passUnretained(event)
            }
            return isTakenFromTheApp(event) ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// A replayed key has had its turn at the consuming tap, so the next held key may follow.
    /// It is asked for one turn of the main queue later, not here: a pick this key claimed
    /// was queued for that same queue when the listening tap heard the key, which was before
    /// this, so it has run by then and its typing hold is counted. Waiting for the release
    /// timer instead cost 12 ms a key.
    private func noteReplayedKeyHasPassed(_ event: CGEvent) {
        guard isReplayed(event), replayedKeyDownsStillToPass > 0 else { return }
        replayedKeyDownsStillToPass = 0
        DispatchQueue.main.async { [weak self] in self?.releaseHeldTypingIfDrained() }
    }

    /// One of Cotabby's own keys at the consuming tap: passed on untouched, and counted off for a
    /// hold that is waiting to see the whole edit go past (`ownKeyDownsStillToPass`).
    private func letOwnKeyThrough(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        if ownKeyDownsStillToPass > 0 { ownKeyDownsStillToPass -= 1 }
        return Unmanaged.passUnretained(event)
    }

    /// Whether a key-down the app's handlers have heard is kept from the host: a panel took it,
    /// the accept logic took it, or a spelling fix is typed in its place. In that order, so a
    /// fix is only ever typed for a key nothing else wanted.
    private func isTakenFromTheApp(_ event: CGEvent) -> Bool {
        let keyEvent = InputMonitorKeyEvent(keyCode: keyCode(from: event), flags: event.flags)
        let decided = takeCaptureDecision(forKeyAt: event.timestamp)
        // Whatever becomes of this key, a fix that was ready in its place is not ready in place
        // of a later one (a panel may take the key, and then the fix is not asked for at all).
        defer { if keyWithFixReady == event.timestamp { keyWithFixReady = nil } }
        // A Tab that goes on to the app while a panel is up is the failure a writer sees as
        // "Tab did nothing", and the log has to say which of the ways it got past.
        if keyEvent.keyCode == 48, captureInterceptionActive, decided != .consume {
            let asked = decided.map { "\($0)" } ?? "not asked when heard"
            CotabbyLogger.app.debug("Tab with a panel up: panels \(asked), ghost text owns Tab \(isAcceptTapOwningAcceptKeys)")
        }
        switch resolveAcceptKeyDown(keyEvent, captureDecision: decided) {
        case .consume:
            return true
        case .notHandled:
            return typesFixInPlace(ofKeyAt: event.timestamp)
        case .passThrough:
            return false
        }
    }

    /// The last step for a key no panel took: if a spelling fix was ready in place of exactly
    /// this key, it is typed now and the key is Cotabby's (`fixInPlaceOfKey`). Internal so
    /// tests can drive it without a CoreGraphics event.
    func typesFixInPlace(ofKeyAt timestamp: CGEventTimestamp) -> Bool {
        guard keyWithFixReady == timestamp else { return false }
        keyWithFixReady = nil
        return fixInPlaceOfKey?.type() == true
    }

    /// Testable resolution of a keydown at the active tap: the emoji decider wins while a capture is
    /// open, otherwise the suggestion accept-key logic decides. `.notHandled` from the emoji decider
    /// means no capture is active, so the accept-key path takes over. Mirrors `handleAcceptTap`'s
    /// keydown branch without CoreGraphics event allocation.
    ///
    /// `captureDecision` is the panels' answer when it was already taken for this key (see
    /// `observeKeyDown`); without one the panels are asked here.
    func resolveAcceptKeyDown(
        _ keyEvent: InputMonitorKeyEvent, captureDecision: InputMonitorAcceptTapDecision? = nil
    ) -> InputMonitorAcceptTapDecision {
        let decision = captureDecision ?? emojiCaptureKeyDecider?(keyEvent) ?? .notHandled
        if decision != .notHandled {
            return decision
        }
        return handleAcceptKeyDown(keyEvent)
    }

    /// Testable accept-tap path for semantic key snapshots.
    ///
    /// Returning a decision instead of a CoreGraphics callback result keeps the ownership rule easy
    /// to test: a successful coordinator accept is the only path that consumes the original key.
    func handleAcceptKeyDown(_ keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision {
        guard shouldProcessEventsProvider() else {
            return .passThrough
        }

        guard let kind = acceptanceKind(for: keyEvent) else {
            return .notHandled
        }

        // Fail open. A stale accept tap with no visible suggestion should never steal the user's
        // key. When a visible overlay exists, the coordinator remains the final validator and can
        // clean up stale UI before this method passes the original key through.
        guard shouldConsumeAcceptKeyProvider() else {
            let message = "Accept tap declining to consume keyCode=\(keyEvent.keyCode): "
                + "coordinator reports no visible suggestion"
            CotabbyLogger.app.debug("\(message)")
            return .passThrough
        }

        guard let onEvent else {
            CotabbyLogger.app.debug("Accept tap declining to consume keyCode=\(keyEvent.keyCode): no event handler")
            return .passThrough
        }

        let capturedEvent = CapturedInputEvent(
            kind: kind,
            keyCode: keyEvent.keyCode,
            characters: "",
            flags: keyEvent.flags
        )
        guard onEvent(capturedEvent) else {
            CotabbyLogger.app.debug(
                "Accept tap passed keyCode=\(keyEvent.keyCode) through because coordinator declined acceptance"
            )
            return .passThrough
        }

        let eventModifiers = ShortcutModifierMask(eventFlags: keyEvent.flags)
        CotabbyLogger.app.debug(
            "Accept tap consumed keyCode=\(keyEvent.keyCode) modifiers=\(eventModifiers.rawValue)"
        )
        return .consume
    }

    private func routeObserverKeyDown(_ keyEvent: InputMonitorKeyEvent) -> CapturedInputEvent? {
        // While an emoji capture is open, the accept key must reach the observer's `onEvent` so the
        // emoji controller can commit on it. The emoji commit fires from the listen-only observer pass
        // (the accept tap only swallows the key afterward), so suppressing the accept key here — which
        // we do whenever a ghost suggestion is concurrently visible (`isAcceptTapOwningAcceptKeys`) —
        // would freeze the emoji controller out of its own commit key and route Tab to the suggestion
        // accept path instead. Excluding capture from acceptance recognition keeps the emoji picker's
        // "first look at every keystroke" invariant intact even when a suggestion overlay is showing.
        let recognizesAcceptance = isAcceptTapOwningAcceptKeys && !captureInterceptionActive
        var capturedEvent = classify(keyEvent: keyEvent, recognizesAcceptance: recognizesAcceptance)
        capturedEvent.heardAfterMilliseconds = keyEvent.heardAfterMilliseconds
        capturedEvent.isRepeat = keyEvent.isRepeat
        guard !capturedEvent.kind.isAcceptance else {
            // Acceptance is handled by the active default tap, because only that callback can
            // make insertion and "consume the original key" one atomic decision. If the active
            // tap is absent, printable accept bindings are classified as ordinary typing.
            return nil
        }

        _ = onEvent?(capturedEvent)
        return capturedEvent
    }

    private func keyCode(from event: CGEvent) -> CGKeyCode {
        CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    }

    /// Reduces a key snapshot into the smaller event categories the suggestion coordinator understands.
    private func classify(keyEvent: InputMonitorKeyEvent, recognizesAcceptance: Bool = true) -> CapturedInputEvent {
        let keyCode = keyEvent.keyCode
        let flags = keyEvent.flags

        // Normalize to just the four bits we care about — `CGEventFlags` also carries caps lock,
        // numeric pad, secondary fn, and device flags that must not influence shortcut equality.
        if recognizesAcceptance, let kind = acceptanceKind(for: keyEvent) {
            return CapturedInputEvent(kind: kind, keyCode: keyCode, characters: "", flags: flags)
        }

        // We classify events by behavior instead of raw key codes alone.
        // That keeps the prediction layer coupled to "what happened" rather than "which key fired."
        if [123, 124, 125, 126].contains(keyCode) {
            return CapturedInputEvent(kind: .navigation, keyCode: keyCode, characters: "", flags: flags)
        }

        // Backspace (51) and forward-delete (117) mutate field content. Return (36) and Keypad
        // Enter (76) intentionally fall through to the dismissal block below alongside Escape.
        // Enter often acts as navigation rather than text input (Find Bar next-match, single-line
        // form submit, chat send), and even in multi-line fields the next character typed will
        // schedule a fresh prediction anyway — regenerating on Enter itself just masks the user's
        // post-Enter action with a stale overlay.
        if [51, 117].contains(keyCode) {
            return CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: "", flags: flags)
        }

        // 53 = Escape, 36 = Return, 76 = Keypad Enter.
        if [53, 36, 76].contains(keyCode) {
            return CapturedInputEvent(kind: .dismissal, keyCode: keyCode, characters: "", flags: flags)
        }

        if flags.contains(.maskCommand) {
            let mutationShortcutKeyCodes: Set<CGKeyCode> = [0, 6, 7, 9]
            let kind: CapturedInputEvent.Kind = mutationShortcutKeyCodes.contains(keyCode) ? .shortcutMutation : .dismissal
            return CapturedInputEvent(kind: kind, keyCode: keyCode, characters: "", flags: flags)
        }

        let characters = keyEvent.characters
        if !characters.trimmingCharacters(in: .controlCharacters).isEmpty {
            return CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: characters, flags: flags)
        }

        return CapturedInputEvent(kind: .other, keyCode: keyCode, characters: characters, flags: flags)
    }

    /// True when the key matches the user's configured word-accept binding (keyCode + modifiers),
    /// using the same match the suggestion accept path uses. The emoji picker commits on this key so
    /// its commit stays consistent with accepting a suggestion word instead of hardcoding Tab/Return.
    func isWordAcceptKey(_ keyEvent: InputMonitorKeyEvent) -> Bool {
        acceptanceKind(for: keyEvent) == .acceptance
    }

    private func acceptanceKind(for keyEvent: InputMonitorKeyEvent) -> CapturedInputEvent.Kind? {
        let eventModifiers = ShortcutModifierMask(eventFlags: keyEvent.flags)

        // Read each binding once so its key code and modifiers come from the same resolution.
        let fullAccept = fullAcceptanceBindingProvider()
        let accept = acceptanceBindingProvider()

        // Full-suggestion acceptance takes priority so pressing the full-accept key doesn't
        // silently fall through to word-accept when both are assigned. The bound modifier set must
        // match exactly after normalization, so `Tab` and `Shift+Tab` remain distinct bindings.
        if keyEvent.keyCode == fullAccept.keyCode, eventModifiers == fullAccept.modifiers {
            return .fullAcceptance
        }

        if keyEvent.keyCode == accept.keyCode, eventModifiers == accept.modifiers {
            return .acceptance
        }

        return nil
    }
}

extension InputMonitor: SuggestionInputMonitoring {}
extension InputMonitor: EmojiInputIntercepting {}

private extension CapturedInputEvent.Kind {
    /// Acceptance is the one event family that must be handled by the consuming tap, not the
    /// listen-only observer. The observer can describe these keys, but it cannot stop them.
    var isAcceptance: Bool {
        self == .acceptance || self == .fullAcceptance
    }
}

private extension CGEvent {
    var unicodeString: String {
        var length: Int = 0
        keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
        guard length > 0 else {
            return ""
        }

        // Core Graphics fills a caller-provided UTF-16 buffer here, so we allocate manually and
        // then construct a Swift `String` from those code units. This is one of the common places
        // where Swift code still has to interact with C-style memory management explicitly.
        let buffer = UnsafeMutablePointer<UniChar>.allocate(capacity: length)
        defer {
            buffer.deallocate()
        }

        keyboardGetUnicodeString(maxStringLength: length, actualStringLength: &length, unicodeString: buffer)
        return String(utf16CodeUnits: buffer, count: length)
    }
}
