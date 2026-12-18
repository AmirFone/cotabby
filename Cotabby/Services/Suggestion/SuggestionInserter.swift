import AppKit
import ApplicationServices
import Foundation
import Logging

/// File overview:
/// Commits accepted suggestions back into the host app by synthesizing Unicode keyboard events.
/// This keeps acceptance simple and app-agnostic, while pairing with suppression to avoid loops.
///
/// `insert(_:)` types a continuation. `replace(deletingUTF16Count:with:)` first deletes a run of
/// already-typed characters (the `:query` the user typed before the emoji picker) and then types the
/// replacement, which the emoji picker uses to swap `:smile` for its glyph.
@MainActor
final class SuggestionInserter {
    private let suppressionController: InputSuppressionController

    private(set) var lastErrorMessage: String?

    /// Reads whether a composing IME (Japanese kana, Chinese pinyin, Korean hangul, ...) is currently
    /// active. Wired to `KeyboardInputSourceMonitor` in `CotabbyAppEnvironment`. When true, `insert(_:)`
    /// commits through an IME-safe channel (Accessibility write, then clipboard paste) instead of a
    /// synthetic keystroke, which an active input method would otherwise re-absorb into composition so
    /// the accept silently fails. Defaults to "no IME" so tests and previews need no wiring.
    var isComposingIMEActiveProvider: @MainActor () -> Bool = { false }

    /// Called just before an edit is posted as keys, with the number of key-downs the edit is
    /// made of. Wired to `InputMonitor.holdTypingWhileEditsDrain` in `CotabbyAppEnvironment`, so
    /// a key the writer presses while the edit is going out cannot land in front of it or
    /// between its backspaces. The count lets the monitor hold typing until it has seen every
    /// one of those keys go past, instead of for as long as posting them was expected to take.
    ///
    /// Also for an edit that only adds text. A picked word is typed a moment after its Tab
    /// (the field is read first, and that read can take a third of a second in a busy app),
    /// and a letter pressed in that moment is already waiting at the tap: without the hold it
    /// went to the app first and the rest of the word landed behind it (`th`, Tab, `w` gave
    /// `thwat`). Only edits that deleted asked for the hold, which covered nearly every pick
    /// until picks stopped deleting.
    var onWillPostEdit: (@MainActor (_ ownKeyDowns: Int) -> Void)?

    /// Posts the edit's events. A seam for tests, which must not type into whatever app is in
    /// front of the machine that runs them.
    var postEvents: ([CGEvent]) -> Void = { SyntheticEventPoster.post($0) }

    /// In-flight state for the opt-in paste path. The user's real clipboard is snapshotted once and
    /// restored after the paste lands. While a restore is pending, a second paste must NOT re-snapshot
    /// (the pasteboard then holds OUR completion, which would leak back to the user), so overlapping
    /// pastes coalesce onto this single saved clipboard and reschedule the one pending restore.
    private var pendingPasteboardRestore: DispatchWorkItem?
    private var savedClipboardForRestore: [[NSPasteboard.PasteboardType: Data]]?

    /// Paste menu items located by `AXHelper.pasteMenuItem(forApplicationPID:)`, cached per app so
    /// repeat accepts skip the menu-bar walk. A cached item is validated by its `AXPress` result;
    /// a failure (menu rebuilt, app quit) evicts and re-walks once.
    private var cachedPasteMenuItems: [pid_t: AXUIElement] = [:]

