import Foundation

/// File overview:
/// How long the focused field is still believed to be there after an app failed to answer a read
/// of it.
///
/// Why this exists: every read is a request to the app in front with 50 ms to answer
/// (`AXHelper.pollMessagingTimeout`). A request that goes unanswered and a request answered with
/// "nothing has focus" both reach `FocusTracker` as "no field", and it published both the same
/// way. Everything built on the field then let go of it: the word strip came down, the text the
/// keys had left was forgotten, the field got a new number. A chat app that is busy for a moment
/// (drawing a reply, loading a thread) misses that 50 ms now and then while the writer's caret has
/// not moved at all. The strip flickered away under the writer's eyes, and Tab pressed in that
/// moment had no strip to pick from, so it went to the app and moved its focus to the next button.
///
/// So a capture that found no field is not believed when the app left a question unanswered while
/// it was made, the same app is still in front, and a field was seen a moment ago. The snapshot
/// already published stays, which every reader already copes with (an app that shows a key late
/// looks the same). The moment is bounded: an app that keeps not answering has lost its field
/// after `longestNanoseconds`, and an answer that says the field is gone, or another app in
/// front, is believed at once.
///
/// Pure and small. `FocusTracker` owns one, tells it when a capture saw a field, and asks it when
/// a capture saw none.
nonisolated struct UnansweredReadGrace: Equatable, Sendable {
    /// As long as a host is believed to be behind the keys at all
    /// (`WordPredictionController.longestHostLagNanoseconds`).
    static let longestNanoseconds: UInt64 = 1_200_000_000

    private var fieldLastSeenAt: UInt64?

    /// A capture at `now` (uptime nanoseconds) read a field.
    mutating func noteFieldSeen(at now: UInt64) {
        fieldLastSeenAt = now
    }

    /// A capture that found no field was believed: there is nothing left to keep.
    mutating func noteFieldGone() {
        fieldLastSeenAt = nil
    }

    /// Whether a capture at `now` that did read a field is believed.
    ///
    /// The reader looks for the field among the focused element, two of its ancestors and their
    /// children, and takes the first that answers everything. That is how a web page's wrapper
    /// leads to its editable. It is also how, when the focused text view misses its 50 ms on
    /// one question, the one-line search field next to it in the same window answers in its
    /// place: a read of another element's text and kind, under the same focus. The strip that
    /// was standing then belonged to "a one-line field", where Tab is the app's key, and the
    /// Tab pressed in that moment went to the app with the ring on a word.
    ///
    /// So a field that is another element than the one published for the same focus is not
    /// believed when the app left a read unanswered while it was found. Bounded like the other
    /// case: after `longestNanoseconds` without a believed read, whatever answers is the field.
    /// The caller does not call `noteFieldSeen` for a capture this turns away.
    ///
    /// What the two questions mean, because both have a wrong answer that looks right:
    /// - `isSameFocus`: the element the system names as focused is the one it named at the
    ///   last believed read. Not "the field has the same number": a stand-in is of another kind
    ///   and place, which is exactly what gives a field a new number, so by that test a
    ///   stand-in was never under the same focus and was always believed.
    /// - `isSameElement`: the read is of the same element, or of one of the same kind in the
    ///   same place. Some apps hand out a new element for a field that has not changed
    ///   (a web editor redrawing itself), and a field that grows a line keeps its element.
    ///   Neither is a stand-in, and turning those away left a slow app's good reads unused.
    func believesField(leftUnanswered: Bool, isSameFocus: Bool, isSameElement: Bool, at now: UInt64) -> Bool {
        guard leftUnanswered, isSameFocus, !isSameElement, let seen = fieldLastSeenAt, now >= seen else { return true }
        return now - seen >= Self.longestNanoseconds
    }

    /// Whether the text of a capture is believed, when it shows the same field as before.
    ///
    /// A capture asks the app several questions, and the text is put together from the answers:
    /// where the caret is, how long the text is, the characters on each side. When one of them
    /// goes unanswered the capture still comes back with a field, and with a hole where that
    /// answer belonged: the text before the caret empty, or the text after it. Nothing marks the
    /// hole. To everything that reads the snapshot it is a field the writer just emptied, and
    /// a strip that was on screen for a word typed a second ago found, at Tab, that "the field
    /// had changed" and typed nothing.
    ///
    /// So a side of the caret that had text and now has none (`lostText`) is not believed when
    /// one of the reads the text is made from went unanswered (`textLeftUnanswered`), for as
    /// long as an unanswered read is believed to be a busy app. A field the writer really emptied
    /// in that moment is seen by the next capture, a few milliseconds later.
    ///
    /// Only the text reads count. The first version of this rule doubted the text whenever any
    /// read of the capture went unanswered, and a capture asks far more about geometry than about
    /// text (frames, caret bounds, a walk over up to two hundred nodes). In a busy chat app one of
    /// those is unanswered in a good share of captures, and each such capture after Return hid
    /// the emptied field for up to `longestNanoseconds`: no strip for the first word of the next
    /// message, and the sent line still standing for everything that waits for the field to empty.
    func believesText(textLeftUnanswered: Bool, lostText: Bool, at now: UInt64) -> Bool {
        guard textLeftUnanswered, lostText, let seen = fieldLastSeenAt, now >= seen else { return true }
        return now - seen >= Self.longestNanoseconds
    }

    /// Whether the field last seen is kept although the capture at `now` found none.
    /// `leftUnanswered`: the app failed to answer at least one read during that capture.
    func keepsField(leftUnanswered: Bool, sameApplication: Bool, at now: UInt64) -> Bool {
        guard leftUnanswered, sameApplication, let seen = fieldLastSeenAt, now >= seen else { return false }
        return now - seen < Self.longestNanoseconds
    }
}
