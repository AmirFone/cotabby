import Combine
import CoreGraphics
import Foundation
import Logging

/// File overview:
/// Orchestrates the inline `:emoji:` picker. It is a sibling to `SuggestionCoordinator`, not part of
/// it: the two interactions are orthogonal (ghost-text prediction vs. a selectable emoji panel), and
/// keeping them separate stops the suggestion state machine from growing emoji concerns.
///
/// Data flow:
/// - `observe(_:)` receives every keystroke (via `SuggestionCoordinator.emojiInputObserver`) and feeds
///   the pure `EmojiTriggerStateMachine`. It records the per-key consume decision for the decider.
/// - `decideCaptureKey(_:)` is the closure the active tap consults to swallow navigation/commit/Escape
///   keys. It returns the decision `observe(_:)` just computed for the same event.
/// - Focus snapshots reposition the panel as the caret moves and cancel capture on focus change.
/// - On commit, the literal `:query` run, as long as the keys made it, is replaced with the glyph.
@MainActor
final class EmojiPickerController {
    private var machine = EmojiTriggerStateMachine()
    /// Built on first use rather than injected ready-made: the bundled catalog decode plus index
    /// costs a few MB of resident strings, and most sessions never open the picker. The one-time
    /// build lands on the first `:` capture's first match request, which is user-paced.
    private let matcherProvider: @MainActor () -> EmojiMatcher
    private var cachedMatcher: EmojiMatcher?
    private var matcher: EmojiMatcher {
        if let cachedMatcher {
            return cachedMatcher
        }
        let built = matcherProvider()
        cachedMatcher = built
        return built
    }
    private let panel: any EmojiPickerPanelPresenting
    private let focusModel: any SuggestionFocusProviding
    private let inputMonitor: any EmojiInputIntercepting
    private let inserter: any EmojiTextInserting
    private let isEnabled: () -> Bool
    /// Live emoji-customization preferences (skin tone / gender / neutral variant), read at match time.
    private let emojiPreferences: () -> EmojiVariantPreferences
    /// Live personal usage snapshot, read at match time to rank favorites and seed the bare-`:` panel.
    /// `@MainActor`: it reads main-actor `EmojiUsageStore` state, matching where the picker runs.
    private let emojiUsage: @MainActor () -> EmojiUsageSnapshot
    /// Records a committed emoji's primary alias so future ranking and recents reflect it.
    /// `@MainActor`: it mutates main-actor `EmojiUsageStore` state.
    private let recordEmojiUsage: @MainActor (String) -> Void

    private var currentQuery = ""
    private var matches: [EmojiMatch] = []
    private var selectedIndex = 0
    private var captureFocusSequence: UInt64?
    private var lastCaretRect: CGRect?
    private var pendingDecision: PendingDecision?
    private var longPauseTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    /// Whether an emoji capture is currently open. Read by `InlineCommandCoordinator` to keep the
    /// input monitor's shared accept-tap interception in sync across the emoji and macro features.
    var isCapturing: Bool { machine.isCapturing }

    /// Invoked when capture opens or tears down, including teardown outside an `observe` pass (focus
    /// change, long pause, click-away), so the coordinator can recompute tap interception. The
    /// coordinator, not this controller, owns the input monitor's single interception flag.
    var onCaptureStateChanged: (() -> Void)?

    /// The consume decision `observe(_:)` computed for one key, read back by `decideCaptureKey(_:)`
    /// during the same event. The key code guards against a stale decision being applied to a later
    /// key if the decider is ever called without a preceding observer pass.
    private struct PendingDecision {
        let keyCode: CGKeyCode
        let consume: Bool
    }

    /// How long a capture may sit untouched before it self-cancels, so a panel never lingers if the
    /// user walks away mid-query (EMOJI.md §2.2). Generous because the user may pause to read matches.
    private static let longPauseNanoseconds: UInt64 = 8_000_000_000