    /// Virtual key code for Delete/Backspace. Each posted pair is one press of the key, and what one
    /// press deletes is the host's choice: a whole emoji, however many UTF-16 units it is, but in
    /// some hosts only the accent of a decomposed letter (see `BackspaceKeyCount`). For plain ASCII,
    /// like the picker's literal `:query` run, a press, a character and a UTF-16 unit are the same.
    private static let backspaceKeyCode: CGKeyCode = 0x33
    /// The modifiers that turn a posted Backspace or character into something else. Shift is
    /// left out: Shift+Backspace deletes one character like Backspace, and the typed text is
    /// set on the event itself.
    private static let modifiersThatChangeAKey: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
    /// The modifiers down on the keyboard right now. A property so tests can hold one down.
    var heldModifiers: @MainActor () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) }

    /// Virtual key code for the `V` key, used to synthesize Cmd-V in the paste insertion path.
    private static let vKeyCode: CGKeyCode = 0x09

    /// UserDefaults key (no UI) that routes long or multi-line completions through a clipboard paste
    /// instead of a synthetic Unicode keystroke. Default-off: paste touches the user's clipboard and
    /// its restore timing needs on-device validation, so it stays a hidden dogfood toggle until then.
    /// Not private, so Reset All Settings can name it (`SuggestionSettingsStore.settingsKeysOwnedElsewhere`).
    static let pasteInsertionDefaultsKey = "cotabbyPasteInsertionEnabled"
    private static var isPasteInsertionEnabled: Bool {
        UserDefaults.standard.bool(forKey: pasteInsertionDefaultsKey)
    }

    /// How long to leave the completion on the pasteboard before restoring the user's clipboard. Long
    /// enough for the host to service Cmd-V (a busy Chromium page can take a couple hundred ms),
    /// short enough that the user's clipboard is theirs again almost immediately. Catalogued in
    /// `docs/POLLING_AND_DELAYS.md`; tune on device.
    private static let pasteboardRestoreDelay: TimeInterval = 0.3

    init(suppressionController: InputSuppressionController) {
        self.suppressionController = suppressionController
    }

    /// Posts a Unicode keydown/keyup pair for the accepted suggestion and reports any insertion failure.
    func insert(_ suggestion: String) -> Bool {
        let normalized = suggestion.replacingOccurrences(of: "\r", with: "")
        guard !normalized.isEmpty else {
            lastErrorMessage = "Suggestion was empty."
            CotabbyLogger.suggestion.warning("Insertion skipped: suggestion was empty after normalization")
            return false
        }

        // A composing IME (Japanese kana, Chinese pinyin, Korean hangul, ...) is active. A synthetic
        // Unicode keystroke would be re-absorbed into composition by the input method (the placeholder
        // keycode-0 event re-enters the IME) instead of landing as literal text, so the accepted
        // suggestion never commits and the session desyncs against the live field, which surfaced as
        // "Tab regenerates instead of accepting" for Japanese users. Commit via a clipboard paste:
        // Cmd-V is a command shortcut the app services directly, so the input method never touches it.
        // (An Accessibility `AXSelectedText` write was tried first and rejected: Chromium contenteditable
        // accepts the set, reports `.success`, then silently no-ops, so the text never lands and the
        // session desyncs exactly as before. Paste actually inserts there.) The clipboard is snapshotted
        // and restored around the paste; only the last-resort keystroke below can still be swallowed.
        if isComposingIMEActiveProvider() {
            if insertViaPaste(normalized) {
                lastErrorMessage = nil
                CotabbyLogger.suggestion.debug("Inserted \(normalized.count) characters via paste (IME active)")
                return true
            }
            let fallbackMessage = "IME-safe paste failed for \(normalized.count) characters; "
                + "falling back to a synthetic keystroke the input method may swallow"
            CotabbyLogger.suggestion.warning("\(fallbackMessage)")
        }

        // Paste path (opt-in): a long or multi-line completion is steadier as a clipboard paste in
        // apps that mishandle a big synthetic Unicode string. On any failure we fall through to the
        // reliable keystroke path below, so paste is never worse than the default keystroke insert.
        if InsertionStrategySelector.strategy(
            forChunk: normalized,
            pasteEnabled: Self.isPasteInsertionEnabled
        ) == .paste, insertViaPaste(normalized) {
            lastErrorMessage = nil
            CotabbyLogger.suggestion.debug("Inserted \(normalized.count) characters via clipboard paste")
            return true
        }

        guard let keyDownEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let keyUpEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
            lastErrorMessage = "Unable to create a synthetic keyboard event."
            CotabbyLogger.suggestion.error("Failed to create synthetic keyboard events for insertion")
            return false
        }

        let utf16CodeUnits = Array(normalized.utf16)
        suppressionController.registerSyntheticInsertion(expectedKeyDownCount: 1)
        // Tag the synthetic events so both taps ignore them by identity. The observer also has a
        // countdown, but the consuming accept tap relies on this marker because these events arrive
        // with the placeholder `virtualKey: 0`, which would otherwise match an accept key bound to
        // keyCode 0.
        suppressionController.markSynthetic(keyDownEvent)
        suppressionController.markSynthetic(keyUpEvent)
        keyDownEvent.keyboardSetUnicodeString(stringLength: utf16CodeUnits.count, unicodeString: utf16CodeUnits)
        keyUpEvent.keyboardSetUnicodeString(stringLength: utf16CodeUnits.count, unicodeString: utf16CodeUnits)
        onWillPostEdit?(1)
        postEvents([keyDownEvent, keyUpEvent])
        lastErrorMessage = nil
        CotabbyLogger.suggestion.debug("Inserted \(normalized.count) characters via synthetic keystroke")
        return true
    }

    /// Presses Backspace `deletingUTF16Count` times, then types `text`. Used by the emoji picker to
    /// replace the literal `:query` (or `:query:`) run with the chosen glyph, and by every spelling
    /// fix.
    ///
    /// The parameter is a number of key presses. Its name dates from callers whose runs are ASCII,
    /// where presses and UTF-16 units agree. A caller deleting text the writer typed must not pass a
    /// UTF-16 length: it gets the count from `BackspaceKeyCount`, as the replacement planners do.
    ///
    /// All synthetic events are built first, then registered for suppression in a single call, then
    /// posted. Building before registering means a failed event allocation never leaves a phantom
    /// suppression token that would swallow the user's next real keystroke. Registering the whole
    /// burst once means every backspace and the insertion keydown fall inside one suppression window,
    /// so none of our own deletes are re-observed as user typing.
    func replace(deletingUTF16Count: Int, with text: String) -> Bool {
        let plan = SyntheticReplacePlanner.plan(deletingUTF16Count: deletingUTF16Count, text: text)
        guard !plan.isNoop else {
            lastErrorMessage = nil
            return true
        }
        // Never overlap deleting edits: the caller planned against text that an in-flight edit is still
        // changing, so its backspace count would land on the wrong characters.
        guard SyntheticEventPoster.secondsUntilSettled == 0 else {
            lastErrorMessage = "Another edit is still being applied."
            CotabbyLogger.suggestion.debug("Replace refused: a previous synthetic edit is still settling")
            return false
        }

        // macOS merges the modifiers held on the real keyboard into posted key events. With
        // Command, Control or Option down, the Backspaces of this edit would reach the app as
        // "delete the line" or "delete the word" and the text as a shortcut. Picks wait for the
        // release before they get here (`ModifierRelease`); an automatic fix has no time to wait
        // (the writer's next key is milliseconds away), so it is not made at all. A word left
        // unfixed is a smaller loss than a deleted line.
        guard heldModifiers().isDisjoint(with: Self.modifiersThatChangeAKey) else {
            lastErrorMessage = "A modifier key is held down."
            CotabbyLogger.suggestion.debug("Replace refused: Command, Control or Option is held down")
            return false
        }

        // An input method that composes (kana, pinyin, hangul) takes typed text into its own
        // composition, the word of this edit included, so the letters deleted here would not be
        // replaced by what the writer picked. `insert` has paste to fall back on; a delete and
        // replace has nothing as safe, so the edit is not made.
        guard !isComposingIMEActiveProvider() else {
            lastErrorMessage = "An input method is composing."
            CotabbyLogger.suggestion.debug("Replace refused: an input method is composing")
            return false
        }

        var events: [CGEvent] = []
        events.reserveCapacity(plan.backspaceCount * 2 + 2)

        for _ in 0..<plan.backspaceCount {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: Self.backspaceKeyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: Self.backspaceKeyCode, keyDown: false) else {
                lastErrorMessage = "Unable to create a synthetic delete event."
                CotabbyLogger.suggestion.error("Replace failed: could not create delete events")
                return false
            }
            events.append(down)
            events.append(up)
        }

        if !plan.insertUTF16.isEmpty {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                lastErrorMessage = "Unable to create a synthetic keyboard event."
                CotabbyLogger.suggestion.error("Replace failed: could not create insertion events")
                return false
            }
            down.keyboardSetUnicodeString(stringLength: plan.insertUTF16.count, unicodeString: plan.insertUTF16)
            up.keyboardSetUnicodeString(stringLength: plan.insertUTF16.count, unicodeString: plan.insertUTF16)
            events.append(down)
            events.append(up)
        }

        // Tag every synthetic event so the consuming accept tap ignores them by identity, the same way
        // `insert(_:)` does. The insertion event uses the placeholder `virtualKey: 0`, which would
        // otherwise match an accept key bound to keyCode 0 and make the tap swallow our own glyph.
        for event in events {
            suppressionController.markSynthetic(event)
        }
        suppressionController.registerSyntheticInsertion(expectedKeyDownCount: plan.totalKeyDownCount)
        if plan.backspaceCount > 0 {
            onWillPostEdit?(plan.totalKeyDownCount)
        }
        postEvents(events)

        lastErrorMessage = nil
        CotabbyLogger.suggestion.debug(
            "Replaced \(plan.backspaceCount) unit(s) with \(plan.insertUTF16.count)-unit text via synthetic keystrokes"
        )
        return true
    }

    /// Commits `text` by placing it on the pasteboard and synthesizing Cmd-V, then restoring the
    /// user's clipboard shortly after. Returns false (having already restored the clipboard) if any
    /// synthetic event could not be created, so the caller falls back to keystroke insertion. The
    /// Cmd-V is tagged synthetic the same way `insert(_:)` tags its keydown so the consuming tap
    /// ignores it.
    private func insertViaPaste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        // Snapshot the user's clipboard only when no restore is already pending. If one is (an
        // overlapping paste), the pasteboard currently holds our previous completion, so re-snapshotting
        // would save that and leak it back to the user; reuse the already-saved real clipboard.
        if pendingPasteboardRestore == nil {
            savedClipboardForRestore = Self.snapshotPasteboard(pasteboard)
        }
        let saved = savedClipboardForRestore ?? []

        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            pendingPasteboardRestore?.cancel()
            Self.restorePasteboard(saved, to: pasteboard)
            clearPendingPasteboardRestore()
            return false
        }
        let expectedChangeCount = pasteboard.changeCount

        // Preferred trigger: press the host's real Edit > Paste menu item via Accessibility. No key
        // event exists, so neither an active IME nor the HID modifier state machine can interfere.
        // Synthetic Cmd-V is the fallback, and it has a real failure mode this path avoids: observed
        // on-device, Cmd-V posted source-nil at the HID tap had its Command flag stripped (only Tab is
        // physically down during an accept), and re-posting at the annotated session tap with a
        // session source still never pasted in Chrome. The menu press drives the same paste command
        // those key events would have reached, one IPC hop earlier.
        if pressPasteMenuItem() {
            CotabbyLogger.suggestion.debug("Paste committed via Edit > Paste menu press")
        } else {
            // Fallback synthetic Cmd-V: session source + annotated session tap so the event's own
            // `.maskCommand` flag survives (the HID tap merges flags with live hardware state). The
            // suppression filter keeps the physically held accept key from interleaving during the post.
            let source = CGEventSource(stateID: .combinedSessionState)
            source?.setLocalEventsFilterDuringSuppressionState(
                [.permitLocalMouseEvents, .permitSystemDefinedEvents],
                state: .eventSuppressionStateSuppressionInterval
            )
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: Self.vKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: Self.vKeyCode, keyDown: false) else {
                pendingPasteboardRestore?.cancel()
                Self.restorePasteboard(saved, to: pasteboard)
                clearPendingPasteboardRestore()
                return false
            }
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            suppressionController.markSynthetic(keyDown)
            suppressionController.markSynthetic(keyUp)
            suppressionController.registerSyntheticInsertion(expectedKeyDownCount: 1)
            keyDown.post(tap: .cgAnnotatedSessionEventTap)
            keyUp.post(tap: .cgAnnotatedSessionEventTap)
            CotabbyLogger.suggestion.debug("Paste committed via synthetic Cmd-V (no Paste menu item found)")
        }

        // Give the host time to service Cmd-V, then hand the clipboard back, but only if our completion
        // is still the thing on it. If the user copied something during the window, `changeCount`
        // advanced and we leave their new clipboard alone. An overlapping paste cancels this restore
        // and reschedules one for the same saved clipboard.
        pendingPasteboardRestore?.cancel()
        let restore = DispatchWorkItem { [weak self] in
            if NSPasteboard.general.changeCount == expectedChangeCount {
                Self.restorePasteboard(saved, to: NSPasteboard.general)
            }
            self?.clearPendingPasteboardRestore()
        }
        pendingPasteboardRestore = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pasteboardRestoreDelay, execute: restore)
        return true
    }

    /// Presses the focused app's Edit > Paste menu item via Accessibility. The owning app is resolved
    /// from the focused element (not the frontmost app) so accessory panels that hold focus without
    /// frontmost status still target the right process. The located item is cached per pid; a cached
    /// press that fails (menu rebuilt, app relaunched into the same pid) evicts and re-walks once.
    private func pressPasteMenuItem() -> Bool {
        guard let focusedElement = AXHelper.focusedElement(),
              let application = AXHelper.owningApplication(of: focusedElement) else {
            return false
        }
        let pid = application.processIdentifier
        if let cached = cachedPasteMenuItems[pid] {
            if AXUIElementPerformAction(cached, kAXPressAction as CFString) == .success {
                return true
            }
            cachedPasteMenuItems[pid] = nil
        }
        guard let item = AXHelper.pasteMenuItem(forApplicationPID: pid),
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            return false
        }
        cachedPasteMenuItems[pid] = item
        return true
    }

    /// Clears the in-flight paste-restore bookkeeping once a restore has run (or been abandoned on a
    /// failure path), so the next paste snapshots the user's real clipboard afresh.
    private func clearPendingPasteboardRestore() {
        pendingPasteboardRestore = nil
        savedClipboardForRestore = nil
    }

    /// Captures every representation of every pasteboard item so the user's clipboard can be restored
    /// exactly, not just its plain-text form.
    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var representations: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types where item.data(forType: type) != nil {
                representations[type] = item.data(forType: type)
            }
            return representations
        }
    }

    private static func restorePasteboard(
        _ snapshot: [[NSPasteboard.PasteboardType: Data]],
        to pasteboard: NSPasteboard
    ) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        let items = snapshot.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in representations {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}

