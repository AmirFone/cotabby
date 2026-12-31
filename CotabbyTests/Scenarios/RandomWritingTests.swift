import XCTest
@testable import Cotabby

/// A writer who does anything at any time, in apps that behave as badly as apps do.
///
/// Why this exists: a document written by hand holds the trouble its author could think of. The
/// bugs that reached the writer were in what nobody thought of: a click while a fix was on its
/// way, in an app that froze for a moment, after a paste. Here words, slips, picks, clicks,
/// deletions, pastes and returns follow each other at random, and nothing is compared with a text
/// written beforehand. Three things are checked instead, whatever was typed:
///
/// 1. Each edit Cotabby makes is looked at as it lands. A right word is never turned into another,
///    a slip never into something that is no word, and nothing but words is touched.
/// 2. A key Cotabby keeps from the app leads to an edit. A key that does nothing is a lost key.
/// 3. Afterwards the writer types a plain slip and the start of a plain word, and is helped.
///
/// A number makes the whole session, so a failure names its number:
/// `TEST_RUNNER_COTABBY_SEED=4711 TEST_RUNNER_COTABBY_SESSIONS=1 xcodebuild test …`
@MainActor
final class RandomWriting {
    /// SplitMix64: the same number gives the same session on every Mac.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let rightWords = """
    the a to and of in is it that we for on with this was are have not but they from you will about which when there
    can people time would other make more look good think before after where right because please question morning
    meeting report today tomorrow little great small house water between another something nothing under different
    number again against system during without program problem could should around however always together going
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    static let slips = [
        "becuase", "recieve", "seperate", "tommorow", "freind", "wich", "untill", "beleive", "adress", "goverment",
        "occured", "acheive", "neccessary", "thier", "wierd", "alot", "enviroment", "calender", "begining", "realy"
    ]

    /// Pieces that are not words: each has broken some text code somewhere.
    static let oddities = [
        "👩‍👩‍👧‍👦", "🇮🇸", "👍🏽", "e\u{301}te\u{301}", "ﬁne", "日本語", "مرحبا", "שלום", "a\u{200B}b", "\u{FEFF}", "ß", "İ",
        "(", ")", "[", "]", "{", "}", "`", "\"", "'", "--", "...", "?!?!", "&&", "||", "</div>", "<br>", "\\n", "$HOME", "#42",
        "https://example.com/a?b=2&c=%20", "~/src/main.swift", "foo_bar", "fooBar", "v2.3.1", "10:30", "1,000.50", "50%", "C++",
        "e.g.", "U.S.", "I'm", "don't", "they’ve", "o'clock", "\t", "  ", "*bold*", "_it_", "- ", "1. ", "> ",
        String(repeating: "a", count: 300), String(repeating: "ab ", count: 120), "/", "\\", "@", "…", "—", "“", "”"
    ]

    /// Sessions that once failed, typed again on every run of the suite. Add the number of each new one.
    ///
    /// A number means its session only as long as the dice are asked the same questions in the same
    /// order: a step added to `step()` gives every number another session. So what a session found
    /// also gets a small test of its own, and after such a change this list starts again.
    static let seedsThatFailed: [UInt64] = [
        100204, 100247, 100268, 100274, 100282, 100295, 100317, 100333, 100551, 100646, 100788,
        110157, 110382, 110463, 110524, 110640, 110701
    ]

    let seed: UInt64
    private(set) var failures: [String] = []
    private(set) var slipsTyped = 0
    private(set) var slipsLeft = 0
    private(set) var picks = 0
    /// Picks that typed nothing because the writer typed on while the app was still behind. Right, and
    /// a key lost all the same, so they are counted.
    private(set) var picksGivenUp = 0
    private var dice: Dice
    private let writer: SimulatedWriter
    private let isWord: (String) -> Bool
    private var log: [String] = []
    private var keptKeys: [(name: String, isPick: Bool, editsBefore: Int)] = []
    private var edits = 0
    /// Tab, or Return once an arrow has moved the highlight, kept for a pick.
    private var editsAtTheLastKeptPick: Int?
    private var isPicking = false
    private var isRepairOwed = false
    private(set) var description = ""
    /// Everything that happened, in order.
    var steps: String { log.joined(separator: " · ").replacingOccurrences(of: "\n", with: " ") }

