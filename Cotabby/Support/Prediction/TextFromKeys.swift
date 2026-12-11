import Foundation

/// File overview:
/// The text before the caret as the writer's keys say it must be, kept next to what the field
/// itself reports.
///
/// Why this exists: a host tells Accessibility about a key some time after it was typed, 30 to
/// 400 ms in Electron and Chromium apps, often longer than the gap to the next key. A read of the
/// field in that time is true and old. Three things went wrong by taking such a read for the text
/// now: a pick counted its backspaces against letters the field had already moved past, the strip
/// was put back to a word the writer had finished, and the spelling check looked at the middle of
/// a burst and never at its end.
///
/// So the keys are followed themselves. `text` is the last read with every key since applied, and
/// `earlier` is each state the text passed through on the way. A read can then be placed exactly:
/// it is the text now (`holds`), or one of those earlier states, which is a host that is behind
/// (`isEarlierState`), or neither, which is a field that something other than these keys changed
/// and that has to be believed.
///
/// Why the states are remembered instead of comparing prefixes: "the read is the expected text
/// without its last few characters" is also true of a field where the writer deleted those
/// characters by some means no key showed, and "with a few more" is true after text was accepted
/// into it. A remembered state is only ever a text this field really held a moment ago.
///
/// Pure and small. `WordPredictionController` owns one per focused field, tells it what each key
/// does, and asks it before believing a read.
nonisolated struct TextFromKeys: Equatable, Sendable {
    /// The text before the caret by now; nil when a key was seen whose effect the key alone does
    /// not tell (an arrow, a shortcut, composed input), until the field is read again.
    private(set) var text: String?
    /// The ends of the states the text passed through since the last read, oldest first.
    private var earlier: [String] = []
    /// While `text` is unknown: what the keys have typed since it became so. The text is then
    /// "something, and then these characters", which is enough to tell a read that has caught
    /// up with the keys from one that has not (`isShortOfTheKeys`).
    private var typedSinceUnknown = ""
    /// While `text` is unknown: a Delete went past everything typed since, into text nobody
    /// knows. How much of that a read shows cannot be told from the read.
    private var hasDeletedIntoTheUnknown = false

    /// Texts are compared by their last characters: the focus reader keeps only the last few
    /// thousand characters before the caret, so in a long document one typed key pushes a
    /// character out at the front and two readings never match as wholes. A shorter text is
    /// compared whole.
    static let comparedTailLength = 200
    /// More states than a writer types keys in the longest time a host is waited for.
    static let mostEarlierStates = 64
    /// Stands for the unknown text in front of `typedSinceUnknown` when a key is applied to
    /// it. A key that removes it (a Delete with nothing typed since) reached into text nobody
    /// knows, and nothing is known again.
    private static let unknownText: Character = "\u{0}"
    /// As many of the last typed characters as a read is compared against.
    private static let mostTypedSinceUnknown = 32

    /// The field was read and holds `text`; nil when no field is known.
    mutating func settle(on text: String?) {
        self.text = text
        earlier = []
        typedSinceUnknown = ""
        hasDeletedIntoTheUnknown = false
    }

    /// A key did `change` to the text: the new text, or nil when the key alone does not tell.
    /// After a key of the second kind nothing is known until the next read.
    mutating func apply(_ change: (String) -> String?) {
        guard let current = text else {
            let next = change(String(Self.unknownText) + typedSinceUnknown)
            let isStillBehindTheUnknown = next?.first == Self.unknownText
            typedSinceUnknown = isStillBehindTheUnknown ? String((next ?? "").dropFirst().suffix(Self.mostTypedSinceUnknown)) : ""
            // A key that tells nothing (an arrow) starts over. A Delete that took the marker
            // took a character of the unknown text with it.
            if !isStillBehindTheUnknown { hasDeletedIntoTheUnknown = next != nil }
            return
        }
        guard let next = change(current) else {
            settle(on: nil)
            return
        }
        move(from: current, to: next)
    }

    /// Cotabby typed something itself and the field will hold `next`, passing through `steps` on
    /// the way (a pick deletes the letters typed and types the word, a key at a time).
    mutating func jump(to next: String, through steps: [String] = []) {
        if let current = text { remember(current) }
        steps.forEach { remember($0) }
        text = next
        typedSinceUnknown = ""
        hasDeletedIntoTheUnknown = false
    }

    /// Works the text out from a read that shows the first of the keys typed since it became
    /// unknown, and the rest not yet. True when it did.
    ///
    /// Waiting for a read that ends with every key typed since (`isShortOfTheKeys`) is right
    /// for a host that catches up between two keys. One that publishes later than the writer's
    /// next key never shows such a read inside a burst: the first words typed after a click
    /// had no strip and no spelling check until the writer paused. But a read that ends with
    /// the first two or more of those keys has said as much as the full one. It is the field
    /// after the click, and the text is that read and the keys it does not show yet. The
    /// states between are remembered, so the reads that follow are a host that is behind, like
    /// in any burst.
    ///
    /// Not on one shown character: a field whose last letter happens to be the first one typed
    /// shows none of the keys (`al` and a typed `l`). And not when more than one count fits
    /// (`haha` shown of `hahah`): the wrong one would leave the text two letters off.
    mutating func catchUp(with read: String) -> Bool {
        guard text == nil else { return false }
        let typed = Array(typedSinceUnknown)
        guard typed.count >= 3 else { return false }
        let shownCounts = (2..<typed.count).filter { count in
            Self.plain(read.suffix(count + 4)).hasSuffix(Self.plain(Substring(String(typed[..<count]))))
        }
        guard shownCounts.count == 1, let shown = shownCounts.first else { return false }
        earlier = []
        var state = read
        for character in typed[shown...] {
            remember(state)
            state.append(character)
        }
        text = state
        typedSinceUnknown = ""
        hasDeletedIntoTheUnknown = false
        return true
    }

    /// True when the text is not known, keys have typed since, and `read` does not end with
    /// what they typed: the host has not published those keys yet.
    ///
    /// After a click, an arrow key or a move to another field, the text is unknown until a
    /// read, and the writer usually types at once. In an app that publishes keys late the
    /// first read to arrive shows part of that burst. Believed, it left this model a letter or
    /// two short for the rest of the burst (no later read is one of "its" states, so each is
    /// believed in turn), and a pick or a fix counted its Backspaces on the short text: the
    /// doubled first letter. A read that ends with every character typed since is the host
    /// caught up, and is the first one worth believing.
    ///
    /// Compared without case and with plain quotes and spaces, because a host may capitalize
    /// the first letter, curl a quote or keep a space from breaking as it shows them. A host
    /// that changes more than that reads as short until the writer pauses, and is believed
    /// then (`WordPredictionController.settleOnTheFieldOnceQuiet`).
    ///
    /// After a Delete into the unknown text, with nothing typed since, no read can be told
    /// from one that shows only some of the Deletes. Click at the end of a word, Delete twice,
    /// retype: the read with one Delete was believed, the keys went on from a text one letter
    /// too long, and the doubled letter was back. Such a read waits for the pause too.
    func isShortOfTheKeys(_ read: String) -> Bool {
        guard text == nil else { return false }
        guard !typedSinceUnknown.isEmpty else { return hasDeletedIntoTheUnknown }
        return !Self.plain(read.suffix(typedSinceUnknown.count + 4)).hasSuffix(Self.plain(Substring(typedSinceUnknown)))
    }

    private static func plain(_ text: Substring) -> String {
        String(text.lowercased().map { character -> Character in
            switch character {
            case "\u{2018}", "\u{2019}": return "'"
            case "\u{201C}", "\u{201D}": return "\""
            case "\u{00A0}": return " "
            default: return character
            }
        })
    }

    /// True when the field reads as the text the keys left.
    func holds(_ read: String) -> Bool {
        text.map { Self.end(of: $0) == Self.end(of: read) } ?? false
    }

    /// True when `read` is a state the text passed through since the last read, and not the text
    /// now: what a host shows while it has not published the last keys.
    func isEarlierState(_ read: String) -> Bool {
        let end = Self.end(of: read)
        guard let text, Self.end(of: text) != end else { return false }
        return earlier.contains(end)
    }

    /// Whether `read` is the text now with `typed` after it: a field that shows a key this model
    /// has not been told about yet. Nil when the text is not known, and the caller has to judge
    /// the field some other way.
    ///
    /// A host can be told about a key a few milliseconds before Cotabby is. Whoever then waits
    /// for the field to change waits for a change that has already happened. Asked of the keys,
    /// the answer is exact through a burst, and a doubled letter does not fool it: after `al`
    /// and a second `l`, a field that reads `al` is one key behind, not one ahead.
    func isAhead(_ read: String, by typed: String) -> Bool? {
        text.map { Self.end(of: $0 + typed) == Self.end(of: read) }
    }

    /// True when a read that says `after` follows the caret is a read taken while keys were
    /// landing: the caret is from before the last keys and the text from after them, so the
    /// letters "after the caret" are the ones just typed. `before` and the first letters of
    /// `after` together are then the text the keys left.
    ///
    /// A field is asked for its text and for its caret in separate requests. A native view
    /// answers both within a millisecond. An app that takes 30 ms or more per answer is often
    /// typed into between the two, and the read then looked like a caret in the middle of a
    /// word, where the strip offers nothing: it came down while the writer was typing, and Tab
    /// went to the app.
    ///
    /// `textNow` is for a key that is being heard at this moment and is not in `text` yet: the
    /// app can have the key, and the read can show its letter, before Cotabby's own turn to
    /// hear it comes (its main thread was inside that very read). Judged against the text
    /// without that key, the letter was "a letter after the caret" and the strip came down
    /// one key before Tab.
    ///
    /// The text of such a read can itself be old: a host that publishes a key 150 ms late
    /// answers with `re` while the keys have left `rep`, and with the caret from before both
    /// letters. That is still this kind of read, when the letters after the caret make up a
    /// state the keys passed through *after* the state the caret is from. The order matters:
    /// after `wro` typed in front of `old` and its `o` deleted again, `wr` followed by `old`
    /// is the field as it stands, and the caret is where it says.
    func isCaretBehindItsText(before: String, after: String, textNow: String? = nil) -> Bool {
        guard let text = textNow ?? text, !after.isEmpty else { return false }
        let now = Self.end(of: text)
        // A caret at the text as it is now is not from before anything.
        guard Self.end(of: before) != now else { return false }
        let caretState = earlier.lastIndex(of: Self.end(of: before))
        var joined = before
        for character in after.prefix(Self.mostKeysDuringOneRead) {
            joined.append(character)
            let end = Self.end(of: joined)
            if end == now { return true }
            if let caretState, let textState = earlier.lastIndex(of: end), textState > caretState { return true }
        }
        return false
    }

    /// More keys than a writer types while one read of the field is answered.
    static let mostKeysDuringOneRead = 8

    static func isSameText(_ one: String, _ other: String) -> Bool {
        end(of: one) == end(of: other)
    }

    private mutating func move(from current: String, to next: String) {
        remember(current)
        text = next
    }

    private mutating func remember(_ state: String) {
        earlier.append(Self.end(of: state))
        if earlier.count > Self.mostEarlierStates { earlier.removeFirst(earlier.count - Self.mostEarlierStates) }
    }

    private static func end(of text: String) -> String {
        String(text.suffix(comparedTailLength))
    }
}
