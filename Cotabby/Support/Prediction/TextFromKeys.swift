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
    /// What is known while `text` is not. Always cleared whole: nothing of it outlives the moment the
    /// text is known again, or is unknown for a new reason.
    private var unknown = Unknown()

    private struct Unknown: Equatable, Sendable {
        /// What the keys have typed since the text became unknown. The text is then "something, and
        /// then these characters", which is enough to tell a read that has caught up with the keys
        /// from one that has not (`isShortOfTheKeys`).
        var typed = ""
        /// What `typed` held at each key since then, oldest first.
        var passed: [String] = []
        /// A Delete went past everything typed since, into text nobody knows. How much of that a
        /// read shows cannot be told from the read.
        var isDeletedInto = false
        /// The read `catchUp` was last given. The next read is measured against it.
        var lastRead: String?
        /// After a deleting shortcut, with nothing typed since: the last few texts from before it,
        /// which an app that is behind may still show (`apply`).
        var statesBeforeAShortcut: [String] = []
        /// After a held Delete was let go: the text its repeats added up to (`settleAfterAHeldKey`).
        var textTheRepeatsLeft: String?
        /// The states up to the moment the text became unknown: what an app that is behind still shows
        /// after an arrow or a click.
        var statesBefore: [String] = []
        /// The text was unknown already, with keys typed into it, when it became unknown once more
        /// (Delete in a box just sent, `was good`, Return). What the app shows on its way through
        /// those keys was never known here, so no read can be told from one of them.
        var anyReadCanBeFromBefore = false
        /// Return was pressed, and what was typed since starts a line.
        var startsALine = false
        /// The text given up for one read that contradicted it (`doubt`), until the reads after that one say
        /// which of the two was wrong.
        var doubted: Doubted?

        /// A key that tells nothing, or a field that went away, came on top of what is here.
        var andUnknownOnceMore: Unknown {
            Unknown(statesBefore: statesBefore, anyReadCanBeFromBefore: anyReadCanBeFromBefore || !typed.isEmpty || isDeletedInto)
        }
    }

    private struct Doubted: Equatable, Sendable {
        let text: String
        let earlier: [String]
        /// The letters at its end that the keys typed one after the other.
        let typed: String
    }

    /// As many of `statesBeforeAShortcut` as an app is ever keys behind.
    private static let mostStatesBeforeAShortcut = 4

    /// The last characters typed one after the other up to now, while `text` is known. Empty when the
    /// last thing to happen was something else (a Delete past them, an edit by Cotabby, a read
    /// that was believed). What is left to go by when the text turns out to be wrong (`doubt`).
    private var typedTail = ""
    /// The app reports one break for a blank line, where the keys typed two (`followTheApp`).
    private var tellsBlankLinesOnce = false

    /// Texts are compared by their last characters: the focus reader keeps only the last few
    /// thousand characters before the caret, so in a long document one typed key pushes a
    /// character out at the front and two readings never match as wholes. A shorter text is
    /// compared whole.
    static let comparedTailLength = 200
    /// More states than a writer types keys in the longest time a host was seen frozen (twenty
    /// seconds, some 130 keys). An old text that is no longer among them is taken for news, and the
    /// strip went back a whole sentence.
    static let mostEarlierStates = 512
    /// Stands for the unknown text in front of the letters typed since when a key is applied to
    /// it. A key that removes it (a Delete with nothing typed since) reached into text nobody
    /// knows, and nothing is known again.
    private static let unknownText: Character = "\u{0}"
    /// As many of the last typed characters as a read is compared against.
    private static let mostTypedSinceUnknown = 128

    /// The field was read and holds `text`; nil when no field is known.
    ///
    /// The states passed on the way are forgotten, with one exception: a read of the text as
    /// it is now, when the text has been here before. Type `c`, delete it, type it again, in
    /// an app a few keys behind: the read `abc` is the first `c`, not the second, and the app
    /// has still to show the Delete. Forgetting everything made that next read (`ab`) the
    /// truth, the keys went back to `ab`, and a strip was drawn for it under the writer's
    /// `abc`. The states after the first visit stay states to wait out, and the visit stays with
    /// them: an app still two keys behind is often read twice before it moves on, and the second
    /// read of the same text then found no visit and forgot them after all.
    mutating func settle(on text: String?) {
        let stillToShow = self.text == nil
            ? text.map(statesStillToShow(behind:)) ?? []
            : Self.statesFromTheFirstVisit(to: text, in: earlier, textNow: self.text)
        if text.map(holds) != true { typedTail = text.map(typedSinceUnknown(shownBy:)) ?? "" }
        if text != nil {
            unknown = Unknown()
        } else if let last = self.text {
            unknown = Unknown(statesBefore: earlier + [Self.end(of: last)])
        } else {
            unknown = unknown.andUnknownOnceMore
        }
        // In a run of one character longer than what is compared, a late read looks like the text
        // now and is some characters short. The keys have counted them.
        let keepsItsOwnCount = text.map { holds($0) && Set(Self.end(of: $0)).count == 1 && $0.count >= Self.comparedTailLength } ?? false
        if !keepsItsOwnCount { self.text = text }
        earlier = stillToShow
    }

    /// Return was pressed while the text is unknown. Whether it sent the line or began a new one,
    /// what is typed next stands at the start of a line, and a read that shows it anywhere else is of
    /// the old line. Delete held down, Return, and `i`, in an app 400 ms behind: the old line on its
    /// way out ends in `fri` for a moment, and the strip offered `friday` for the new one.
    mutating func noteReturnIntoTheUnknown() {
        unknown.startsALine = true
    }

    /// The field went away without a key or a click: the app redrew its box, or a read of it failed
    /// for a moment. The text is unknown until the next read, and that read may still be a few keys
    /// behind, so the last characters typed are kept for it to show (`isShortOfTheKeys`). They used
    /// to be forgotten with the text: the first read of the new box was believed however old it was,
    /// and a fix counted on it deleted the wrong letters (`tommtomorrow`).
    mutating func loseTheField() {
        tellsBlankLinesOnce = false
        guard let current = text else { return }
        let typed = typedTail, passed = statesOfTheBurst(behind: current.dropLast(typed.count))
        let before = earlier.filter { $0 != Self.end(of: current) }
        settle(on: nil)
        // Without the text now: the new box may hold the very same one, which is then no old state.
        unknown = Unknown(typed: typed, passed: passed, statesBefore: before)
    }

    /// A held key was let go. What its repeats added up to is a guess (an app need not act on
    /// every repeat it is sent), so the text is unknown until the field is read. The guess is
    /// kept all the same, for one thing: a read that holds the guess with more characters after
    /// it is what an app shows while it is still working through the Deletes. That read used
    /// to be believed, the keys went on from a text several letters too long, and the first
    /// letters typed after a held Delete were counted against letters about to go.
    mutating func settleAfterAHeldKey() {
        // Held with the text already unknown (after a click): what is left of the letters typed
        // since is a guess as well. An app that acted on two of three repeats showed a letter more
        // than that, and the read from before that letter was typed ended just like the guess. It
        // is a Delete into text nobody knows, and waits for the pause.
        guard let guess = text else { return deleteIntoTheUnknown() }
        let before = earlier.filter { $0 != Self.end(of: guess) }
        settle(on: nil)
        unknown = Unknown(textTheRepeatsLeft: guess, statesBefore: before)
    }

    /// A Delete took something nobody knows. Asked for one right after a Return whose effect is not
    /// known yet: in a note it takes the line break back, in a chat box just emptied it does nothing.
    /// Followed as a Delete in an empty text it changed nothing here, the next Delete neither, and the
    /// old line was then taken for the text a letter too long (`goodTogether`).
    mutating func deleteIntoTheUnknown() {
        settle(on: nil)
        unknown.isDeletedInto = true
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
            let next = change(String(Self.unknownText) + unknown.typed)
            guard let next, next.first == Self.unknownText else {
                unknown = unknown.andUnknownOnceMore
                // The Delete that took the marker took a character of the unknown text with it, and a
                // deleting shortcut took some part of it.
                unknown.isDeletedInto = next != nil || keepingStatesWhenUnknown
                return
            }
            let typedBefore = unknown.typed, typedNow = String(next.dropFirst())
            unknown.typed = String(typedNow.suffix(Self.mostTypedSinceUnknown))
            unknown.passed = (unknown.passed + [typedBefore]).suffix(Self.mostTypedSinceUnknown)
            // A read is only measured against keys typed after it. A Delete makes the read kept for
            // that a read of some other text.
            //
            // Asked of the whole text typed, not of the kept last characters: once a burst is
            // longer than those, every key drops one from the front, they no longer start with
            // what they were, and each key threw the read away. Two reads with no key between
            // them never come in such an app, so the strip stayed down from the 33rd key of a
            // long burst until the writer paused.
            if !typedNow.hasPrefix(typedBefore) { unknown.lastRead = nil }
            return
        }
        guard let next = change(current) else {
            let passed = (earlier + [Self.end(of: current)]).suffix(Self.mostStatesBeforeAShortcut)
            settle(on: nil)
            if keepingStatesWhenUnknown {
                unknown.statesBeforeAShortcut = passed.filter { !$0.isEmpty && $0.last?.isNewline != true }
            }
            return
        }
        move(from: current, to: next)
        if next.count == current.count + 1, let last = next.last {
            typedTail = String((typedTail + String(last)).suffix(Self.mostTypedSinceUnknown))
        } else if next.count == current.count - 1 {
            typedTail = String(typedTail.dropLast())
        } else if next != current {
            typedTail = ""
        }
    }

    /// The text was given up for one read, and `read` shows it again as the keys had it, with its last letters
    /// still to come or all there: the odd read was the wrong one. A work chat app gives such a read when it
    /// draws a line again after a fix. It then stayed a letter behind for as long as nobody typed, so no
    /// read ever ended with every letter, and the next Tab found a text nobody could vouch for.
    ///
    /// The read has to show at least one of the letters typed. A text that was begun from an old read (the line
    /// from before a click) is found again in that read, and is no less wrong for it.
    private mutating func takeBackTheDoubt(shownBy read: String) -> Bool {
        guard let doubted = unknown.doubted, unknown.typed.hasPrefix(doubted.typed),
              (0..<doubted.typed.count).contains(where: { Self.isSameText(read, String(doubted.text.dropLast($0))) }) else { return false }
        let since = unknown.typed.dropFirst(doubted.typed.count), typed = unknown.typed
        text = doubted.text
        earlier = doubted.earlier
        unknown = Unknown()
        for count in 0..<since.count { move(from: doubted.text + since.prefix(count), to: doubted.text + since.prefix(count + 1)) }
        typedTail = typed
        return true
    }

    /// `read` is neither the text the keys left nor any state on the way to it: the text was wrong
    /// to begin with, or something else changed the field.
    ///
    /// Why this matters: the text is started from a read (after a click, once the field has been
    /// quiet), and an app that had frozen answers that read with the line from before the click.
    /// Every later read then contradicted the text, and it was kept all the same, with each key
    /// added to it, until one of those late reads was believed as it stood: a key or two old, and
    /// the next fix deleted that many letters too few (`aaddress`).
    ///
    /// The letters typed are still known. A read that ends with all of them has caught up and is
    /// the text. Any other is taken up like the first read after a click: the next one to grow by
    /// the same letters tells how far the app has got (`catchUp`).
    mutating func doubt(with read: String) {
        guard let current = text, !holds(read), !isEarlierState(read), !typedTail.isEmpty else { return }
        // The app showing a key or two that are still on their way here contradicts nothing.
        for count in 1 ... Self.mostKeysDuringOneRead where Self.isSameText(String(read.dropLast(count)), current) { return }
        // Nor does the text without the last few letters typed: an app that has shown them all and tells its caret
        // from before the last one. Given up for that, the text stayed unknown, and the strip away, until the next
        // key, since a writer who pauses to look at the strip gives no other read.
        if (1 ..< max(typedTail.count, 1)).contains(where: { Self.isSameText(read, String(current.dropLast($0))) }) {
            return remember(read)
        }
        let typed = typedTail, doubted = Doubted(text: current, earlier: earlier, typed: typedTail)
        settle(on: nil)
        unknown.typed = typed
        unknown.doubted = doubted
        if isShortOfTheKeys(read) { unknown.lastRead = read } else { settle(on: read) }
    }

    /// The field showed `read` on its way here, which the keys could not have told: an edit that lost
    /// a Backspace, and the writer deleting since. Read again, it is the app being behind.
    mutating func alsoPassed(_ read: String) {
        guard text != nil else { return }
        remember(read)
    }

    /// The characters typed since the text became unknown, when that is all that happened since.
    var typedIntoTheUnknown: String? { text == nil && !unknown.isDeletedInto ? unknown.typed : nil }

    /// Cotabby typed something itself and the field will hold `next`, passing through `steps` on
    /// the way (a pick deletes the letters typed and types the word, a key at a time).
    mutating func jump(to next: String, through steps: [String] = []) {
        if let current = text { remember(current) }
        steps.forEach { remember($0) }
        text = asTheAppTells(next)
        typedTail = ""
        unknown = Unknown()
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
    /// Not when more than one point fits (`aa` added to a text that ends in `a`).
    ///
    /// A read that shows every key counts too. It used to be left to the pass over the field
    /// that believes such a read, but a writer who types faster than that pass can start never
    /// leaves time for one: after a box was emptied, a whole first line went by with the text
    /// unknown, and a slip in it was fixed by nothing.
    ///
    /// Unless no read ever will. A chat box that draws `> ` as a quote, or three backticks as
    /// a code block, takes the mark out of the text, and no read ends with every key typed
    /// since. Those reads were all taken for an app that is behind, so nothing was believed
    /// until the writer paused: a quoted reply had no strip and its slips were not fixed. The
    /// two reads still grew by the keys typed between them, and that is the app publishing.
    ///
    /// Not from the states the text had left behind before it became unknown (`isAtTheEnd`: nothing
    /// follows the caret, so an old state is an old state and not the caret put back into the line). An
    /// app 400 ms late is still working through them after an arrow, and they grow by letters too:
    /// `othe`, `other`, with `for, ` typed since, read as the `r` of `for`, and the text became
    /// `other, `. Every later read then disagreed with that and was believed as it stood, and a capital
    /// was typed into the middle of a word.
    ///
    /// Nor from two reads between which the caret only moved (`hasOnlyMoved`). Right through `however |n `
    /// makes the text before the caret grow by `n` and a space, and with `freind until` typed since, both
    /// were letters of it: the text became `however n until`, and a fix landed on the word after its own.
    mutating func catchUp(with read: String, isAtTheEnd: Bool = false, hasOnlyMoved: Bool = false) -> Bool {
        if takeBackTheDoubt(shownBy: read) { return true }
        if hasOnlyMoved {
            // What is typed is measured against the place the caret has come to.
            if text == nil { unknown.lastRead = read }
            return false
        }
        if isAtTheEnd, wasLeftBehindBeforeTheUnknown(read) {
            unknown.lastRead = nil
            return false
        }
        let before = unknown.lastRead, typed = Array(unknown.typed)
        unknown.lastRead = read
        guard let before else { return false }
        let shownCounts = Self.countsShown(of: typed, in: read, after: before)
        if shownCounts.isEmpty, !Self.ends(read, with: unknown.typed) {
            // This way asks only that the read grew by letters typed somewhere since. Where reads from
            // before the text was lost cannot be told from later ones, they grow by such letters too.
            guard !unknown.anyReadCanBeFromBefore else { return false }
            return catchUp(withTheStartRewritten: typed, read: read, before: before)
        }
        guard shownCounts.count == 1, let shown = shownCounts.first else { return false }
        // Words typed before the text was lost a second time are still on their way, and grow by letters
        // of their own: `to`, `tom` with `more` typed since.
        guard !unknown.anyReadCanBeFromBefore || shown >= Self.fewestLettersAmongOlderReads else { return false }
        statesPassed(from: String(typed[..<shown]), shownBy: read).forEach { remember($0) }
        findAgain(as: read + String(typed[shown...]))
        return true
    }

    private static let fewestLettersAmongOlderReads = 3

    /// The text is known again, and what the keys typed while it was not stays known as typed.
    ///
    /// These letters are what an old read is held against once the states are gone (`doubt`). They used to be
    /// dropped here. A box that was no text field for one read came back as `begining`, the next read had the
    /// caret one letter back, and nothing said that letter had been typed: the text became `beginin`, and the
    /// fix for it deleted one letter too few (`bbegin in`).
    private mutating func findAgain(as found: String) {
        // An app that draws `> ` as a quote takes it out of the text: only what it shows of the keys counts.
        let shown = zip(found.reversed(), unknown.typed.reversed()).prefix { one, other in
            one == other || Self.plain(Substring(String(one))) == Self.plain(Substring(String(other)))
        }
        typedTail = String(unknown.typed.suffix(shown.count))
        text = found
        unknown = Unknown()
    }

    /// The letters typed since the text became unknown, when `read` ends with all of them.
    private func typedSinceUnknown(shownBy read: String) -> String {
        text == nil && Self.ends(read, with: unknown.typed) ? unknown.typed : ""
    }

    /// `catchUp` for an app that changed what was typed first: the read before need not end
    /// with the keys it showed, only this one has to be it with the next keys added. The states
    /// on the way are not known, since the app's own text is not the keys'.
    private mutating func catchUp(withTheStartRewritten typed: [Character], read: String, before: String) -> Bool {
        let shownCounts = Self.countsShown(of: typed, in: read, after: before, whateverTheStart: true)
        guard shownCounts.count == 1, let shown = shownCounts.first else { return false }
        findAgain(as: read + String(typed[shown...]))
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
        // The states up to the line itself are whole texts, those after it are of the new line alone.
        let sent = earlier.lastIndex(of: Self.end(of: line)).map { $0 + 1 } ?? 0
        let beforeReturn = earlier[..<sent], states = earlier[sent...] + [typed]
        let fits = states.indices.filter { read.hasSuffix(states[$0]) && Self.isNewLine(after: line, in: read.dropLast(states[$0].count)) }
        guard let longest = fits.map({ states[$0].count }).max(), let shown = fits.first(where: { states[$0].count == longest }) else {
            return false
        }
        let above = String(read.dropLast(longest))
        // With the state this read shows: it is asked about again a moment later, and is then one
        // the app has still to move on from.
        // After Return, Delete, Return the break shown can be the first one, and the app has still to
        // take it back.
        let sinceTheFirstVisit = beforeReturn.firstIndex(of: Self.end(of: read)).map { beforeReturn[$0...] } ?? []
        earlier = sinceTheFirstVisit + states[shown...].dropLast().map { Self.end(of: above + $0) }
        text = above + typed
        return true
    }

    /// The app shows what was typed in its own way, with the last letters all there or still to come. True when
    /// `read` says so, and the text is then the app's. Two ways are known, both from a work chat app:
    ///
    /// - One break for a blank line. Every read under it contradicted the keys for the rest of the message.
    ///   Only where a letter stands behind the break: until then one break is what an app that is late
    ///   shows between the two Returns, and taken for this, a list typed into one lost its fixes.
    /// - A word its own autocorrect changed, some letters after the writer had gone on. The text was given up
    ///   for that read, and with no key to follow it nothing looked again: the next Tab typed nothing.
    mutating func followTheApp(shownBy read: String) -> Bool {
        guard let current = text, let last = read.last, !last.isNewline, !typedTail.isEmpty, !holds(read), !isEarlierState(read) else {
            return false
        }
        for missing in 0 ..< min(typedTail.count, Self.mostKeysBehindTheAppsOwnWay) {
            let state = String(current.dropLast(missing))
            guard state.last == last else { continue }
            let isOneBreak = !tellsBlankLinesOnce && Self.isSameWithSingleBreaks(read, state)
            guard isOneBreak || Self.differsInOneEarlierWord(read, state) else { continue }
            if isOneBreak { tellsBlankLinesOnce = true }
            let now = read + String(current.suffix(missing))
            // The states before this one may still be shown by an app that is behind.
            (0 ..< missing).reversed().forEach { remember(String(now.dropLast($0 + 1))) }
            text = now
            return true
        }
        return false
    }

    /// More letters than are typed while an app puts its own correction in.
    private static let mostKeysBehindTheAppsOwnWay = 32

    private static func isSameWithSingleBreaks(_ read: String, _ state: String) -> Bool {
        let kept = comparedTailLength + mostBreaksLeftOut
        let (one, other) = (withSingleBreaks(String(read.suffix(kept))), withSingleBreaks(String(state.suffix(kept))))
        return end(of: one) == end(of: other)
    }

    /// Whether the two texts are the same but for one word, with at least a space typed behind it.
    private static func differsInOneEarlierWord(_ read: String, _ state: String) -> Bool {
        let one = Array(read.suffix(comparedTailLength)), other = Array(state.suffix(comparedTailLength))
        let same = zip(one.reversed(), other.reversed()).prefix { $0 == $1 }.count
        guard let wordEnd = one.suffix(same).firstIndex(where: \.isWhitespace) else { return false }
        let behind = one.count - wordEnd
        let (oneHead, otherHead) = (one.dropLast(behind), other.dropLast(behind))
        let word = oneHead.reversed().prefix { !$0.isWhitespace }, otherWord = otherHead.reversed().prefix { !$0.isWhitespace }
        guard !word.isEmpty, !otherWord.isEmpty, abs(word.count - otherWord.count) <= 2 else { return false }
        let before = oneHead.dropLast(word.count), otherBefore = otherHead.dropLast(otherWord.count)
        // A long text is cut at the front, and not at the same letter where the words differ in length.
        let isCut = read.count > comparedTailLength || state.count > comparedTailLength
        let compared = min(before.count, otherBefore.count)
        return (isCut || before.count == otherBefore.count) && before.suffix(compared).elementsEqual(otherBefore.suffix(compared))
    }

    /// The first letters typed after a message was sent never reached the box. True when `read` shows it.
    ///
    /// Teams needs a fifth of a second to send a message and empty its box, and what is typed into the
    /// box in that time goes with it. The keys then held `yes adn i will` and the field ` adn i will`,
    /// and no read was ever the text again or a state on the way to it. For as long as the writer
    /// typed on, the message had no strip and no fixes, and Tab went to the app.
    ///
    /// Only from an emptied box, where the read is the whole text and not the end of one. Neither a
    /// state of the new message (a late read of `yes ok yes` can be `yes`) nor one of the sent line is a
    /// loss, and two letters are too few to tell. Where the sent line is not known, a second read has to
    /// have grown by what was typed: an old line stands still.
    mutating func loseTheStart(shownIn read: String) -> Bool {
        let states: [String], before: [String]
        if let text {
            guard let emptied = earlier.lastIndex(of: "") else { return false }
            (states, before) = (earlier[(emptied + 1)...] + [text], Array(earlier[..<emptied]))
        } else {
            guard unknown.startsALine, let last = unknown.lastRead, !last.isEmpty, last != read, read.hasPrefix(last) else { return false }
            (states, before) = (unknown.passed + [unknown.typed], unknown.statesBefore)
        }
        guard let typed = states.last, typed.count < Self.mostTypedSinceUnknown, read.count >= 3 else { return false }
        let shown = Self.plain(Substring(read))
        guard !(states + before).contains(where: { Self.plain(Substring($0)) == shown }),
              let state = states.first(where: { $0.count > read.count && Self.plain(Substring($0)).hasSuffix(shown) }) else { return false }
        let lost = state.count - read.count
        earlier = states.dropLast().filter { $0.count >= state.count }.map { String($0.dropFirst(lost)) }
        text = String(typed.dropFirst(lost))
        typedTail = String(typedTail.suffix(typed.count - lost))
        unknown = Unknown()
        return true
    }

    /// Whether `text` is `line`, a line break, and at most a list marker the app put there.
    private static func isNewLine(after line: String, in text: Substring) -> Bool {
        guard let lineBreak = text.lastIndex(where: \.isNewline) else { return false }
        guard canBeAListMarker(text[text.index(after: lineBreak)...]) else { return false }
        let above = end(of: line).trimmingCharacters(in: .whitespacesAndNewlines)
        let shownAbove = text[..<lineBreak].suffix(comparedTailLength + longestListMarker)
        return !above.isEmpty
            && plain(Substring(String(shownAbove).trimmingCharacters(in: .whitespacesAndNewlines))).hasSuffix(plain(Substring(above)))
    }

    /// `12. ` with the indent in front of it.
    private static let longestListMarker = 8

    private static func canBeAListMarker(_ text: some Collection<Character>) -> Bool {
        text.count <= longestListMarker && !text.contains(where: \.isLetter)
    }

    /// Every count of `typed` that `read` can be showing, when `before` was read earlier in
    /// the same burst: `before` showed the first few of them (or none), and `read` is
    /// `before` with the next ones added.
    ///
    /// `whateverTheStart`: `before` may show the keys before the new ones in any form, or not at all.
    private static func countsShown(
        of typed: [Character], in read: String, after before: String, whateverTheStart: Bool = false
    ) -> Set<Int> {
        let readEnd = plain(read.suffix(comparedTailLength))
        let beforeEnd = plain(before.suffix(comparedTailLength))
        guard readEnd != beforeEnd else { return [] }
        // Letter by letter, since one can become two as it is lowercased.
        let typedPlain = typed.map { plain(Substring(String($0))) }
        var counts: Set<Int> = []
        for shownBefore in 0..<typed.count where whateverTheStart || beforeEnd.hasSuffix(typedPlain[..<shownBefore].joined()) {
            var grown = beforeEnd
            for shown in (shownBefore + 1)...typed.count {
                grown.append(typedPlain[shown - 1])
                // The tail is only built when it can match: equal texts end in an equal character.
                if grown.last == readEnd.last, String(grown.suffix(comparedTailLength)) == readEnd { counts.insert(shown) }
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
        guard !unknown.typed.isEmpty else {
            if unknown.statesBeforeAShortcut.contains(Self.end(of: read)) { return true }
            // Compared the way typed letters are below: an app shows the guess's last space as
            // a no-break one, or its first letter as a capital.
            if let guess = unknown.textTheRepeatsLeft.map({ CaretWindowStart.realigned($0, to: read) ?? $0 }), read.count > guess.count,
               Self.plain(Substring(read)).hasPrefix(Self.plain(Substring(guess))) { return true }
            return unknown.isDeletedInto
        }
        if isLongRunOfOneMark { return true }
        // After an arrow and a Space the line from before both can end in a space too. It was believed
        // in an app 400 ms behind, and the Tab on the next word then found another text. Asked of a
        // Space only: a word cut and typed again ends in the same letters, and is then the text now.
        // Where the text was not known before that either, any space at the end may be the older one.
        if unknown.typed == " ", unknown.anyReadCanBeFromBefore || unknown.statesBefore.contains(Self.end(of: read)) { return true }
        if unknown.startsALine, !Self.startsALine(in: read, with: unknown.typed) { return true }
        return !Self.ends(read, with: unknown.typed)
    }

    /// Whether nothing but a line break, or a list marker the app put after one, stands in front of
    /// the last characters of `read`, as many as `typed` has.
    private static func startsALine(in read: String, with typed: String) -> Bool {
        // As many as are kept say nothing about where the line began.
        guard typed.count < mostTypedSinceUnknown else { return true }
        let front = read.dropLast(typed.count)
        return canBeAListMarker(front.suffix(longestListMarker + 1).reversed().prefix { !$0.isNewline })
    }

    /// Whether `read` ends with `typed` as an app may show it: a capital, a curled quote or a space
    /// that does not break are the same letters.
    static func ends(_ read: String, with typed: String) -> Bool {
        let end = typed.suffix(comparedTailLength)
        return plain(read.suffix(end.count + 4)).hasSuffix(plain(end))
    }

    /// Whether `read` stops in the middle of what was typed since the text became unknown: it shows
    /// `untill w` where `untill wi` was typed. An app that is behind looks just so. One that took a
    /// key for something else mostly does not, which is why such a read is waited out for longer.
    func stopsInTheMiddleOfTheTyped(_ read: String) -> Bool {
        guard !Self.ends(read, with: unknown.typed) else { return false }
        return (1 ..< unknown.typed.count).contains { Self.ends(read, with: String(unknown.typed.dropLast($0))) }
    }

    /// The letters kept are all one letter, and there were more: a divider of dashes, `soooo` held
    /// down. A read from any number of keys ago ends with them just as well as one from now, so none
    /// says how many have arrived, and an edit counted on such a read was that many letters short.
    /// It waits for the pause, or for the first other letter.
    private var isLongRunOfOneMark: Bool {
        unknown.typed.count == Self.mostTypedSinceUnknown && Set(unknown.typed).count == 1
    }

    /// True when the text is not known and nothing was typed since it became so: an arrow, a click,
    /// a shortcut was the last thing to happen. No read can then be told from one taken before it.
    var isWaitingForAnyRead: Bool { text == nil && unknown.typed.isEmpty }

    /// True when `read` can be from before the arrow or the click that made the text unknown, or, when
    /// letters were typed and deleted again since, from before those Deletes. An app redraws its box,
    /// the writer deletes a letter, and the new box is read with that letter still in it: believed,
    /// the text was a letter too long and the next fix deleted one too many.
    func isFromBeforeTheUnknown(_ read: String) -> Bool {
        guard isWaitingForAnyRead else { return false }
        return unknown.anyReadCanBeFromBefore || Self.holds(Self.end(of: read), among: unknown.statesBefore)
            || unknown.passed.contains { !$0.isEmpty && Self.ends(read, with: $0) }
    }

    /// True when `read` is a state the text had left behind even before it became unknown: an app that was
    /// several keys late then, and has not moved since.
    func wasLeftBehindBeforeTheUnknown(_ read: String) -> Bool {
        let end = Self.end(of: read)
        guard text == nil, unknown.statesBefore.last != end else { return false }
        return unknown.statesBefore.dropLast().contains(end)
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
        if earlier.contains(end) { return true }
        // The text now with a capital of the app's own is news. Any state before it is not.
        return !Self.isSpelledAlike(Self.end(of: text), end) && Self.holds(end, among: earlier)
    }

    /// How many times the text has changed since it was `read`; nil when it never was that, and when it is
    /// that now, though it may have been before as well (two messages in a row that start with the same
    /// word). One or two is what an app that took a key for itself leaves missing, more is an app that has
    /// stopped publishing.
    func changesSince(_ read: String) -> Int? {
        guard text != nil, !holds(read) else { return nil }
        return earlier.lastIndex(of: Self.end(of: read)).map { earlier.count - $0 }
    }

    /// True when `read` is the text the keys left without the spaces at its end, and nothing
    /// else is different.
    ///
    /// The chat apps the writer works in at times leave the space after a word out of the
    /// field for seconds, while every letter before it is there: the field had `scoped to an`
    /// long after `scoped to an ` was typed, and the space came in later. A letter that is
    /// missing that long went somewhere else (the app took the key for a command), but a space
    /// at the end of a line is what these editors are slow to publish, and the writer's record
    /// shows them publishing it in the end. So this one difference is never taken as the app
    /// having done something else with the key. A line break is not a space here: Return is
    /// followed apart (`noteReturnIntoTheUnknown`).
    ///
    /// Only while the field has not shown the space yet, that is while the read is still one of the
    /// states the keys passed through since the last read believed. Once a read has shown the
    /// space the app has caught up, and a read without it after that is the field changed by
    /// something else (`SlowHostScenarioTests`).
    func isMissingOnlyTheSpaceAtTheEnd(_ read: String) -> Bool {
        guard let text, let last = text.last, Self.isSpaceAtTheEnd(last) else { return false }
        // Asked at every read: only the end of the text is walked, never the whole of it.
        let spaces = text.reversed().prefix(while: Self.isSpaceAtTheEnd).count
        let end = Self.end(of: read)
        return String(text.dropLast(spaces).suffix(Self.comparedTailLength)) == end && earlier.contains(end)
    }

    private static func isSpaceAtTheEnd(_ character: Character) -> Bool {
        character == " " || character == "\u{00A0}"
    }

    /// Whether one of `states` is `end` as an app may show it. An app that gives a sentence its capital
    /// shows `To` where the keys left `to`, and every old state of it was taken for news: a Tab
    /// pressed twice there typed a tab, and the pick behind it finished the word across that.
    ///
    /// The last characters are compared first: nearly every two states differ there, and the rest is
    /// two hundred characters to go through, for each state at each read.
    private static func holds(_ end: String, among states: [String]) -> Bool {
        let ending = end.last, last = plain(end.suffix(1))
        return states.contains { state in
            // Most states end in another plain letter, which is told without building a string.
            if let own = state.last, let ending, own != ending, own.isASCII, ending.isASCII,
               own.asciiValue.map({ $0 | 0x20 }) != ending.asciiValue.map({ $0 | 0x20 }) { return false }
            return state == end || plain(state.suffix(1)) == last && isSpelledAlike(state, end)
        }
    }

    private static func isSpelledAlike(_ one: String, _ other: String) -> Bool {
        plain(Substring(one)) == plain(Substring(other))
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
        text = asTheAppTells(next)
    }

    /// `read` ends with everything typed since the text became unknown. Where a Delete brought that
    /// back to what it had been before, the app has the longer states still to show, and they are
    /// given back as whole texts. Type `begining ` after an arrow and Delete the space, in an app
    /// that is behind: the read `begining` was believed with nothing to come, the next one
    /// (`begining `) was then news, and a fix was typed over a text two Deletes shorter.
    private func statesStillToShow(behind read: String) -> [String] {
        let typed = unknown.typed
        guard let first = unknown.passed.firstIndex(of: typed), Self.ends(read, with: typed) else { return [] }
        let base = read.dropLast(typed.count)
        return unknown.passed[first...].map { Self.end(of: base + $0) }
    }

    /// What stood behind `base` in each of the states passed, for those that had it: the text is about
    /// to be unknown but for the letters typed last, and the states are kept the same way.
    private func statesOfTheBurst(behind base: Substring) -> [String] {
        earlier.compactMap { state -> String? in
            for count in 0...min(state.count, Self.mostTypedSinceUnknown) {
                let typed = String(state.suffix(count))
                if Self.end(of: base + typed) == state { return typed }
            }
            return nil
        }
    }

    /// The texts the keys passed through since `read`, which shows `part` of what was typed into the
    /// unknown text. With the letters typed and deleted again on the way: left out, `doesnt` with two
    /// slips put right inside it was one slip behind when the app showed the other one.
    private func statesPassed(from part: String, shownBy read: String) -> [String] {
        let base = read.dropLast(part.count)
        // In a burst longer than what is kept, the states no longer begin at the same place and `part` is
        // none of them. The letters still there are then all that can be put behind the read.
        guard let first = unknown.passed.firstIndex(of: part) else {
            let rest = unknown.typed.dropFirst(part.count)
            return (0..<rest.count).map { read + rest.prefix($0) } + statesStillToShow(behind: read + rest)
        }
        return unknown.passed[first...].map { base + $0 }
    }

    private static func statesFromTheFirstVisit(to read: String?, in earlier: [String], textNow: String?) -> [String] {
        guard let read, let textNow, end(of: read) == end(of: textNow),
              let first = earlier.firstIndex(of: end(of: read)) else { return [] }
        return Array(earlier[first...])
    }

    private mutating func remember(_ state: String) {
        earlier.append(Self.end(of: state))
        if earlier.count > Self.mostEarlierStates { earlier.removeFirst(earlier.count - Self.mostEarlierStates) }
    }

    /// The end of `text` as it is compared: its last characters.
    private static func end(of text: String) -> String {
        String(text.suffix(comparedTailLength))
    }

    /// `next` without a break just typed behind another, in an app that tells the two as one. Only that one: the
    /// blocks of a quoted message further up do have two breaks between them.
    private func asTheAppTells(_ next: String) -> String {
        tellsBlankLinesOnce && next.last?.isNewline == true && next.dropLast().last?.isNewline == true ? String(next.dropLast()) : next
    }

    /// `text` with line breaks in a row told as one.
    private static func withSingleBreaks(_ text: String) -> String {
        var told: [Character] = []
        for character in text where !(character.isNewline && told.last?.isNewline == true) { told.append(character) }
        return String(told)
    }

    /// More breaks than a text as long as what is compared has blank lines.
    private static let mostBreaksLeftOut = 40
}