    init(seed: UInt64, writer: SimulatedWriter, isWord: @escaping (String) -> Bool) {
        (self.seed, self.writer, self.isWord) = (seed, writer, isWord)
        dice = Dice(state: seed)
        chooseTheApp()
        writer.field.onEdit = { [weak self] in self?.judge(old: $0, new: $1) }
        writer.onKeyKept = { [weak self] event, forAFix in
            guard let self, forAFix || [48, 36].contains(event.keyCode) else { return }
            if !forAFix { editsAtTheLastKeptPick = edits }
            // Two keys Cotabby keeps on purpose and types nothing for: one pressed as the strip was
            // coming down because the caret turned out to stand inside a word (the app would type a
            // tab character there), and one pressed while the field could not be read at all.
            // Keeping the word as typed is a pick that types nothing.
            if !forAFix, writer.wasOnTheWordAsTyped { return }
            // A third: the bar is up for the first letters of a word that has since become another
            // (`meetingwhi`, now `meetingwhibut`), where no word it shows fits.
            if !forAFix, isInsideAWord || isOnAWordTheBarHasLost || self.writer.field.habits.contains(.flickers) { return }
            let name = forAFix ? "the Space of a fix" : "a picking key, with \(writer.upAtTheLastKey) up,"
            keptKeys.append((name, !forAFix, forAFix ? edits - 1 : edits))
        }
        writer.onPickGivenUp = { [weak self] in self?.noteAPickGivenUp() }
    }

    private func noteAPickGivenUp() {
        picksGivenUp += 1
        if let last = keptKeys.lastIndex(where: { $0.isPick }) { keptKeys.remove(at: last) }
    }

    private var isOnAWordTheBarHasLost: Bool {
        guard let typed = writer.upAtTheLastKey.first, let word = Self.split(writer.field.before).words.last else { return false }
        return writer.field.before.hasSuffix(word) && word.count > typed.count && word.hasPrefix(typed)
    }

    private var isInsideAWord: Bool {
        writer.field.before.last?.isLetter == true && writer.field.after.first?.isLetter == true
    }

    private func chooseTheApp() {
        let lags: [(String, [TimeInterval])] = [
            ("at once", []), ("at once", []), ("30 ms", [0.03]), ("120 ms", [0.12]), ("400 ms", [0.4]),
            ("uneven", [0.02, 0.18, 0.05, 0.25, 0, 0.09, 0.3]), ("freezes", [0, 0, 0, 0, 0, 0, 0, 0, 1.2, 0, 0, 0]),
            ("freezes long", Array(repeating: 0, count: 40) + [3]),
            ("every other key late", [0, 0.15])
        ]
        let lag = lags.randomElement(using: &dice)!
        if lag.1.count == 1 { writer.field.readLag = lag.1[0] } else if !lag.1.isEmpty { writer.field.unevenLags = lag.1 }
        for habit in SimulatedField.Habit.allCases where habit != .freezes && Int.random(in: 0..<7, using: &dice) == 0 { writer.field.habits.insert(habit) }
        pace = [18, 35, 70, 70, 110].randomElement(using: &dice)!
        let habits = writer.field.habits.map(\.rawValue).sorted().joined(separator: " ")
        description = "seed \(seed), shows keys \(lag.0), key every \(pace) ms, \(habits.isEmpty ? "plain app" : habits)"
    }

    private var pace = 70

    // MARK: - Writing

    func write(steps: Int) async {
        if Int.random(in: 0..<10, using: &dice) == 0 {
            description += ", in a long document"
            writer.field.set(before: String(repeating: "Some lines were here before. \n", count: 320), after: "")
        }
        await writer.clickAtTheEnd()
        for _ in 0..<steps {
            await step()
            if failures.count >= 3 { break }
        }
        await checkRecovery()
        writer.stop()
    }