    init(
        matcherProvider: @MainActor @escaping () -> EmojiMatcher,
        panel: any EmojiPickerPanelPresenting,
        focusModel: any SuggestionFocusProviding,
        inputMonitor: any EmojiInputIntercepting,
        inserter: any EmojiTextInserting,
        isEnabled: @escaping () -> Bool,
        emojiPreferences: @escaping () -> EmojiVariantPreferences,
        emojiUsage: @MainActor @escaping () -> EmojiUsageSnapshot,
        recordEmojiUsage: @MainActor @escaping (String) -> Void
    ) {
        self.matcherProvider = matcherProvider
        self.panel = panel
        self.focusModel = focusModel
        self.inputMonitor = inputMonitor
        self.inserter = inserter
        self.isEnabled = isEnabled
        self.emojiPreferences = emojiPreferences
        self.emojiUsage = emojiUsage
        self.recordEmojiUsage = recordEmojiUsage
    }

    func start() {
        // The accept-tap capture decider is owned by `InlineCommandCoordinator` (it is a single slot
        // shared with the macro feature), so this controller no longer installs it here.
        panel.onSelectIndex = { [weak self] index in
            guard let self else { return }
            self.selectedIndex = index
            self.commitSelectedMatch()
        }
        panel.onClickOutside = { [weak self] in
            self?.cancelCapture()
            self?.machine.noteCaretMoved()
        }
        focusModel.snapshotPublisher
            .sink { [weak self] snapshot in self?.handleFocusSnapshot(snapshot) }
            .store(in: &cancellables)
    }

    func stop() {
        cancelCapture()
        cancellables.removeAll()
    }

    // MARK: - Keystroke observation

    /// Drives the trigger state machine from the observer keystroke stream. Returns whether an emoji
    /// capture was involved with this key, so the suggestion coordinator can stand down. Consumption
    /// is recorded in `pendingDecision` for the active tap's decider (the listen-only observer here
    /// cannot consume).
    @discardableResult
    func observe(_ event: CapturedInputEvent) -> Bool {
        guard isEnabled() else {
            if machine.isCapturing { cancelCapture() }
            pendingDecision = nil
            return false
        }

        let wasCapturing = machine.isCapturing
        let input = triggerInput(for: event)
        let output = machine.reduce(input, selectableMatchCount: matches.count)
        applyActions(output.actions)
        // The key closed the picker and moved the caret in the app, to a place this machine
        // has not followed: an arrow with nothing to move along, a shortcut, a word deleted
        // with Option. Closing alone leaves the machine at "start of the field", and the next
        // `:`, typed in the middle of a word, opened the picker again. Only arrows with Shift
        // or Option were covered at first.
        if wasCapturing, !machine.isCapturing, Self.leavesTheCaretUnknown(input, keyCode: event.keyCode) {
            machine.noteCaretMoved()
        }

        // The feature was involved if we were capturing before this key (covers commit/cancel that
        // just returned to idle) or are capturing after it (covers the opening `:`). Computed after
        // `applyActions` so an aborted open (secure field) correctly reports uninvolved. When involved,
        // `pendingDecision` carries the consume decision for the active tap; otherwise it is cleared so
        // the decider falls through to the suggestion accept path.
        let involved = wasCapturing || machine.isCapturing
        pendingDecision = involved ? PendingDecision(keyCode: event.keyCode, consume: output.consumesKey) : nil
        return involved
    }

