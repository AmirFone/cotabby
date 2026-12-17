import Foundation

/// File overview:
/// Pure helper that pulls the trailing word out of the text before the caret. Used by the typo
/// gate to decide whether to suppress a completion or offer a correction, and again at accept time
/// to recompute how many characters to delete from the *live* field.
///
/// We intentionally do not lean on `NSLinguisticTagger` or `NLTokenizer` here. Both pull in language
/// detection that is overkill for the "is the cursor inside or just after a word" question. A
/// whitespace walk is faster, deterministic, and easy to reason about.
enum CurrentWordExtractor {
    struct Result: Equatable, Sendable {
        let word: String
        /// Number of extended grapheme clusters in the word. This is the count the inserter needs:
        /// one Delete keypress removes one user-perceived character, so deleting the word back to its
        /// start takes exactly this many backspaces.
        let characterCount: Int
        /// True when the word is one of several joined by a dot or a slash (`name` in `users.name`).
        /// Such text is as often a name or an identifier as prose, so a fix may be offered there
        /// but is never made without asking.
        var isJoined = false
    }

    /// Returns the trailing word at the cursor, or `nil` when:
    ///  - the cursor is on (or just after) whitespace (so there is no "current word"),
    ///  - the trailing token is implausible as natural language (URL, code, all-caps acronym,
    ///    digits), where `NSSpellChecker` would over-flag,
    ///  - the trailing token is too short (single-letter words are too noisy to act on).
    static func extract(from precedingText: String) -> Result? {
        guard let lastCharacter = precedingText.last, !lastCharacter.isWhitespace else {
            return nil
        }

        // Walk back to the previous whitespace boundary; that is the start of the trailing word.
        // A mention chip or an inline picture is a boundary too: a word typed straight after one
        // read as a single token with it, which no dictionary knows and no check starts at.
        var startIndex = precedingText.endIndex
        while startIndex > precedingText.startIndex {
            let prior = precedingText.index(before: startIndex)
            if precedingText[prior].isWhitespace || precedingText[prior] == attachment {
                break
            }
            startIndex = prior
        }

        // A long dash stands between two clauses, with or without spaces: in `done—teh` the word
        // at the caret is `teh`. Left whole, the run was no word to any checker, so a slip
        // against a dash was never fixed.
        if let dash = precedingText[startIndex...].lastIndex(where: longDashes.contains) {
            startIndex = precedingText.index(after: dash)
        }

        // An opening bracket in front of the word is not part of it: `(teh` is the word `teh`, to
        // be checked like any other. Only at the very front, so `print(teh` is still code.
        let token = precedingText[startIndex..<precedingText.endIndex]
            .drop(while: leadingOpeners.contains)
        // Words joined by a dot or a slash (`users.name`, `read/write`): the word at the caret is the
        // last of them. A hyphenated token stays whole when it has no other mark, because the
        // dictionary knows hyphenated words (`well-knwon` → well-known).
        if token.contains(where: { $0 == "." || $0 == "/" }) {
            guard let last = joinedWords(in: token)?.last, isPlausibleNaturalWord(String(last)) else { return nil }
            return Result(word: String(last), characterCount: last.count, isJoined: true)
        }
        // Two clauses with the space after the comma missed (`great,thnaks`). Read as one token they
        // were no word to any checker, and the bar offered one word for both (`waveform` for
        // `was,from`). The word at the caret is the one after the mark. It is offered a fix and
        // never changed unasked, like the words above: a comma with no space is also how code and
        // lists of codes are written.
        if let mark = token.lastIndex(where: clauseMarks.contains) {
            let last = String(token[token.index(after: mark)...])
            guard token[..<mark].last?.isLetter == true, isPlausibleNaturalWord(last) else { return nil }
            return Result(word: last, characterCount: last.count, isJoined: true)
        }
        let word = String(token)
        guard isPlausibleNaturalWord(word) else {
            return nil
        }
        return Result(word: word, characterCount: word.count)
    }

    /// The marks a writer puts between two words and a space after. When the space is missed, the
    /// next word starts right behind the mark.
    private static let clauseMarks: Set<Character> = [",", ";", "!", "?"]