    private func step() async {
        switch Int.random(in: 0..<124, using: &dice) {
        case 100..<112: await rareStep()
        case 112..<124: await stepAroundTheKeys()
        case 0..<40: await type(Self.rightWords.randomElement(using: &dice)! + ending())
        case 40..<56: await typeSlip()
        case 56..<64: await pick()
        case 64..<70: await type(Self.oddities.randomElement(using: &dice)! + (Bool.random(using: &dice) ? " " : ""))
        case 70..<75: await note("delete") { await self.writer.backspace(Int.random(in: 1...9, using: &self.dice)) }
        case 75..<77: await note("delete word") { await self.writer.deleteWord() }
        case 77..<82: await click()
        case 82..<86: await note("arrows") { await self.writer.arrow(left: Bool.random(using: &self.dice), Int.random(in: 1...12, using: &self.dice)) }
        case 86..<89: await note("return") { await self.writer.newLine() }
        case 89..<90: await note("send") { await self.writer.sendAtOnce() }
        case 90..<92: await note("paste") { await self.writer.paste(["pasted words ", "one\ntwo\n", "x"].randomElement(using: &self.dice)!) }
        case 92..<94: await note("undo") { await self.writer.undo() }
        case 94..<95: await note("escape") { await self.writer.escape() }
        case 95..<96: await note("new box") { self.writer.field.replaceElement() }
        case 96..<98: await note("pause") { try? await Task.sleep(for: .milliseconds(Int.random(in: 100...900, using: &self.dice))) }
        default: await note("stray tab") { await self.pressPickKey { await self.writer.tab() } }
        }
    }

    /// What a writer does once a page.
    private func rareStep() async {
        let word = Self.rightWords.randomElement(using: &dice)!, count = writer.field.text.count
        switch Int.random(in: 0..<9, using: &dice) {
        case 0: await note("hold delete") { await self.writer.hold(nil, repeats: Int.random(in: 2...30, using: &self.dice)) }
        case 1: await note("hold a letter") { await self.writer.hold("o", repeats: Int.random(in: 2...20, using: &self.dice)) }
        case 2, 3: await note("option arrow") { await self.writer.jumpAWord(left: Bool.random(using: &self.dice)) }
        case 4: await note("delete line") { await self.writer.deleteLine() }
        case 5, 6:
            await note("select a word") { await self.writer.selectAWord(at: Int.random(in: 0...count, using: &self.dice)) }
            if Bool.random(using: &dice) { await type(word + " ") } else { await writer.backspace() }
        case 7:
            await type((Bool.random(using: &dice) ? Self.slips.randomElement(using: &dice)! : word).uppercased() + " ")
        default:
            // A text expander, or a very fast burst: every key within a few milliseconds of the last.
            let usual = pace
            pace = 4
            await type((0..<8).map { _ in Self.rightWords.randomElement(using: &dice)! }.joined(separator: " ") + ". ")
            pace = usual
        }
    }

    /// What is not plain typing and happens all day: words that arrive without a key, another box and
    /// back, a pick taken with the mouse or thought better of at once.
    private func stepAroundTheKeys() async {
        let word = Self.rightWords.randomElement(using: &dice)!
        switch Int.random(in: 0..<9, using: &dice) {
        case 0, 1:
            log.append("dictate")
            // Nobody speaks a sentence within a split second of a key, and no key tells of the text:
            // in an app that is behind it is seen when the app shows it, and not before.
            try? await Task.sleep(for: .milliseconds(700))
            await writer.settle()
            writer.field.appear(["some words said aloud ", "👍", "and then we left. "].randomElement(using: &dice)!)
            await writer.settle()
        case 2, 3:
            log.append("another box")
            writer.field.switchBoxes()
            await type([word + " ", String(word.prefix(2)), ""].randomElement(using: &dice)!)
            if Bool.random(using: &dice) { writer.field.switchBoxes() }
        case 4:
            await type(String(word.prefix(2)))
            for _ in 0..<3 { await note("tab again") { await self.pressPickKey { await self.writer.tab() } } }
        case 5:
            await type(String(word.prefix(2)))
            await writer.settle()
            let slot = Int.random(in: 0...2, using: &dice)
            await note("click slot \(slot)") { await self.pressPickKey { _ = await self.writer.clickASlot(slot) } }
        case 6:
            await pick()
            await note("thought better") { await self.writer.undo() }
        case 7:
            await pick()
            await note("delete the pick") { await self.writer.backspace(Int.random(in: 1...4, using: &self.dice)) }
            await type([",", " ", ".", "s "].randomElement(using: &dice)!)
        default:
            await note("select all") { await self.writer.selectAll() }
            await type(word + " ")
        }
    }

