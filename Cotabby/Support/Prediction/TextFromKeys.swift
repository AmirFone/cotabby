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
    /// While `text` is unknown: the read `catchUp` was last given. The next read is measured
    /// against it.
    private var readWhileUnknown: String?
    /// While `text` is unknown after a deleting shortcut, with nothing typed since: the last
    /// few texts from before it, which an app that is behind may still show (`apply`).
    private var statesBeforeAShortcut: [String] = []
    /// As many of those as an app is ever keys behind.
    private static let mostStatesBeforeAShortcut = 4
    /// While `text` is unknown after a held Delete was let go: the text its repeats added up
    /// to (`settleAfterAHeldKey`).
    private var textTheRepeatsLeft: String?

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
    ///
    /// The states passed on the way are forgotten, with one exception: a read of the text as
    /// it is now, when the text has been here before. Type `c`, delete it, type it again, in
    /// an app a few keys behind: the read `abc` is the first `c`, not the second, and the app
    /// has still to show the Delete. Forgetting everything made that next read (`ab`) the
    /// truth, the keys went back to `ab`, and a strip was drawn for it under the writer's
    /// `abc`. The states after the first visit stay states to wait out.
    mutating func settle(on text: String?) {
        let stillToShow = Self.statesAfterFirstVisit(to: text, in: earlier, textNow: self.text)
        self.text = text
        earlier = stillToShow
        typedSinceUnknown = ""
        hasDeletedIntoTheUnknown = false
        readWhileUnknown = nil
        textTheRepeatsLeft = nil
        statesBeforeAShortcut = []
    }

    /// A held key was let go. What its repeats added up to is a guess (an app need not act on
    /// every repeat it is sent), so the text is unknown until the field is read. The guess is
    /// kept all the same, for one thing: a read that holds the guess with more characters after
    /// it is what an app shows while it is still working through the Deletes. That read used
    /// to be believed, the keys went on from a text several letters too long, and the first
    /// letters typed after a held Delete were counted against letters about to go.
    mutating func settleAfterAHeldKey() {
        // Held with the text already unknown (after a click): what is known of that, a Delete
        // into the unknown text or the letters typed since, is all there is, and stays.
        guard text != nil else { return }
        let guess = text
        settle(on: nil)
        textTheRepeatsLeft = guess
    }

    /// A key did `change` to the text: the new text, or nil when the key alone does not tell.
    /// After a key of the second kind nothing is known until the next read.
    ///
    /// `keepingStatesWhenUnknown`: for a key that tells nothing but surely did not add to the
    /// text (Command+Delete, or Option+Delete over a word with an apostrophe). The text before
    /// it and the few states before that are kept as texts an app may still show. They used to
    /// be forgotten with the text, and an app one key behind then published the old line after
    /// the shortcut: it was believed, and a strip was drawn for a word that was gone.
    ///
    /// Kept apart from `earlier`, and only until the next key: once the writer types on, a
    /// read has to end with those letters (`isShortOfTheKeys`), which the old line does not,
    /// and a retyped `ok` must not be turned away for being what the line held before. An
    /// empty line, or one that ends at a line break, is never kept: that is what the shortcut
    /// leaves.
    mutating func apply(keepingStatesWhenUnknown: Bool = false, _ change: (String) -> String?) {
        guard let current = text else {
            let next = change(String(Self.unknownText) + typedSinceUnknown)
            let isStillBehindTheUnknown = next?.first == Self.unknownText
            let typedBefore = typedSinceUnknown
            let typedNow = isStillBehindTheUnknown ? String((next ?? "").dropFirst()) : ""
            typedSinceUnknown = String(typedNow.suffix(Self.mostTypedSinceUnknown))
            // A read is only measured against keys typed after it. A Delete, or a key that
            // tells nothing, makes the read kept for that a read of some other text.
            //
            // Asked of the whole text typed, not of the kept last characters: once a burst is
            // longer than those, every key drops one from the front, they no longer start with
            // what they were, and each key threw the read away. Two reads with no key between
            // them never come in such an app, so the strip stayed down from the 33rd key of a
            // long burst until the writer paused.
            if !typedNow.hasPrefix(typedBefore) { readWhileUnknown = nil }
            statesBeforeAShortcut = []
            // A key that tells nothing (an arrow) starts over. A Delete that took the marker
            // took a character of the unknown text with it.
            if !isStillBehindTheUnknown { hasDeletedIntoTheUnknown = next != nil }
            return
        }
        guard let next = change(current) else {
            let passed = (earlier + [Self.end(of: current)]).suffix(Self.mostStatesBeforeAShortcut)
            settle(on: nil)
            if keepingStatesWhenUnknown {
                statesBeforeAShortcut = passed.filter { !$0.isEmpty && $0.last?.isNewline != true }
            }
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
        readWhileUnknown = nil
    }

    /// Works the text out from two reads that grew by the keys typed since it became unknown,
    /// while some of those keys are not shown yet. True when it did.
    ///
    /// Waiting for a read that ends with every key typed since (`isShortOfTheKeys`) is right
    /// for a host that catches up between two keys. One that publishes later than the writer's
    /// next key never shows such a read inside a burst: the first words typed after a click
    /// had no strip and no spelling check until the writer paused.
    ///
    /// One read cannot say how many of the keys it shows. A field that ended in `to` before
    /// the click, with `tomorrow` typed after it, reads as "the first two keys shown" while it
    /// shows none, and the text built on that was two letters short: the doubled letter this
    /// type exists to prevent. Nor can a read that ends with all of `haha` be told from one
    /// that shows only its first two letters.
    ///
    /// Two reads can. When this read is the one before it with typed characters added, in
    /// the order they were typed, the host is publishing these keys, and how far it has got
    /// is known: the text is this read and the keys after that point. The states between are
    /// remembered, so the reads that follow are a host that is behind, like in any burst. It
    /// costs one more read than a guess would, which in such an app is one more key.
    ///
    /// Not when more than one point fits (`aa` added to a text that ends in `a`), and not
    /// when the read already shows every key: that one is believed the ordinary way.
    mutating func catchUp(with read: String) -> Bool {
        guard text == nil else { return false }
        let before = readWhileUnknown
        readWhileUnknown = read
        let typed = Array(typedSinceUnknown)
        guard let before, typed.count >= 2 else { return false }
        let shownCounts = Self.countsShown(of: typed, in: read, after: before)
        guard shownCounts.count == 1, let shown = shownCounts.first, shown < typed.count else { return false }
        earlier = []
        var state = read
        for character in typed[shown...] {
            remember(state)
            state.append(character)
        }
        text = state
        typedSinceUnknown = ""
        hasDeletedIntoTheUnknown = false
        readWhileUnknown = nil
        return true
    }

    /// Puts the text typed since Return under the line it was typed below, when `read` shows that
    /// Return added a line there. True when it did.
    ///
    /// Return is followed as if it emptied the field (`WordPredictionController.noteInTheKeys`),
    /// so in a note or a document the keys hold only the new line while every read holds the text
    /// above it too. No such read was ever one of the states here, and the first one was believed
    /// as it stood. In an app that publishes late that read is a key or two old: the keys went
    /// back to it, stayed those letters short for the rest of the line, and slips on it were not
    /// fixed. Looked at line by line the read is placed exactly: the text above, a line break,
    /// and then one of the states the new line passed through. The keys after that state are
    /// still to come.
    ///
    /// An app may start the new line itself (`- `, `2. `), so a few characters that are not
    /// letters may stand between the break and what was typed. The longest state that fits is
    /// taken: a writer who types the `- ` themselves has it in their own text.
    mutating func placeNewLine(in read: String, below line: String) -> Bool {
        guard let typed = text else { return false }
        let states = earlier + [typed]
        let fits = states.indices.filter { read.hasSuffix(states[$0]) && Self.isNewLine(after: line, in: read.dropLast(states[$0].count)) }
        guard let longest = fits.map({ states[$0].count }).max(), let shown = fits.first(where: { states[$0].count == longest }) else {
            return false
        }
        let above = String(read.dropLast(longest))
        // With the state this read shows: it is asked about again a moment later, and is then one
        // the app has still to move on from.
        earlier = states[shown...].dropLast().map { Self.end(of: above + $0) }
        text = above + typed
        return true
    }

    /// Whether `text` is `line`, a line break, and at most a list marker the app put there.
    private static func isNewLine(after line: String, in text: Substring) -> Bool {
        guard let lineBreak = text.lastIndex(where: \.isNewline) else { return false }
        let marker = text[text.index(after: lineBreak)...]
        guard marker.count <= longestListMarker, !marker.contains(where: \.isLetter) else { return false }
        let above = end(of: line).trimmingCharacters(in: .whitespacesAndNewlines)
        let shownAbove = text[..<lineBreak].suffix(comparedTailLength + longestListMarker)
        return !above.isEmpty
            && plain(Substring(String(shownAbove).trimmingCharacters(in: .whitespacesAndNewlines))).hasSuffix(plain(Substring(above)))
    }

    /// `12. ` with the indent in front of it.
    private static let longestListMarker = 8

    /// Every count of `typed` that `read` can be showing, when `before` was read earlier in
    /// the same burst: `before` showed the first few of them (or none), and `read` is
    /// `before` with the next ones added.
    private static func countsShown(of typed: [Character], in read: String, after before: String) -> Set<Int> {
        let readEnd = plain(read.suffix(comparedTailLength))
        let beforeEnd = plain(before.suffix(comparedTailLength))
        guard readEnd != beforeEnd else { return [] }
        let typedPlain = Array(plain(Substring(String(typed))))
        // A host that changes the count of characters as it lowercases is not measured.
        guard typedPlain.count == typed.count else { return [] }
        var counts: Set<Int> = []
        for shownBefore in 0..<typed.count where beforeEnd.hasSuffix(String(typedPlain[..<shownBefore])) {
            var grown = beforeEnd
            for shown in (shownBefore + 1)...typed.count {
                grown.append(typedPlain[shown - 1])
                if String(grown.suffix(comparedTailLength)) == readEnd { counts.insert(shown) }
            }
        }
        return counts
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
        guard !typedSinceUnknown.isEmpty else {
            if statesBeforeAShortcut.contains(Self.end(of: read)) { return true }
            // Compared the way typed letters are below: an app shows the guess's last space as
            // a no-break one, or its first letter as a capital.
            if let guess = textTheRepeatsLeft, read.count > guess.count,
               Self.plain(Substring(read)).hasPrefix(Self.plain(Substring(guess))) { return true }
            return hasDeletedIntoTheUnknown
        }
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

    private static func statesAfterFirstVisit(to read: String?, in earlier: [String], textNow: String?) -> [String] {
        guard let read, let textNow, end(of: read) == end(of: textNow),
              let first = earlier.firstIndex(of: end(of: read)) else { return [] }
        return Array(earlier[(first + 1)...])
    }

    private mutating func remember(_ state: String) {
        earlier.append(Self.end(of: state))
        if earlier.count > Self.mostEarlierStates { earlier.removeFirst(earlier.count - Self.mostEarlierStates) }
    }

    private static func end(of text: String) -> String {
        String(text.suffix(comparedTailLength))
    }
}