    /// Punctuation that can follow a word without being part of it. Apostrophes are excluded because
    /// they belong to contractions and possessives (`dogs'`). A slash or a hyphen right after a
    /// word finishes it like a comma does (`recieve/`, `teh-`), so the word is still checked.
    static let trailingPunctuation: Set<Character> = [",", ";", ":", ".", "!", "?", ")", "]", "\"", "”", "/", "-", "—", "–"]

    /// The marks in `trailingPunctuation` that join the word to the next one (`receive/send`,
    /// `well-known`) instead of ending a clause. A pick keeps them and types no space after them.
    static let marksThatContinueTheWord: Set<Character> = ["/", "-", "—", "–"]

    /// What a web editor reports in place of something that is not text: a mention chip, an
    /// inline picture, an emoji drawn as an image. It ends the word before it and starts the one
    /// after it, but it is not read as a space (`InvisibleTextBreaks`): a space after a word is
    /// something Cotabby deletes and types again when it fixes that word, and a chip deleted that
    /// way does not come back.
    static let attachment: Character = "\u{FFFC}"

    /// Marks that open something in front of a word without being part of it. Not the quotation
    /// marks: a word in quotes is often quoted for how it is spelled (`the field is called
    /// "adress"`). With its quote kept, the token is no word to the spelling checker and is left
    /// alone, which is what such a word wants.
    static let leadingOpeners: Set<Character> = ["("]

    /// The marks that join words with no space between them.
    static let joiningMarks: Set<Character> = [".", "/", "-"]

    /// The marks that join words for the word strip: the same, and the underscore, so `my_na`
    /// completes `name` as `my-na` does. Not for spelling: a slip inside `snake_case` is usually
    /// an identifier in code, and the spelling engine leaves those alone.
    static let stripJoiningMarks: Set<Character> = joiningMarks.union(["_"])

    /// The long dashes. They are typed between two clauses, with spaces or without (`done—then`),
    /// and macOS writes one for two hyphens in a row. A word begun against one is the first word
    /// of the next clause, not the second half of a compound.
    static let longDashes: Set<Character> = ["—", "–"]

    /// The marks that open something a word is then begun against, with no space: a quote or a
    /// bracket (`("th`). Only when they follow a space or start the text; after a letter the
    /// same quote closes what it opened.
    static let openingMarks: Set<Character> = ["\"", "(", "“", "‘"]

    /// Whether the next word is suggested right after `mark`, the last character of `text`,
    /// with no letter of it typed yet. The same places a word begun against the mark is
    /// completed, one key earlier:
    /// - after a dot, a slash, a hyphen or an underscore that joins plain words (`name.`,
    ///   `read/`, `follow-`, `my_`). Not in a web address, a path, a file name or a number.
    /// - after a long dash typed against a word, which is followed by the next clause. Not
    ///   after one that follows a number (`5–`), which is a range.
    /// - after an opening quote or bracket.
    ///
    /// A dot used to be left out: most dots end a sentence, and the word after those comes a
    /// space later. But the writer who types `name.folder` got nothing at the dot, where every
    /// other joining mark offered the next word, and the strip went away for one key at every
    /// sentence end only to come back at the space. Now it stays, with the words that follow
    /// the word before the dot.
    static func opensTheNextWord(_ mark: Character, in text: String) -> Bool {
        if longDashes.contains(mark) { return text.dropLast().last?.isLetter == true }
        if openingMarks.contains(mark) { return text.dropLast().last?.isWhitespace ?? true }
        return stripJoiningMarks.contains(mark) && endsInJoinedWords(text)
    }

    /// The letters after the last hyphen of `word`: what the writer is typing in a compound that
    /// is not finished (`kn` in `well-kn`). The whole word when it has no hyphen.
    static func partBeingTyped(of word: String) -> Substring {
        guard let hyphen = word.lastIndex(of: "-") else { return Substring(word) }
        return word[word.index(after: hyphen)...]
    }