    private func ending() -> String { [" ", " ", " ", " ", " ", ", ", ". ", "? ", "\n", ""].randomElement(using: &dice)! }

    private func type(_ text: String) async {
        log.append("type \(text.prefix(24).debugDescription)")
        for character in text {
            // Two fingers roll: now and then a key follows the last within a few milliseconds.
            let roll = Int.random(in: 0..<12, using: &dice) == 0
            writer.pace = .milliseconds(roll ? 4 : max(4, pace + Int.random(in: -pace / 3...pace / 3, using: &dice)))
            await writer.type(String(character))
        }
    }

    private func typeSlip() async {
        let slip = Self.slips.randomElement(using: &dice)!
        // Only a slip that stands by itself counts as one Cotabby has to fix.
        let standsAlone = writer.field.before.last?.isWhitespace ?? true, isAtTheEnd = writer.field.after.isEmpty
        await type(slip + " ")
        guard standsAlone, isAtTheEnd, writer.field.habits.isDisjoint(with: [.flickers]) else { return }
        slipsTyped += 1
        if Bool.random(using: &dice) {
            await writer.settle()
            if writer.field.before.hasSuffix(slip + " ") { slipsLeft += 1 }
        }
    }

    private func pick() async {
        let word = Self.rightWords.randomElement(using: &dice)!
        await type(String(word.prefix(Int.random(in: 1...3, using: &dice))))
        picks += 1
        let slot = Int.random(in: 0...3, using: &dice)
        log.append("pick \(slot)")
        await pressPickKey { if slot == 0 { await self.writer.tab() } else { await self.writer.chooseSlot(slot) } }
    }

    private func pressPickKey(_ press: () async -> Void) async {
        isPicking = true
        await press()
        // A pick held for the app's late text is typed a moment later.
        if Bool.random(using: &dice) { await writer.settle() }
        isPicking = false
    }

    private func click() async {
        let count = writer.field.text.count
        let offset = Bool.random(using: &dice) ? count : Int.random(in: 0...count, using: &dice)
        await note("click at \(offset) of \(count)") { await self.writer.clickAtOnce(at: offset) }
    }

    private func note(_ what: String, _ action: () async -> Void) async {
        log.append(what)
        await action()
    }

    // MARK: - Checking

    /// `TEST_RUNNER_COTABBY_TRAIL=1`: the keys, reads and edits before each failure.
    private static let showsTrail = ProcessInfo.processInfo.environment["COTABBY_TRAIL"] != nil

    private func fail(_ what: String) {
        failures.append("\(what)\n    \(description)\n    lately: \(log.suffix(14).joined(separator: " · "))\(Self.showsTrail ? "\n    trail: " + writer.field.trail.joined(separator: "\n      ") : "")")
    }

    private static func split(_ text: some StringProtocol) -> (words: [String], between: [String]) {
        var words: [String] = [], between = [""]
        for character in text {
            if character.isLetter || character.isNumber || "'’".contains(character) {
                if words.count < between.count { words.append("") }
                words[words.count - 1].append(character)
            } else {
                if between.count == words.count { between.append("") }
                between[between.count - 1].append(character == "\u{00A0}" ? " " : character)
            }
        }
        return (words, between)
    }