    /// Per-key consume decision for the active tap. Returns the decision computed by the matching
    /// observer pass, or `.notHandled` when no capture is involved so suggestion acceptance proceeds.
    func decideCaptureKey(_ keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision {
        guard let pending = pendingDecision, pending.keyCode == keyEvent.keyCode else {
            return .notHandled
        }
        pendingDecision = nil
        return pending.consume ? .consume : .passThrough
    }

    /// A shortcut, or an arrow with Shift or Option while the picker is open: that arrow selects
    /// text or jumps a word in the app. Taken as a move along the picker, the key was kept from
    /// the app and the caret stayed where it was.
    /// A click puts the caret somewhere this controller has not followed. With no picker open
    /// nothing told the trigger so, and it went on believing the character before the caret was
    /// the last one typed: a `:` typed after clicking into the middle of a word opened the picker.
    func notePointerDown() {
        if !machine.isCapturing { machine.noteCaretMoved() }
    }

    private func isTheAppsOwnKey(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        if modifiers.contains(.command) || modifiers.contains(.control) { return true }
        return isTheAppsOwnArrow(event, modifiers: modifiers)
    }

    /// Return is the one external dismissal that leaves the caret at a known place: the start
    /// of a new line, or an emptied message box.
    private static func leavesTheCaretUnknown(_ input: EmojiTriggerInput, keyCode: CGKeyCode) -> Bool {
        switch input {
        // Escape closes the picker and leaves `:query` in the field with the caret behind it.
        case .navigate, .escape: return true
        case .dismissExternally: return keyCode != 36 && keyCode != 76
        default: return false
        }
    }

    private func isTheAppsOwnArrow(_ event: CapturedInputEvent, modifiers: ShortcutModifierMask) -> Bool {
        machine.isCapturing && (modifiers.contains(.shift) || modifiers.contains(.option))
            && (123...126).contains(event.keyCode)
    }

    /// Translates a captured event into the machine's small input vocabulary. Mapping every key
    /// (even when idle) keeps the machine's boundary tracking accurate; the machine itself decides
    /// what matters in each state.
    private func triggerInput(for event: CapturedInputEvent) -> EmojiTriggerInput {
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        if isTheAppsOwnKey(event, modifiers: modifiers) {
            return .dismissExternally
        }

        // Commit only on the user's configured word-accept binding (keyCode + modifiers), matched the
        // same way the suggestion accept path matches it, so the picker stays consistent with
        // accepting a word. Checked before the keyCode switch so a rebind wins (Tab by default), and
        // so Return is no longer a commit key.
        if inputMonitor.isWordAcceptKey(InputMonitorKeyEvent(keyCode: event.keyCode, flags: event.flags)) {
            return .commitKey
        }

        switch event.keyCode {
        case 53:
            return .escape
        case 36, 76:                      // Return, Keypad Enter: dismiss and pass through, never commit
            return .dismissExternally
        // The picker is now a horizontal ribbon, so Left/Right drive the selection alongside Up/Down.
        // `.up` means "previous" and `.down` means "next" in the 1-D match list (the names predate the
        // ribbon). With no matches the state machine lets these pass through, so the caret still moves.
        case 126, 123:                    // Up, Left: previous glyph
            return .navigate(.up)
        case 125, 124:                    // Down, Right: next glyph
            return .navigate(.down)
        case 117:                         // Forward-Delete: text changed under the caret, end capture
            return .dismissExternally
        case 51:
            // Option + Backspace deletes a whole word, which the single-character query model can't
            // track, so treat it as a dismissal rather than a one-character backspace. (Command +
            // Backspace is already handled by the modifier check above.)
            return modifiers.contains(.option) ? .dismissExternally : .backspace
        default:
            break
        }

        let characters = event.characters
        if characters.count == 1, let character = characters.first, !character.isNewline {
            return .character(character)
        }
        // Empty or multi-character keydowns (dead keys, IME) only matter as a cancel while capturing.
        return .dismissExternally
    }

    private func applyActions(_ actions: [EmojiTriggerAction]) {
        for action in actions {
            switch action {
            case let .open(query):
                beginCapture(query: query)
            case let .updateQuery(query):
                updateQuery(query)
            case let .moveSelection(move):
                moveSelection(move)
            case let .commit(mode):
                commit(mode)
            case .cancel:
                cancelCapture()
            }
        }
    }

    // MARK: - Capture lifecycle

    private func beginCapture(query: String) {
        guard canTrigger(), let context = focusModel.snapshot.context else {
            // A `:` opened the trigger but the field is unsupported/secure or its AX context has not
            // resolved yet (AX is eventually consistent right after a focus change). Aborting here
            // looks to the user like "the picker did nothing on the first try"; log it so that
            // first-keystroke failure is distinguishable from a commit-path failure.
            CotabbyLogger.suggestion.debug("emoji capture aborted at open: no triggerable focus context")
            machine.reset()
            return
        }
        captureFocusSequence = context.focusChangeSequence
        lastCaretRect = context.caretRect
        refreshMatches(query: query)
        // A bare ":" opens with an empty query and immediately shows the user's recents/popular set.
        presentPanel()
        armLongPauseTimer()
        onCaptureStateChanged?()
        CotabbyLogger.suggestion.debug("emoji capture opened query=\"\(query)\" matches=\(matches.count)")
    }

    private func updateQuery(_ query: String) {
        guard machine.isCapturing else { return }
        refreshMatches(query: query)
        // Reposition because the match count (and therefore the panel height) may have changed.
        presentPanel()
        armLongPauseTimer()
    }

    private func moveSelection(_ move: EmojiSelectionMove) {
        guard !matches.isEmpty else { return }
        switch move {
        case .up:
            selectedIndex = (selectedIndex - 1 + matches.count) % matches.count
        case .down:
            selectedIndex = (selectedIndex + 1) % matches.count
        }
        panel.setSelectedIndex(selectedIndex)
        armLongPauseTimer()
    }

    private func commit(_ mode: EmojiCommitMode) {
        switch mode {
        case .key:
            commitSelectedMatch()
        case .closingColon:
            commitClosingColon()
        }
    }

    /// Mode A: a consumed Tab/Return, or a row click. The field holds `:query`, so delete that run and
    /// insert the highlighted glyph.
    private func commitSelectedMatch() {
        guard selectedIndex >= 0, selectedIndex < matches.count else {
            CotabbyLogger.suggestion.debug("emoji commit (key) skipped: no selectable match query=\"\(currentQuery)\"")
            cancelCapture()
            return
        }
        let selected = matches[selectedIndex]
        let glyph = selected.glyph
        let fallback = currentQuery.utf16.count + 1   // ":" + query
        recordUsage(for: selected)
        CotabbyLogger.suggestion.debug("emoji commit (key) glyph=\(glyph) query=\"\(currentQuery)\"")
        teardownCapture()
        scheduleReplaceEmojiQuery(with: glyph, typedUTF16: fallback)
    }

    /// Mode B: the passed-through closing `:`. The field will hold `:query:` once the colon lands, so
    /// defer one runloop tick, then measure and replace the whole run (EMOJI.md §3.2, §5.5).
    private func commitClosingColon() {
        let query = currentQuery
        let match = bestMatchForClosingColon(query: query)
        let fallback = query.utf16.count + 2   // ":" + query + ":"
        teardownCapture()
        guard let match else { return }   // no match: leave the literal ":query:" untouched
        recordUsage(for: match)
        scheduleReplaceEmojiQuery(with: match.glyph, typedUTF16: fallback)
    }

    /// Records a committed emoji against the user's usage history, keyed by its base primary alias so
    /// the signal is stable across skin-tone and gender variants.
    private func recordUsage(for match: EmojiMatch) {
        guard let alias = match.entry.aliases.first else { return }
        recordEmojiUsage(alias)
    }

    private func cancelCapture() {
        teardownCapture()
    }

    private func teardownCapture() {
        let wasCapturing = machine.isCapturing
        machine.reset()
        matches = []
        selectedIndex = 0
        currentQuery = ""
        captureFocusSequence = nil
        lastCaretRect = nil
        pendingDecision = nil
        longPauseTask?.cancel()
        longPauseTask = nil
        panel.hide()
        // Notify the coordinator so it drops the input monitor's interception when no capture remains.
        if wasCapturing {
            onCaptureStateChanged?()
        }
    }

    // MARK: - Matching and presentation

    private func refreshMatches(query: String) {
        currentQuery = query
        let usage = emojiUsage()
        // A bare ":" (empty query) shows the user's recents, padded with popular emoji, instead of
        // nothing; a typed query runs the ranked search with the same personal usage signal.
        let base = query.isEmpty
            ? matcher.recents(usage: usage)
            : matcher.matches(for: query, usage: usage)
        matches = EmojiVariantResolver.resolve(base, preferences: emojiPreferences())
        selectedIndex = 0
    }

    private func presentPanel() {
        let caretRect = lastCaretRect ?? focusModel.snapshot.context?.caretRect ?? .zero
        panel.show(
            query: currentQuery,
            matches: matches,
            selectedIndex: selectedIndex,
            caretRect: caretRect
        )
    }

    private func bestMatchForClosingColon(query: String) -> EmojiMatch? {
        let lowercased = query.lowercased()
        let results = EmojiVariantResolver.resolve(
            matcher.matches(for: query, usage: emojiUsage()),
            preferences: emojiPreferences()
        )
        if let exact = results.first(where: { $0.entry.aliases.contains(lowercased) }) {
            return exact
        }
        return results.first
    }

    /// Posts the delete+glyph replace on the next runloop tick. Both commit modes defer through here
    /// so the synthetic events are never posted re-entrantly from inside the keystroke's own tap
    /// callback (EMOJI.md §4.4, §5.5). Posting them synchronously from the observer pass was the
    /// source of the flaky "panel vanished but no emoji landed" Enter/Tab commits; deferring also
    /// keeps the replace out of the tap callback.
    private func scheduleReplaceEmojiQuery(with glyph: String, typedUTF16: Int) {
        DispatchQueue.main.async { [weak self] in
            self?.replaceEmojiQuery(with: glyph, typedUTF16: typedUTF16)
        }
    }

    /// Deletes the `:query` run and types the glyph. The run's length is the one counted from the
    /// keys (`typedUTF16`), never one measured in the field. The field as last read can be behind
    /// the keys in either direction, in a chat or browser window by a third of a second: still
    /// without the last letters (a count from it left the opening colon in front of the emoji),
    /// still with letters since deleted, or still showing the run of the emoji picked just before
    /// (a count from either took the text in front of the colon too). The keys are never behind.
    private func replaceEmojiQuery(with glyph: String, typedUTF16 deleteCount: Int) {
        CotabbyLogger.suggestion.debug("emoji replace glyph=\(glyph) deleteUTF16=\(deleteCount)")
        _ = inserter.replace(deletingUTF16Count: deleteCount, with: glyph)
        // Let the focus pipeline re-read the field so any pending suggestion uses the post-insertion
        // text instead of the stale `:query` we just removed.
        focusModel.refreshNow()
    }

    // MARK: - Focus and gating

    private func canTrigger() -> Bool {
        let snapshot = focusModel.snapshot
        guard case .supported = snapshot.capability else { return false }
        guard let context = snapshot.context, !context.isSecure else { return false }
        return true
    }

    private func handleFocusSnapshot(_ snapshot: FocusSnapshot) {
        guard machine.isCapturing else { return }
        guard let context = snapshot.context,
              !context.isSecure,
              context.focusChangeSequence == captureFocusSequence else {
            // The field changed (or went secure) under an open capture. This is the other common
            // "panel vanished mid-query" cause, so record it distinctly from a user cancel.
            CotabbyLogger.suggestion.debug("emoji capture cancelled: focus changed during capture")
            cancelCapture()
            return
        }
        // Follow the caret as the user types the query.
        lastCaretRect = context.caretRect
        panel.show(
            query: currentQuery,
            matches: matches,
            selectedIndex: selectedIndex,
            caretRect: context.caretRect
        )
    }

    private func armLongPauseTimer() {
        longPauseTask?.cancel()
        longPauseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: EmojiPickerController.longPauseNanoseconds)
            guard !Task.isCancelled else { return }
            self?.cancelCapture()
        }
    }
}