    /// What follows a dot in a file name or a web address. A token with one of these is not words
    /// joined by a dot, and nothing in it is a spelling mistake.
    private static let fileAndDomainEndings: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "dev", "ai", "co", "uk", "us", "ca", "de", "app",
        "txt", "md", "pdf", "png", "jpg", "jpeg", "gif", "svg", "csv", "tsv", "json", "xml", "html", "htm", "css",
        "js", "ts", "tsx", "jsx", "py", "rb", "go", "rs", "swift", "java", "kt", "sql", "yml", "yaml", "toml", "sh",
        "zip", "gz", "tar", "dmg", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "log", "plist", "lock",
        "cpp", "hpp", "cc", "cxx", "cs", "php", "lua", "scala", "dart", "mjs", "cjs", "scss", "sass", "less", "vue",
        "svelte", "ipynb", "ini", "cfg", "conf", "env", "tf", "hcl", "bak", "tmp", "pem", "crt", "dll", "dylib",
        "exe", "iso", "heic", "heif", "webp", "bmp", "tiff", "psd", "mp3", "mp4", "mov", "avi", "mkv", "wav",
        "flac", "m4a", "rtf", "odt", "epub", "xz", "tgz", "rar", "jar", "apk", "ipa", "pkg", "deb", "rpm", "whl",
        "xyz", "ly", "fm", "tv", "gg", "info", "biz", "shop", "site", "online", "tech", "cloud"
    ]

    /// True when the text ends in plain words joined by dots, slashes or hyphens, the last of them
    /// possibly not started yet (`users.na`, `read/`); false for a web address, a path or a file name.
    /// The word strip asks this to decide whether a word begun against a mark is prose.
    static func endsInJoinedWords(_ text: String) -> Bool {
        let token = text[(text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex)...]
        return joinedWords(in: token, allowingOpenEnd: true, marks: stripJoiningMarks) != nil
    }

    /// The words of a token made of plain words joined by single dots, slashes or hyphens
    /// (`users.name`, `schema.table.column`, `read/write`), or nil for anything else: a web address,
    /// a path, a file name, a version number, an email address. The caller acts on the words of such
    /// a token one at a time; everything else with these marks in it is left alone, as before.
    ///
    /// - Parameter allowingOpenEnd: accept a token that ends in its mark (`read/`), giving an empty
    ///   last word, for the caller that wants to suggest what comes next.
    static func joinedWords(
        in token: Substring, allowingOpenEnd: Bool = false, marks: Set<Character> = joiningMarks
    ) -> [Substring]? {
        let words = token.split(omittingEmptySubsequences: false) { marks.contains($0) }
        guard words.count >= 2, token.filter({ $0 == "/" }).count <= 1, words[0].lowercased() != "www" else { return nil }
        for (index, word) in words.enumerated() {
            let isOpenEnd = allowingOpenEnd && index == words.count - 1
            guard !word.isEmpty || isOpenEnd,
                  word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) else { return nil }
            if index > 0, token[token.index(before: word.startIndex)] == ".", fileAndDomainEndings.contains(word.lowercased()) {
                return nil
            }
        }
        return words
    }

    /// Like `extract(from:)`, but tolerates exactly one trailing space so a *just-finished* word
    /// (the user typed the word and then pressed space) is still surfaced as the trailing word, and
    /// sets aside punctuation typed right after it (`teh,` → word `teh`, punctuation `,`), so a typo
    /// before a comma or period is still caught. Returns the word, how many trailing spaces were
    /// skipped (0 or 1), and the punctuation between them.
    ///
    /// This is what lets an offered correction survive the user pressing space: the word is still
    /// recognized, the green fix stays acceptable, and the accept path knows to preserve the space.
    /// Two or more trailing spaces (the user has moved on), a tab or a line break, or no plausible
    /// word before the space all return nil. Only a single space from `wordFinishingSpaces` is
    /// tolerated.
    /// The word at or just before the caret, with what separates it from the caret.
    struct TrailingWord: Equatable, Sendable {
        let result: Result
        /// The space after the word exactly as the field holds it, or empty when there is none. Kept
        /// as text, not as a count, because a replacement types it back: a non-breaking space the
        /// writer (or the host) put there must not come back as a plain one.
        let trailingSpace: String
        let trailingPunctuation: String

        var trailingSpaceCount: Int { trailingSpace.count }
    }

    /// The characters a field can hold for the one space that finishes a word: the plain space and
    /// the non-breaking ones. They are not only typography. Chromium stores the last space of a line
    /// in an editable page as U+00A0 until the next letter is typed (measured: `teh` then Space reads
    /// back as `teh\u{00A0}`), so a rule that knew only the plain space never checked a word in such
    /// a field. The same three are treated as a space by `AXTextGeometryResolver`.
    static let wordFinishingSpaces: Set<Character> = [" ", "\u{00A0}", "\u{202F}", "\u{2007}"]

    static func extractTrailingWord(from precedingText: String) -> TrailingWord? {
        var text = Substring(precedingText)
        var space = ""
        if let last = text.last, wordFinishingSpaces.contains(last) {
            text = text.dropLast()
            space = String(last)
            // A second trailing whitespace means the caret is no longer adjacent to a finished word.
            if text.last?.isWhitespace == true { return nil }
        }
        var punctuation = ""
        while let last = text.last, trailingPunctuation.contains(last), punctuation.count < 3 {
            punctuation.insert(last, at: punctuation.startIndex)
            text = text.dropLast()
        }
        // Two hyphens may stand in the field as one dash, so no edit can be counted across
        // them (`TypoCorrectionReplacementPlanner.plan` refuses). A word in front of them is
        // not offered a fix either: the bar came up, took the key that picked, and typed nothing.
        guard !punctuation.contains("--") else { return nil }
        guard let found = extract(from: String(text)) else { return nil }
        var result = found
        if let opened = wordOfAnOpenQuotation(found, closedBy: punctuation) { result = opened }
        return TrailingWord(result: result, trailingSpace: space, trailingPunctuation: punctuation)
    }

    /// The quotes that open a quotation in front of a word.
    static let openingQuotes: Set<Character> = ["\"", "“", "‘"]

    /// The word without its opening quote, when the quotation is still open after it.
    ///
    /// `extract` keeps an opening quote with the word, because a word in quotes is often quoted for
    /// how it is spelled (`it is called "adress"`), and a quote kept makes it no word to any
    /// checker. But that word closes its quote. The first word of a quotation finished by a space
    /// or a comma (`she said “recieve it`) is mostly the writer's own word, and a slip typed right
    /// after an opening quote got no help at all. It is offered a fix (`opensAQuotation`). Nil when the quote closes, or there is none.
    private static func wordOfAnOpenQuotation(_ found: Result, closedBy punctuation: String) -> Result? {
        guard let first = found.word.first, openingQuotes.contains(first),
              !punctuation.contains(where: { $0 == "\"" || $0 == "”" || $0 == "’" }) else { return nil }
        let word = String(found.word.dropFirst())
        guard isPlausibleNaturalWord(word) else { return nil }
        return Result(word: word, characterCount: word.count, isJoined: found.isJoined)
    }

    /// Whether the trailing word stands right after an opening quote that is still open. Whether
    /// the writer is quoting someone or showing a spelling cannot be told until the quote closes,
    /// so the gate offers a fix there and leaves the word as it is.
    static func opensAQuotation(_ precedingText: String) -> Bool {
        textBeforeTrailingWord(in: precedingText)?.last.map(openingQuotes.contains) == true
    }

    /// Everything before the trailing word (and its punctuation and space), or nil when there is none.
    static func textBeforeTrailingWord(in precedingText: String) -> String? {
        guard let trailing = extractTrailingWord(from: precedingText) else { return nil }
        let tail = trailing.result.word.count + trailing.trailingPunctuation.count + trailing.trailingSpaceCount
        return String(precedingText.dropLast(tail))
    }

    /// The lowercased word right before the trailing word (and its optional trailing space), used as
    /// the left context for bigram ranking. Nil at the start of the text or across sentence
    /// punctuation, where the previous word says nothing about the next one.
    static func wordBeforeTrailingWord(in precedingText: String) -> String? {
        var text = Substring(precedingText)
        // The same space `extractTrailingWord` sets aside. Skipping only a plain one would leave a
        // non-breaking space in place, and the walk below would then return the trailing word itself
        // as its own left context.
        if let last = text.last, wordFinishingSpaces.contains(last) { text = text.dropLast() }
        // A mention chip or an inline picture is a boundary here as in `extract`: glued to a
        // word, it used to be walked over as one of its letters, and the word before that was
        // given as the left context.
        while let last = text.last, !last.isWhitespace, last != attachment { text = text.dropLast() }
        while let last = text.last, last.isWhitespace { text = text.dropLast() }
        guard let last = text.last, last.isLetter || last == "'" else { return nil }
        var start = text.endIndex
        while start > text.startIndex {
            let prior = text.index(before: start)
            if text[prior].isWhitespace || text[prior] == attachment { break }
            start = prior
        }
        // Apps that curl the apostrophe as it is typed give `don’t`; the tables have `don't`.
        let word = text[start...].replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .punctuationCharacters).lowercased()
        return word.isEmpty || !word.allSatisfy({ $0.isLetter || $0 == "'" }) ? nil : word
    }

    /// Whether the caret is inside text the writer marked as code with Markdown backticks: in a
    /// fenced block (a line starting with three backticks opens one, the next such line closes
    /// it), or after an odd number of backticks on the current line (`Run `git comit`).
    ///
    /// `extract` turns down a token with a backtick in it, so the first word of an inline span is
    /// left alone; but once a space ended it, every later word of the span read as prose and a
    /// slip-like command or flag was changed unasked. The spelling gate offers fixes inside code
    /// and never makes one.
    ///
    /// A fence line is three backticks; with another backtick after them the line is an inline
    /// span. A fence with a language name (one word) only ever opens a block. With more words behind
    /// it, it is a closing fence the writer typed on after: read as an opening one, it made all
    /// the rest of the message code.
    ///
    /// Long text arrives without its beginning, and the cut can fall inside a block. Counted from
    /// there, every fence is taken for its opposite, and all the prose below a pasted page of
    /// Markdown read as code. For such a text (`beginsMidField`) `startsInsideABlock` settles which
    /// side it begins on. A text that was read whole begins outside, whatever it looks like.
    ///
    /// Read as UTF-8 bytes: the backtick and the line feed are ASCII, which never occurs inside
    /// another character's bytes, and this runs at every finished word over a field of 8,192
    /// units or more. Text with no backtick in it, nearly all of it, costs one scan for that byte.
    static func isInsideMarkedCode(_ precedingText: String, beginsMidField: Bool = false) -> Bool {
        let bytes = precedingText.utf8
        guard bytes.contains(backtick) else { return false }
        let lines = bytes[...].split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        let fences = lines.indices.compactMap { index in fence(in: lines[index]).map { (line: index, opens: $0 == .opening) } }
        var isInFence = beginsMidField && startsInsideABlock(lines: lines, fences: fences)
        for fence in fences { isInFence = fence.opens || !isInFence }
        // On a fence's own line the caret is in its language name after an opening fence, and
        // past the block after a closing one.
        if fences.last?.line == lines.indices.last { return isInFence }
        return isInFence || (lines.last ?? bytes[...]).lazy.filter { $0 == backtick }.count % 2 == 1
    }

    private static let backtick = UInt8(ascii: "`")

    private enum Fence {
        /// Three backticks and a language name.
        case opening
        /// Three backticks alone, which open a block or close one.
        case bare
    }

    private static func isBlank(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r")
    }

    private static func fence(in line: Substring.UTF8View) -> Fence? {
        let marked = line.drop(while: isBlank)
        guard marked.prefix(3).elementsEqual(repeatElement(backtick, count: 3)) else { return nil }
        let name = marked.drop { $0 == backtick }.drop(while: isBlank)
        guard !name.contains(backtick) else { return nil }
        let isOneWord = name.first.map { (UInt8(ascii: "A")...UInt8(ascii: "z")).contains($0) } == true
            && !name.reversed().drop(while: isBlank).contains(where: isBlank)
        return isOneWord ? .opening : .bare
    }

    /// Whether a text that may have lost its beginning starts inside a fenced block, from what
    /// stands around its fences: a language name opens, an empty line in front and none behind
    /// opens, the reverse closes. Each fence that shows its side votes for where the text began,
    /// since fences take turns. The last one does not vote by its empty lines: what follows it is
    /// the line being typed.
    ///
    /// With no vote either way, the line above the first fence decides. One that leads up to a block
    /// (`Here is the log:`) or is empty stands outside; anything else is most likely the end of a
    /// paste too long to be read whole, which is how most blocks that lose their beginning do.
    private static func startsInsideABlock(lines: [Substring.UTF8View], fences: [(line: Int, opens: Bool)]) -> Bool {
        let isEmpty = { (index: Int) in
            !lines.indices.contains(index) || lines[index].allSatisfy(isBlank)
        }
        var votesForInside = 0
        for (turn, fence) in fences.enumerated() {
            let followsEmpty = isEmpty(fence.line - 1)
            let opens = fence.opens || followsEmpty
            guard fence.opens || (turn < fences.count - 1 && followsEmpty != isEmpty(fence.line + 1)) else { continue }
            votesForInside += opens == (turn % 2 == 0) ? -1 : 1
        }
        guard votesForInside == 0, let first = fences.first, !first.opens, !isEmpty(first.line - 1) else { return votesForInside > 0 }
        let last = lines[first.line - 1].last { !isBlank($0) }
        return !":.?!".utf8.contains(last ?? 0)
    }

    /// Filter out tokens that are not natural-language words so we never slap a "typo" flag onto the
    /// user's variable names, URLs, mentions, or numeric values. Keep this conservative: false
    /// negatives (we miss a real typo) are fine; false positives (we flag code as a typo) are not.
    ///
    /// A token ending in punctuation (e.g. `nmae,`) is effectively rejected downstream: the spell
    /// checker's whole-word range test does not cover the trailing punctuation, so `isTypo` returns
    /// false. That keeps the "current word being typed" model intact (we only act while the caret is
    /// adjacent to the word's letters) without special-casing punctuation here.
    private static func isPlausibleNaturalWord(_ word: String) -> Bool {
        // Single letters are too noisy to act on, except the pronoun, which capitalization fixes.
        guard word.count >= 2 || word == "i" else { return false }

        let codeLikeCharacters: Set<Character> = [
            "@", "/", "\\", "_", ":", ".", "#", "<", ">",
            "(", ")", "[", "]", "{", "}",
            "$", "%", "^", "*", "=", "+", "|", "~", "`"
        ]
        for character in word {
            if character.isNumber { return false }
            if codeLikeCharacters.contains(character) { return false }
        }

        // A capital in the middle of a word after lowercase letters is an identifier
        // (`getUserName`, `isEnabled`), not prose. The first two letters are left out of the test:
        // `kKing` and `iPhone` are a Shift slip and a name, which have their own handling.
        let characters = Array(word)
        if characters.count > 2, (2..<characters.count).contains(where: { characters[$0].isUppercase && characters[$0 - 1].isLowercase }) {
            return false
        }

        // All-uppercase tokens are almost always acronyms (USA, HTTP, JSON). NSSpellChecker flags
        // many of them as typos, but correcting them is not useful here.
        let letters = word.filter { $0.isLetter }
        if !letters.isEmpty, letters.allSatisfy({ $0.isUppercase }) {
            return false
        }

        return true
    }
}