/// The synthetic key plan for a replace operation, kept pure so the accounting (how many backspaces,
/// how many suppression tokens) is unit testable without allocating CoreGraphics events. App-hosted
/// macOS tests can crash in CGEvent allocation/teardown, so the value-level math lives here.
struct SyntheticReplacePlan: Equatable {
    let backspaceCount: Int
    let insertUTF16: [UInt16]

    /// Number of keydown events the observer tap will see, and therefore the number of suppression
    /// tokens to arm. The Unicode insertion is a single keydown regardless of how many UTF-16 units
    /// it carries; keyups are a different event type and are not counted.
    var totalKeyDownCount: Int {
        backspaceCount + (insertUTF16.isEmpty ? 0 : 1)
    }

    var isNoop: Bool {
        backspaceCount == 0 && insertUTF16.isEmpty
    }
}

enum SyntheticReplacePlanner {
    static func plan(deletingUTF16Count: Int, text: String) -> SyntheticReplacePlan {
        let normalized = text.replacingOccurrences(of: "\r", with: "")
        return SyntheticReplacePlan(
            backspaceCount: max(deletingUTF16Count, 0),
            insertUTF16: Array(normalized.utf16)
        )
    }
}

extension SuggestionInserter: SuggestionInserting {}
extension SuggestionInserter: EmojiTextInserting {}

