import Foundation

/// File overview:
/// The spelling offers the writer typed past, kept so they can be asked once more when the writer
/// stops to think. Pure text rules; `SentenceCheckController` decides when to ask and draws the card.
///
/// Why this exists: the spelling bar for a finished word lives until the next word's first letter,
/// when the strip needs its place. For a writer who pauses after a slip that is long enough. For one
/// in the middle of a thought it is a tenth of a second or three, and the offer was then gone for
/// good. In the writer's own record four hundred finished words were offered a fix and left as
/// typed, more than half of them with the bar up for under 0.4 s; among the offers that were taken
/// one in seven was up that briefly. Whether help came depended on the pace of typing, which from
/// the outside looks like help that comes at random. Three in four of those slips were followed by
/// a pause of a second while the word was still close enough to fix.
nonisolated struct PassedOffers {
    private struct Offer {
        let typed: String
        let options: [String]
        /// The end of the text before the word: enough to know the place again, also after the
        /// start of a long field's text has shifted.
        let anchor: String
    }

    /// More slips than this in one stretch of typing make a card nobody reads; the oldest goes first.
    private static let mostRemembered = 6
    private static let anchorLength = 24
    private static let wordsShownBefore = 4
    private static let shortestWord = 3
    /// A word the writer has typed past, or kept, this many times on the card as well is theirs.
    private static let timesAsked = 2

    private var offers: [Offer] = []
    private var asked: [String: Int] = [:]

    var isEmpty: Bool { offers.isEmpty }

    /// Forgets the slips, not how often each word was asked about.
    mutating func removeAll() {
        offers.removeAll()
    }

    /// The bar was offered for `typed`, a finished word. Names, acronyms and identifiers are not
    /// kept: those are mostly the writer's own terms, and asking about them twice is nagging.
    mutating func note(typed: String, options: [String], textBefore: String) {
        guard typed.count >= Self.shortestWord, typed.allSatisfy({ $0.isLowercase || $0 == "'" || $0 == "\u{2019}" }),
              !options.isEmpty, asked[typed, default: 0] < Self.timesAsked else { return }
        let offer = Offer(typed: typed, options: options, anchor: String(textBefore.suffix(Self.anchorLength)))
        offers.removeAll { $0.typed == typed && $0.anchor == offer.anchor }
        offers.append(offer)
        if offers.count > Self.mostRemembered { offers.removeFirst() }
    }

    /// The writer answered for this word (Escape on the bar): never asked again here.
    mutating func settle(_ typed: String) {
        offers.removeAll { $0.typed == typed }
    }

    /// The slips still standing in `precedingText`, as a piece of its last line with each of them
    /// marked, or nil when there is nothing to ask now. Only with the caret after a finished word:
    /// inside one the writer wants the strip, which completes it. Not for the last word itself,
    /// whose own bar is or was just up.
    func question(in precedingText: String, isStillASlip: (String) -> Bool) -> (line: FinishedSentence, flags: [SentenceFlag])? {
        guard let last = precedingText.last, last == " " || ".!?,;:".contains(last) else { return nil }
        let reachable = precedingText.suffix(SentenceRewritePlanner.maximumBackspaces)
        // A line break in between is not typed over: in a chat box it can be a list item or a send.
        let lineStart = reachable.lastIndex(where: \.isNewline).map { reachable.index(after: $0) } ?? reachable.startIndex
        let line = precedingText[lineStart...]
        let found = offers.compactMap { offer -> (range: Range<String.Index>, offer: Offer)? in
            guard let range = Self.place(of: offer, in: precedingText), range.lowerBound >= line.startIndex,
                  precedingText[range.upperBound...].contains(where: \.isLetter), isStillASlip(offer.typed),
                  // The card retypes everything from the slip to the caret, and a chip typed again is no chip.
                  !precedingText[range.lowerBound...].contains(CurrentWordExtractor.attachment) else { return nil }
            return (range, offer)
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard let first = found.first else { return nil }

        let start = Self.start(wordsBefore: first.range.lowerBound, in: line)
        let body = String(precedingText[start...]).trimmingTrailingWhitespace()
        let flags = found.map { place in
            let from = precedingText.distance(from: start, to: place.range.lowerBound)
            let lower = body.index(body.startIndex, offsetBy: from)
            return SentenceFlag(
                range: lower..<body.index(lower, offsetBy: place.offer.typed.count), typed: place.offer.typed, options: place.offer.options
            )
        }
        let trailing = String(precedingText[start...].dropFirst(body.count))
        return (FinishedSentence(sentence: body, trailingWhitespace: trailing, precedingContext: "", isUnfinished: true), flags)
    }

    /// The card went up for these words. Each place is asked about once.
    mutating func noteAsked(_ flags: [SentenceFlag]) {
        for flag in flags {
            settle(flag.typed)
            asked[flag.typed, default: 0] += 1
        }
    }

    /// The writer took a fix on the card. That word is not one they type past, so the card for it
    /// does not count towards `timesAsked`: a habitual slip they always fix stays worth a card.
    mutating func noteFixed(_ typed: String) {
        guard let count = asked[typed] else { return }
        asked[typed] = count > 1 ? count - 1 : nil
    }

    /// Where the offer's word still stands as typed, whole, after the text it was typed after.
    private static func place(of offer: Offer, in text: String) -> Range<String.Index>? {
        guard let found = text.range(of: offer.anchor + offer.typed, options: .backwards) else { return nil }
        if found.upperBound < text.endIndex, text[found.upperBound].isLetter || text[found.upperBound].isNumber { return nil }
        let start = text.index(found.upperBound, offsetBy: -offer.typed.count)
        // With an empty or short anchor the match could start inside a longer word.
        if start > text.startIndex, text[text.index(before: start)].isLetter { return nil }
        return start..<found.upperBound
    }

    /// A few words before the slip, so the card shows where it stands.
    private static func start(wordsBefore index: String.Index, in line: Substring) -> String.Index {
        var start = index, words = 0
        while start > line.startIndex {
            let previous = line.index(before: start)
            if line[previous].isWhitespace, start < index {
                words += line[start].isWhitespace ? 0 : 1
                if words == wordsShownBefore { return start }
            }
            start = previous
        }
        // The reach can end in the middle of a word; that word is left out.
        guard start > line.base.startIndex, !line.base[line.base.index(before: start)].isWhitespace else { return start }
        return line[start..<index].firstIndex(where: \.isWhitespace).map { line.index(after: $0) } ?? index
    }
}