/// The exact synthetic edit needed to replace one verified trailing typo.
///
/// Keeping this as a value type lets the coordinator validate first and perform side effects second.
/// That separation matters for Accessibility-backed editors, where the field may change between the
/// original correction offer and the eventual edit.
struct TypoCorrectionReplacement: Equatable, Sendable {
    /// How many Backspace keys to post before typing `replacementText`. This is a count of keys, not
    /// of UTF-16 units and not of characters; `BackspaceKeyCount` explains why the three differ.
    let backspaceCount: Int
    let replacementText: String
}

/// How many Backspace keys delete a run of text that is already in the field.
///
/// Every edit Cotabby makes to typed text is "press Backspace N times, then type", so N decides
/// whether an edit touches only what it meant to. A host does not delete a fixed unit per key.
/// Measured with a caret after each kind of text, in an AppKit text view (`deleteBackward`) and in
/// Chromium (an editable page and a `<textarea>`):
///
/// - one Unicode scalar (`a`, `é`, `😀`): one key in both, though `😀` is two UTF-16 units.
/// - an emoji sequence (`👍🏽`, `🇺🇸`, `👨‍👩‍👧‍👦`, `1️⃣`, `❤️`): one key in both, though it is up to
///   fourteen UTF-16 units.
/// - a letter with a combining mark (`e` + U+0301), decomposed Hangul: one key in AppKit, one key
///   per scalar in Chromium.
/// - Thai and Devanagari clusters: one key per scalar in both, though Swift counts one `Character`.
///
/// So neither easy count is right. UTF-16 length is too high for every emoji, and each extra key
/// deletes a character the writer typed correctly *before* the run. `Character` count is too low
/// wherever a host deletes mark by mark, which leaves the start of the old text behind. This type
/// owns the one rule both planners need, so the measurement above lives in a single place. It exists
/// apart from the planners because they plan different edits (one word, a sentence tail) but must
/// agree exactly on this.
nonisolated enum BackspaceKeyCount {
    /// The number of Backspace keys that delete exactly `text`, or nil when that number depends on
    /// the host. A caller treats nil like a field that changed under it: it makes no edit. Missing a
    /// fix in text with decomposed accents is a small loss; a wrong count damages text.
    ///
    /// Pass the text as the field holds it now, not an earlier copy: Swift compares strings by
    /// canonical equivalence, so two strings that are `==` can still differ in how many scalars
    /// (and so how many keys) they hold.
    static func deleting(_ text: some StringProtocol) -> Int? {
        var keys = 0
        for character in text {
            let scalars = character.unicodeScalars
            // A mention chip or an inline picture reads as one scalar and is deleted with one key, but
            // the text typed again in its place is only a character, not the chip.
            let isOneScalar = scalars.count == 1 && character != CurrentWordExtractor.attachment
            guard isOneScalar || isEmojiSequence(scalars) else { return nil }
            keys += 1
        }
        return keys
    }

    private static let zeroWidthJoiner: UInt32 = 0x200D
    private static let emojiVariationSelector: UInt32 = 0xFE0F
    private static let enclosingKeycap: UInt32 = 0x20E3
    /// Tag characters spell the region of a subdivision flag (England, Scotland, Wales).
    private static let tags: ClosedRange<UInt32> = 0xE0020...0xE007F

    /// Whether a cluster of several scalars is an emoji with its modifiers, the one kind every
    /// measured host deletes with a single key. Anything else of several scalars is not vouched for.
    private static func isEmojiSequence(_ scalars: Character.UnicodeScalarView) -> Bool {
        guard let base = scalars.first, base.properties.isEmoji else { return false }
        let rest = scalars.dropFirst()
        // Digits, `#` and `*` carry the emoji property only because they start a keycap (`1️⃣`). With
        // any other tail (`1` + a combining accent) they are ordinary text.
        if base.isASCII {
            return rest.last?.value == enclosingKeycap && rest.dropLast().allSatisfy { $0.value == emojiVariationSelector }
        }
        return rest.allSatisfy { scalar in
            scalar.properties.isEmoji || scalar.value == zeroWidthJoiner || scalar.value == emojiVariationSelector
                || tags.contains(scalar.value)
        }
    }
}