/// Posts synthetic key events in order on one serial queue, pausing briefly after each key.
///
/// Hosts drop keys posted in an unpaced burst. Measured in TextEdit with a fresh document: back-to-back
/// keys were lost entirely, 1 ms apart some were still dropped at random (`dont ` → `don`), and 3 ms
/// apart every key landed. 4 ms leaves margin: a word fix (about 5 keys) takes 20 ms, the longest
/// allowed sentence rewrite (120 keys) about half a second, all on a background queue so the main
/// thread stays free. Routing every synthetic key through the same queue keeps a replace and a
/// following insert in order.
/// Types the writer's own keys back in after `InputMonitor` held them during a deleting edit.
///
/// Separate from `SyntheticEventPoster` on purpose: that one keeps the clock for "Cotabby's own keys
/// are still going out", which other code reads to tell the app's edits from the writer's. These
/// keys are the writer's. They carry `InputMonitor.replayedEventUserData` (set when they were
/// held), are paced the same way, and each gets a matching key-up, because the taps only ever see
/// key-downs and the original key-up went to the host long ago.
///
/// Each key goes out as a new event made here, not as the held event itself. A held event that
/// another program had posted (typing driven by a tool, a remote keyboard) lost the replay marker
/// when it was posted again: the taps took every replayed key for a new one and held it once
/// more, and on screen the same twelve keys went round for twenty seconds without landing. An
/// event made in this process keeps its marker, as every edit Cotabby types does.
nonisolated enum HeldKeyReplayer {
    private static let queue = DispatchQueue(label: "com.cotabby.held-keys", qos: .userInteractive)

    private struct Batch: @unchecked Sendable {
        let keyDowns: [CGEvent]
    }

    /// Posts the held key-downs in order, then calls `completion` on the main actor.
    static func post(_ keyDowns: [CGEvent], completion: @escaping @MainActor () -> Void) {
        let batch = Batch(keyDowns: keyDowns)
        queue.async {
            for held in batch.keyDowns {
                guard let keyDown = replay(of: held) else { continue }
                keyDown.post(tap: .cghidEventTap)
                let keyCode = CGKeyCode(keyDown.getIntegerValueField(.keyboardEventKeycode))
                if let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) {
                    keyUp.flags = keyDown.flags
                    keyUp.setIntegerValueField(.eventSourceUserData, value: InputMonitor.replayedEventUserData)
                    keyUp.post(tap: .cghidEventTap)
                }
                usleep(SyntheticEventPoster.gapAfterKeyUpMicroseconds)
            }
            DispatchQueue.main.async { completion() }
        }
    }

    /// A new key-down that types what `held` typed: its key, its modifiers, its text, and the
    /// replay marker. The text is set as well as the key, so a key typed under another keyboard
    /// layout than the one in use now still types the same character.
    static func replay(of held: CGEvent) -> CGEvent? {
        let keyCode = CGKeyCode(held.getIntegerValueField(.keyboardEventKeycode))
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true) else { return nil }
        keyDown.flags = held.flags
        keyDown.setIntegerValueField(.keyboardEventAutorepeat, value: held.getIntegerValueField(.keyboardEventAutorepeat))
        var length = 0
        var characters = [UniChar](repeating: 0, count: 16)
        held.keyboardGetUnicodeString(maxStringLength: characters.count, actualStringLength: &length, unicodeString: &characters)
        if length > 0 { keyDown.keyboardSetUnicodeString(stringLength: length, unicodeString: characters) }
        keyDown.setIntegerValueField(.eventSourceUserData, value: InputMonitor.replayedEventUserData)
        return keyDown
    }
}