    private func judge(old: String, new: String) {
        edits += 1
        // What such an edit leaves is put right by the next one, which is looked at.
        if writer.field.hasLostABackspace {
            isRepairOwed = true
            return log.append("edit that lost a Backspace")
        }
        if isRepairOwed, old.count == new.count + 1, old.indices.contains(where: { old[..<$0] + old[old.index(after: $0)...] == new }) {
            isRepairOwed = false
            return log.append("repair")
        }
        let shared = zip(old, new).prefix { $0 == $1 }.count
        // From the start of the word the first change is in.
        let start = old.prefix(shared).lastIndex(where: \.isWhitespace).map { old.distance(from: old.startIndex, to: $0) + 1 } ?? 0
        let was = old.dropFirst(start), now = new.dropFirst(start)
        log.append("edit \(was.suffix(40).debugDescription) -> \(now.suffix(40).debugDescription)")
        var (oldWords, newWords) = (Self.split(was).words, Self.split(now).words)
        // A sentence that gets its capital is the same words, whatever was up.
        // (Its Space too, when that was kept back and typed with the fix.)
        if was.lowercased() == now.lowercased() || was.lowercased() + " " == now.lowercased() { return }
        // `alot` and two words run together get their space: the same letters, one space more.
        if oldWords.joined().lowercased() == newWords.joined().lowercased(), newWords.count >= oldWords.count { return }
        // With nothing up there was nothing to pick: what is typed then is a fix nobody asked for.
        if isPicking && !writer.upAtTheLastKey.isEmpty || editsAtTheLastKeptPick == edits - 1 {
            if isTheBarsWordBehindTheNextOne(was: was, now: now) || isTheCardsEarlierWord(old: oldWords, new: newWords) { return }
            // The key can have been given up and the edit be the fix of a later word.
            if writer.upAtTheLastKey.isEmpty, faultsOfAFix(was: was, now: now).isEmpty { return }
            // A pick may change the word at the caret or add one. Whatever is before that stays.
            let kept = max(0, oldWords.count - 1)
            if Array(oldWords.prefix(kept)).map({ $0.lowercased() }) != Array(newWords.prefix(kept)).map({ $0.lowercased() }) {
                fail("a pick changed an earlier word: \(was.debugDescription) -> \(now.debugDescription)")
            }
            oldWords.removeFirst(kept); newWords.removeFirst(min(kept, newWords.count))
            // A name the strip knows is no dictionary word, so a pick is held to what was on screen.
            let marks = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
            let typed = now.trimmingCharacters(in: marks).lowercased()
            let isOne = writer.upAtTheLastKey.contains { typed.hasSuffix($0.lowercased()) } || writer.bar.words.contains { typed.hasSuffix($0.lowercased()) }
            // A fix can land while the pick's key is on its way; it is judged like any other.
            if !isOne, oldWords.last.map({ !Self.slips.contains($0.lowercased()) }) ?? true {
                fail("a pick typed what was not on screen: \(was.debugDescription) -> \(now.debugDescription), up was \(writer.upAtTheLastKey)")
            }
            return
        }
        faultsOfAFix(was: was, now: now).forEach { fail($0) }
    }

    /// What is wrong with an edit nobody asked for.
    private func faultsOfAFix(was: Substring, now: Substring) -> [String] {
        let (oldWords, newWords) = (Self.split(was).words, Self.split(now).words)
        guard oldWords.count == newWords.count else {
            return ["an edit changed how many words there are: \(was.debugDescription) -> \(now.debugDescription)"]
        }
        var faults: [String] = []
        for (word, fixed) in zip(oldWords, newWords) where word.lowercased() != fixed.lowercased() {
            if Self.rightWords.contains(word.lowercased()) { faults.append("a right word was changed: \(word) -> \(fixed)") }
            if !isWord(fixed) { faults.append("a word became no word: \(word) -> \(fixed)") }
        }
        let (oldBetween, newBetween) = (Self.split(was).between.joined(), Self.split(now).between.joined())
        if newBetween != oldBetween, newBetween != oldBetween + " " {
            faults.append("an edit changed more than words: \(was.debugDescription) -> \(now.debugDescription)")
        }
        return faults
    }

    /// A pick from the bar with the next word already begun: the bar's own word became one the bar
    /// showed, and what was typed behind it is there as it was.
    /// The pause card fixes a word typed past, wherever it stands: that one word is on the card, and so is what
    /// it became.
    private func isTheCardsEarlierWord(old: [String], new: [String]) -> Bool {
        let changed = zip(old, new).filter { $0 != $1 }
        guard old.count == new.count, changed.count == 1, let (typed, fixed) = changed.first else { return false }
        let up = writer.upAtTheLastKey.map { $0.lowercased() }
        return up.contains(typed.lowercased()) && up.contains(fixed.lowercased())
    }

    private func isTheBarsWordBehindTheNextOne(was: Substring, now: Substring) -> Bool {
        guard let typed = writer.upAtTheLastKey.first, let found = was.range(of: typed, options: .backwards) else { return false }
        let since = was[found.upperBound...]
        guard since.contains(where: \.isWhitespace), since.count <= 12 else { return false }
        // But for a capital the app had given the next word's first letter.
        return writer.upAtTheLastKey.dropFirst().contains { (was[..<found.lowerBound] + $0 + since).lowercased() == now.lowercased() }
    }