/// Builds a fail-closed replacement from the latest text before the caret.
///
/// Both accepted green corrections and automatic post-Space fixes use this planner. Centralizing the
/// word-match and whitespace-preservation rules prevents the two paths from drifting and accidentally
/// deleting a different word after the user continues typing.
enum TypoCorrectionReplacementPlanner {
    static func plan(
        precedingText: String,
        expectedTypo: String,
        correctedWord: String,
        requiresTrailingSpace: Bool
    ) -> TypoCorrectionReplacement? {
        let normalizedCorrection = correctedWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedCorrection.isEmpty,
              normalizedCorrection != expectedTypo,
              let live = CurrentWordExtractor.extractTrailingWord(from: precedingText),
              live.result.word == expectedTypo,
              !requiresTrailingSpace || live.trailingSpaceCount == 1,
              // Two hyphens are one long dash in a field that makes dashes of them, and a read
              // taken a moment early still shows the two. Counted as two keys, the Backspaces
              // went one too far and took the space before the word: `to teh--` became
              // `tothe—`. How many characters stand there is not known, so nothing is typed.
              !live.trailingPunctuation.contains("--") else {
            return nil
        }

        let preserved = live.trailingPunctuation + live.trailingSpace
        // Counted on the word as the field holds it, not on `expectedTypo`: the two are equal as
        // strings, which does not promise the same scalars.
        guard let backspaceCount = BackspaceKeyCount.deleting(live.result.word + preserved) else { return nil }
        return TypoCorrectionReplacement(
            backspaceCount: backspaceCount,
            replacementText: normalizedCorrection + preserved
        )
    }