nonisolated enum SyntheticEventPoster {
    static let gapAfterKeyUpMicroseconds: UInt32 = 4_000

    private static let queue = DispatchQueue(label: "com.cotabby.synthetic-events", qos: .userInteractive)
    private static let lock = NSLock()
    /// Guarded by `lock`: when the last queued key will have been posted, and whether a batch is
    /// still with the queue (see `SyntheticKeyDrainClock` for why an estimate alone is not enough).
    /// Starts at "long ago", and not at the moment this is first asked: nothing has been
    /// posted yet then, and a first question answered with "keys were posted just now" made the
    /// first edit after launch wait a tenth of a second for keys that never existed.
    nonisolated(unsafe) private static var clock = SyntheticKeyDrainClock()
    private static var gapNanoseconds: UInt64 { UInt64(gapAfterKeyUpMicroseconds) * 1_000 }
    private static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    private struct Batch: @unchecked Sendable {
        let events: [CGEvent]
    }

    /// How long after the last key the host is given to process it before its text is trusted again.
    static let settleSeconds: TimeInterval = 0.1

    /// Seconds until Cotabby's own keys have been posted and the host has had time to apply them.
    /// Reading the field before then sees a half-applied edit; starting another deleting edit then
    /// would count backspaces against the wrong text.
    static var secondsUntilSettled: TimeInterval {
        let (untilDrained, sinceDrained) = lock.withLock {
            let now = Self.now
            return (
                clock.nanosecondsUntilDrained(at: now, whilePostingAtLeast: gapNanoseconds),
                clock.nanosecondsSinceDrained(at: now)
            )
        }
        guard untilDrained == 0 else { return Double(untilDrained) / 1_000_000_000 + settleSeconds }
        return max(0, settleSeconds - Double(sinceDrained) / 1_000_000_000)
    }

    /// Seconds until every queued key has been posted. Anything that would disturb key delivery
    /// (tearing down an event tap the keys pass through) must wait at least this long.
    static var secondsUntilDrained: TimeInterval {
        let remaining = lock.withLock {
            clock.nanosecondsUntilDrained(at: now, whilePostingAtLeast: gapNanoseconds)
        }
        return Double(remaining) / 1_000_000_000
    }

    /// Seconds since Cotabby's last queued key was posted (0 while keys are still going out), so
    /// learning code can tell the writer's own edits from the app's.
    static var secondsSinceDrained: TimeInterval {
        Double(lock.withLock { clock.nanosecondsSinceDrained(at: now) }) / 1_000_000_000
    }

    /// `events` alternate key-down / key-up; the pause follows each key-up.
    static func post(_ events: [CGEvent]) {
        let batch = Batch(events: events)
        let duration = UInt64(events.count / 2) * UInt64(gapAfterKeyUpMicroseconds) * 1_000
        lock.withLock { clock.willPost(lastingNanoseconds: duration, at: now) }
        queue.async {
            for (index, event) in batch.events.enumerated() {
                event.post(tap: .cghidEventTap)
                if index % 2 == 1, index < batch.events.count - 1 {
                    usleep(gapAfterKeyUpMicroseconds)
                }
            }
            // Reported from the queue itself: only here is it known that the keys are out. The
            // queue may have started late or slept long, and the estimate cannot know.
            lock.withLock { clock.didPost(at: now) }
        }
    }
}
