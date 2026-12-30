import Foundation

/// File overview:
/// Tells whether an edit Cotabby typed blind (a pick from the word strip, an automatic spelling
/// fix) landed as meant, and when it left some of the writer's letters standing in front of the
/// word it typed, what puts that right.
///
/// Why this exists: such an edit presses Backspace once for each character it replaces, then
/// types the whole word. If the app does not act on one of those Backspaces, the word still
/// arrives and a typed letter is left in front of it: `ph` picked as `physical` reads
/// `pphysical`, `they` capitalized reads `tThey`. A recorded week showed it in 4 of 17 picks in
/// one native notes app and in none of 600 in a chat app, and two later weeks showed the same
/// after automatic fixes: the next word recorded was the first letter of the misspelling and
/// then the whole fix for 8 fixes in 4,420, always exactly one letter. On the later of the two
/// weeks that was 4 of 246 fixes in a browser and a work chat app, and none of 895 in a desktop
/// chat app. So the cause is on the app's side. The apps it happens in have their own
/// autocorrect, and in those the first Backspace after the app changed a word
/// takes the app's change back instead of deleting a character; an inline suggestion that
/// Backspace dismisses, or a key dropped under load, does the same. Which one it is cannot be
/// known from outside. What can be known is the result: after the edit the field ends in the
/// first characters of what was to be deleted, followed by the whole word that was typed. No
/// edit that landed and no in-between state of one reads like that (the Backspaces are sent
/// before the word), so it is safe to act on.
///
/// The writer does not wait for the check: they type on, and the read that shows the result
/// usually shows a letter or two of the next word as well. Those keys are known
/// (`TextFromKeys`), so the check allows for them (`tail`), and the repair types them again
/// after the word.
///
/// Pure. `WordPredictionController` remembers what the last edit was meant to leave and asks
/// this about the reads of the field after it.
nonisolated enum PickLeftover {
    /// What an edit was meant to do: the text before the characters it replaces (`stem`), those
    /// characters (`prefix`: the letters typed so far for a pick, the misspelled word and its
    /// space for a fix), and what was typed in their place (`typed`, the word and its space).
    struct Pick: Equatable, Sendable {
        let stem: String
        let prefix: String
        let typed: String

        /// The text before the caret once the edit has landed.
        var expected: String { stem + typed }

        /// The texts the field passes through while the edit's own keys land: the characters it
        /// replaces go, one at a time, then the word comes, a letter at a time in some apps. A
        /// read of any of them is the app on its way, not other text.
        var statesOnTheWay: [String] {
            let before = stem + prefix
            let going = prefix.isEmpty ? [] : (1...prefix.count).map { String(before.dropLast($0)) }
            let coming = typed.indices.dropFirst().map { stem + typed[..<$0] }
            // And the same arrival in front of a letter or two that were not deleted: an edit
            // that lost a Backspace, in an app that shows the word a letter at a time. Such a
            // read used to end the check as "other text", before the read that shows the whole
            // word behind the leftover and gets it repaired.
            let comingAfterLeftover = (0..<min(prefix.count, Self.longestLeftoverOnTheWay)).flatMap { kept in
                typed.indices.dropFirst().map { stem + prefix.prefix(kept + 1) + typed[..<$0] }
            }
            return going + coming + comingAfterLeftover
        }

        /// Every leftover seen in recorded typing was one letter.
        private static let longestLeftoverOnTheWay = 2
    }

    /// What a read of the field says about an edit.
    enum Landing: Equatable, Sendable {
        /// The field holds what the edit meant to leave.
        case landed
        /// This many of the replaced characters still stand in front of the typed word.
        case leftover(Int)
        /// The field holds one of the above without the writer's last keys: the app has not
        /// published them yet, and the next read is the one to judge.
        case onItsWay
        /// Something else altogether. The edit is not touched again.
        case other
    }

    /// How many characters the writer may have typed since the edit and still have it checked.
    /// Past this the repair would retype a good part of a sentence, and the check is given up.
    static let longestTail = 24

    /// What `read` says about `pick`, with `tail` the characters the writer's own keys have added
    /// since the edit ("" when none).
    static func landing(of pick: Pick, in read: String, followedBy tail: String = "") -> Landing {
        // The text from before the edit can read as the word with letters left in front of it: when
        // `quealways think` gives way to `always think`, the old text is `que` and then the new one.
        // Taken for a leftover, those letters were deleted twice (`ausase. always` became
        // `ausasalways`). With no key typed since, it is the app not showing the edit yet.
        if tail.isEmpty, pick.prefix != pick.typed,
           TextFromKeys.isSameText(read, pick.stem + pick.prefix) { return .onItsWay }
        for typedOn in stride(from: tail.count, through: 0, by: -1) {
            let end = pick.typed + tail.prefix(typedOn)
            let isAll = typedOn == tail.count
            if TextFromKeys.isSameText(read, pick.stem + end) { return isAll ? .landed : .onItsWay }
            guard !pick.prefix.isEmpty, read.hasSuffix(end) else { continue }
            let front = String(read.dropLast(end.count))
            for kept in 1...pick.prefix.count
            where TextFromKeys.isSameText(front, pick.stem + pick.prefix.prefix(kept)) {
                return isAll ? .leftover(kept) : .onItsWay
            }
        }
        return .other
    }

    /// Whether `read` shows the edit exactly as it was meant, with any number of the characters typed
    /// since (`tail`) after it: enough to know that it landed, though not what the field holds now.
    static func shows(_ pick: Pick, in read: String, followedBy tail: String) -> Bool {
        // See `landing`: the text from before the edit can end just like the text after it.
        guard pick.prefix == pick.typed || !TextFromKeys.isSameText(read, pick.stem + pick.prefix) else { return false }
        return (0...min(tail.count, longestTail)).contains { TextFromKeys.isSameText(read, pick.expected + tail.prefix($0)) }
    }

    /// How many of the replaced characters still stand in front of the typed word in `read`, or
    /// nil when the field does not read as an edit that lost Backspaces: it holds what the edit
    /// meant to leave, or something else altogether.
    static func lettersLeft(in read: String, after pick: Pick, followedBy tail: String = "") -> Int? {
        guard case let .leftover(kept) = landing(of: pick, in: read, followedBy: tail) else { return nil }
        return kept
    }

    /// The Backspace keys that take the leftover characters, the word and the writer's keys
    /// since out again, so the word and those keys can be typed once more on their own; nil when
    /// that number depends on the app (`BackspaceKeyCount`), and then nothing is repaired.
    static func backspaces(removing kept: Int, of pick: Pick, followedBy tail: String = "") -> Int? {
        BackspaceKeyCount.deleting(pick.prefix.prefix(kept) + pick.typed + tail)
    }
}