    /// The same edit when the writer has already begun the next word: `definately ho` becomes
    /// `definitely ho`. What was typed since is deleted with the word and typed again.
    ///
    /// The spelling bar stays on screen until the app has told of the next keys, so a fast writer
    /// sees it, presses Tab on it and has two letters of the next word typed by then. That Tab was
    /// taken from the app and typed nothing, and the slip stayed.
    ///
    /// Nil when more than a few letters were typed, or a line was ended: the caret is then not where
    /// the writer was looking, and a long run deleted and retyped is seen as a flicker.
    static func planBehindTheNextWord(
        precedingText: String, expectedTypo: String, correctedWord: String
    ) -> TypoCorrectionReplacement? {
        let correction = correctedWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !correction.isEmpty, correction != expectedTypo,
              let found = precedingText.range(of: expectedTypo, options: [.backwards, .literal]) else { return nil }
        let since = precedingText[found.upperBound...]
        let wordBefore = precedingText[..<found.lowerBound].last
        let spaces = CurrentWordExtractor.wordFinishingSpaces
        guard let next = since.first, spaces.contains(next) || CurrentWordExtractor.trailingPunctuation.contains(next),
              since.contains(where: spaces.contains),
              since.count <= longestRunTypedSince, !since.contains(where: \.isNewline), !since.contains("--"),
              wordBefore.map({ $0.isWhitespace || CurrentWordExtractor.leadingOpeners.contains($0) }) ?? true,
              let backspaceCount = BackspaceKeyCount.deleting(precedingText[found.lowerBound...]) else { return nil }
        return TypoCorrectionReplacement(backspaceCount: backspaceCount, replacementText: correction + since)
    }

    /// The same edit when the writer has typed more letters of the word since the bar was drawn for
    /// it: the bar for `definat` says `definitely`, and by the time of the Tab there is `definate`.
    /// The whole word as it stands is replaced, as long as those letters brought it no further from
    /// the word picked. `wich` offered as `which` and grown to `wichita` is another word.
    static func planForTheGrownWord(
        precedingText: String, expectedTypo: String, correctedWord: String
    ) -> TypoCorrectionReplacement? {
        guard let word = CurrentWordExtractor.extract(from: precedingText)?.word,
              word.count > expectedTypo.count, word.hasPrefix(expectedTypo) else { return nil }
        let distance = { (typed: String) in
            let edits = SymSpell.damerauOSA(Array(typed.lowercased()), Array(correctedWord.lowercased()), maxDistance: longestRunTypedSince)
            return edits < 0 ? Int.max : edits
        }
        guard distance(word) <= distance(expectedTypo), distance(word) < Int.max else { return nil }
        return plan(precedingText: precedingText, expectedTypo: word, correctedWord: correctedWord, requiresTrailingSpace: false)
    }

    /// What fits between a word and a Tab pressed for it, in an app that is slow to tell of keys.
    static let longestRunTypedSince = 12
}