    /// Whatever happened, a plain slip is fixed and a plain word gets its strip.
    private func checkRecovery() async {
        writer.pace = .milliseconds(70)
        await writer.settle()
        for key in keptKeys where key.editsBefore >= edits { fail("\(key.name) was kept and nothing was typed") }
        guard failures.isEmpty, !writer.field.habits.contains(.flickers) else { return }
        log.append("— recovery")
        await writer.clickAtTheEnd()
        await writer.type("\nwe have definately ")
        await writer.settle()
        await writer.settle()
        if !writer.field.before.hasSuffix("definitely ") { fail("afterwards a slip was not fixed: \(writer.field.before.suffix(30).debugDescription)") }
        await writer.type("peopl")
        // Not as long as a frozen app takes twice over: a strip left alone for five seconds goes away.
        for _ in 0..<40 where !writer.strip.isUp { try? await Task.sleep(for: .milliseconds(100)) }
        guard !writer.strip.isUp else { return }
        let bar = writer.bar.words
        await writer.type("e ")
        await writer.settle()
        fail("afterwards there was no strip (\(writer.lastReasonForNoStrip); bar \(bar)): \(writer.field.before.suffix(30).debugDescription)")
    }
}

extension SuggestionCoordinatorSpellingModelTests {
    /// A few numbers on every run of the suite; `TEST_RUNNER_COTABBY_SESSIONS=500` for a night.
    func test_randomWriting_neverHarmsTheText_andAlwaysRecovers() async throws { try await writeAtRandom() }

    /// The same sessions in apps that stop reporting for a second or two at a time as well.
    func test_randomWriting_inAppsThatFreeze_neverHarmsTheText_andAlwaysRecovers() async throws { try await writeAtRandom(appsFreeze: true) }

    /// Random session 100317, read by read: the box was no text field for one read before the last letter of a
    /// slip, and the last read before the Space had the caret from before that letter.
    func test_replyBoxGoneForOneRead_thenACaretALetterBack_theSlipIsNotFixedALetterShort() async throws {
        // #given
        let texts = await textsLeft { writer, gap in
            let field = writer.field
            await writer.type("We have beginin")
            await writer.settle()
            field.tellsOnlyWhenAsked = true
            field.tellThereIsNoTextField()
            field.tell(before: "We have beginin")
            await writer.type("g", then: .milliseconds(1))
            field.tell(before: "We have begining")
            try? await Task.sleep(for: gap)
            field.tell(before: "We have beginin", after: "g")
            try? await Task.sleep(for: .milliseconds(70))

            // #when
            await writer.type(" ")
        }

        // #then not `We have bbegin in `
        XCTAssertEqual(texts.subtracting(["We have begining ", "We have beginning "]), [])
    }

    /// Random session 15, read by read: a line deleted and the next typed into an app six keys behind, with a read
    /// between two others that is older than both. Text stands behind the caret.
    func test_lineDeleted_andTheNextTypedInASlowApp_theFirstWordsCapitalIsNotTypedOverTheSecond() async throws {
        // #given
        let texts = await textsLeft { writer, gap in
            let field = writer.field
            let above = "See you there\n", behind = " as before"
            field.set(before: above + "An old line", after: behind)
            await writer.settle()
            try? await Task.sleep(for: .milliseconds(450))
            field.tellsOnlyWhenAsked = true
            await writer.deleteLine()
            await writer.type("under ")
            for (reads, key) in [(["", "u"], "f"), (["", "un"], "r"), (["und"], "o"), (["unde"], "m"), (["under", "unde", "under"], " ")] {
                reads.forEach { field.tell(before: above + $0, after: behind) }
                await writer.type(key, then: key == " " ? gap : writer.pace)
            }

            // #when
            field.tell(before: above + "under ", after: behind)
            try? await Task.sleep(for: .milliseconds(70))
        }

        // #then not `underUnder `
        XCTAssertEqual(texts.subtracting(["See you there\nunder from ", "See you there\nUnder from "]), [])
    }

    /// Random session 15, read by read: two Deletes in an app that is behind, and a read between them with the caret
    /// a letter back, which looks like the first Delete done.
    func test_twoDeletes_withACaretALetterBackBetweenThem_noCapitalIsTypedOverTheLineAbove() async throws {
        // #given
        let texts = await textsLeft { writer, gap in
            let field = writer.field
            field.set(before: "It was weird \nother. ", after: "")
            await writer.clickAtTheEnd()
            field.tellsOnlyWhenAsked = true
            await writer.backspace()
            field.tell(before: "It was weird \nother.", after: " ")
            try? await Task.sleep(for: gap)

            // #when
            await writer.backspace()
            field.tell(before: "It was weird \nother. ")
            try? await Task.sleep(for: .milliseconds(70))
        }

        // #then not `It was weirdOther. `
        XCTAssertEqual(texts, ["It was weird \nother"])
    }

    /// What `write` leaves in the field for each gap between two of its reads: which of them Cotabby acts on
    /// depends on the milliseconds between them.
    private func textsLeft(_ write: @escaping @MainActor (SimulatedWriter, Duration) async -> Void) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            for milliseconds in stride(from: 0, through: 120, by: 4) {
                guard let writer = try? makeWriter(session: .steady) else { XCTFail("no writer"); continue }
                group.addTask { @MainActor in
                    writer.pace = .milliseconds(70)
                    await write(writer, .milliseconds(milliseconds))
                    writer.field.tellsOnlyWhenAsked = false
                    await writer.settle()
                    await writer.settle()
                    writer.stop()
                    return writer.field.before
                }
            }
            return await group.reduce(into: []) { texts, text in if let text { texts.insert(text) } }
        }
    }

    private func writeAtRandom(appsFreeze: Bool = false) async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = environment["COTABBY_SEED"].flatMap(UInt64.init)
        let count = environment["COTABBY_SESSIONS"].flatMap(UInt64.init) ?? 16
        // A number asked for by name means that session and those after it, and no others.
        let seeds = first.map { Array($0..<$0 + count) } ?? RandomWriting.seedsThatFailed + Array(1...count)
        let checker = NSSpellChecker.shared, tag = NSSpellChecker.uniqueSpellDocumentTag()
        let isWord: (String) -> Bool = { word in
            word.contains(where: \.isNumber) || checker.checkSpelling(
                of: word, startingAt: 0, language: "en_US", wrap: false, inSpellDocumentWithTag: tag, wordCount: nil
            ).location == NSNotFound
        }
        // `TEST_RUNNER_COTABBY_REPEAT=24`: the same session that often, for what depends on timing.
        let times = environment["COTABBY_REPEAT"].flatMap(Int.init) ?? 1
        var waiting = (0..<times).flatMap { _ in seeds }[...], slips = 0, left = 0, failed = 0, picks = 0, givenUp = 0
        let writersAtOnce = environment["COTABBY_WRITERS"].flatMap(Int.init) ?? 11
        func session(_ seed: UInt64) async -> RandomWriting? {
            guard let writer = try? makeWriter(session: .steady) else { return nil }
            let writing = RandomWriting(seed: seed, writer: writer, isWord: isWord)
            // Not one of the habits thrown for: that would give every number another session.
            if appsFreeze { writer.field.habits.insert(.freezes) }
            await writing.write(steps: 60)
            return writing
        }
        await withTaskGroup(of: RandomWriting?.self) { group in
            for seed in waiting.prefix(writersAtOnce) { group.addTask { @MainActor in await session(seed) } }
            waiting = waiting.dropFirst(writersAtOnce)
            while let done = await group.next() {
                if let seed = waiting.popFirst() { group.addTask { @MainActor in await session(seed) } }
                guard let writing = done else { XCTFail("no writer"); continue }
                slips += writing.slipsTyped; left += writing.slipsLeft
                picks += writing.picks; givenUp += writing.picksGivenUp
                if !writing.failures.isEmpty { failed += 1 }
                writing.failures.forEach { XCTFail("RANDOM \($0)") }
                if first != nil { print("SESSION \(writing.description); left \(writing.slipsLeft) of \(writing.slipsTyped); failed \(writing.failures.count); \(writing.steps)") }
            }
        }
        print("RANDOM sessions \(seeds.count * times) failed \(failed) slips \(slips) seen left \(left) picks \(picks) given up \(givenUp)")
        // More than this and giving up has become the way a pick ends in a late app.
        XCTAssertLessThan(Double(givenUp), 2 + Double(picks) * 0.05)
    }
}
