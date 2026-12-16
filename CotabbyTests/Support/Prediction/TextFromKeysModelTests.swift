import XCTest
@testable import Cotabby

/// Plays a writer and an app that is behind against `TextFromKeys`, many thousand times.
///
/// Why this exists: each test next door holds one story that went wrong once. The stories nobody
/// thought of are covered here by the one thing that has to be true in all of them: when the keys say
/// what the text is, that is what the field will hold once the app has caught up. Every edit Cotabby
/// makes counts its Backspaces on that text, so a wrong one takes the writer's letters.
///
/// Every letter typed is one that was not typed before, so no read looks like another by chance. What
/// cannot be told apart even in principle (`t` typed behind `right`) has tests of its own.
final class TextFromKeysModelTests: XCTestCase {
    /// SplitMix64: the same number gives the same story on every Mac.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Story {
        var dice: Dice
        var keys = TextFromKeys()
        /// What the field holds before the caret once every key has arrived, and what it held before.
        var states = [""]
        /// The state the app shows. It never goes back to an older one.
        var shown = 0
        var told: [String] = []
        /// Return was pressed on this line, and no read has shown what it did. The keys follow it as if
        /// the line was sent: until then they tell the new line alone.
        private var lineAbove: String?
        private var nextLetter: UInt32 = 0x4E00
        private var rest = ""

        /// What this app puts behind a line at Return, or nil for a chat box that sends it.
        private var afterReturn: String?
        /// How often this writer stops, out of twenty: some never do.
        private var pauses = 1

        init(seed: UInt64) {
            dice = Dice(state: seed)
            pauses = roll(0..<4)
            afterReturn = [nil, "\n", "\n", "\n- "][roll(0..<4)]
            // A long document, whose reads are compared by their ends.
            if roll(0..<4) == 0 { states = [String((0..<250).map { _ in newLetter() })] }
            keys.settle(on: truth)
        }

        var truth: String { states[states.count - 1] }
        /// What the keys may say the text is.
        var toldText: String {
            guard lineAbove != nil, let lineBreak = truth.lastIndex(where: \.isNewline) else { return truth }
            return String(truth[truth.index(after: lineBreak)...].trimmingPrefix("- "))
        }
        private mutating func roll(_ range: Range<Int>) -> Int { Int.random(in: range, using: &dice) }

        private mutating func newLetter() -> Character {
            nextLetter += 1
            return Character(UnicodeScalar(nextLetter) ?? "x")
        }

        mutating func step() {
            if roll(0..<20) < pauses { return pause() }
            guard lineAbove == nil else { return stepOnTheNewLine() }
            switch roll(0..<22) {
            case 0..<9: type()
            case 9..<11: delete()
            case 11: moveTheCaret()
            case 12: holdDelete()
            case 13: deleteTheLine()
            case 14:
                told.append("the field went away")
                keys.loseTheField()
            case 15: pick()
            case 16: for _ in 0..<roll(20..<45) { type() }
            case 17: pressReturn()
            default: read()
            }
        }

        /// In a note the line stays and a new one begins, in a list with the marker the app puts
        /// there. In a chat box the line is sent and the box is empty.
        ///
        /// A known limit, left out here: a list marker deleted, the line joined to the one above and
        /// Return pressed again. The line without its marker, shown late, is then taken for the new
        /// one, until the next read.
        private mutating func pressReturn() {
            guard let old = keys.text, let last = old.last, !last.isNewline else { return }
            let left = afterReturn.map { old + $0 } ?? ""
            guard afterReturn != "\n- " || !states[shown...].contains(old + "\n") else { return }
            told.append("return, which leaves \(left.suffix(6).debugDescription)")
            states.append(left)
            rest = ""
            keys.jump(to: "")
            lineAbove = old
        }

        private mutating func stepOnTheNewLine() {
            switch roll(0..<10) {
            case 0..<6: type()
            case 6 where keys.text?.isEmpty == false: delete()
            default: read()
            }
        }

        private mutating func type() {
            let letter = newLetter()
            told.append("type \(letter)")
            states.append(truth + String(letter))
            keys.apply { $0 + String(letter) }
        }

        /// A known limit, left out here: a slip put right more than 128 keys into text nobody has read,
        /// in an app that has not caught up once in all that time.
        private mutating func delete() {
            guard !truth.isEmpty, keys.typedIntoTheUnknown?.count != 128 else { return }
            told.append("delete")
            states.append(String(truth.dropLast()))
            keys.apply { String($0.dropLast()) }
        }

        /// The caret goes somewhere else in the text: what stands before it is a longer or shorter part.
        ///
        /// A known limit, left out here: of two arrows in a row, a late app shows the place between them,
        /// and no read of it tells that another follows. The next read puts it right. Doubting every
        /// such read would hold the strip back after each move of the caret, in every app.
        private mutating func moveTheCaret() {
            let isAnotherMove = keys.text == nil
            let whole = truth + rest, caret = roll(0..<whole.count + 1)
            told.append("arrow to \(caret)")
            rest = String(whole.dropFirst(caret))
            states.append(String(whole.prefix(caret)))
            if isAnotherMove { shown = states.count - 1 }
            keys.apply { _ in nil }
        }

        /// The app acts on fewer repeats than the keys were told of. A key repeats after half a second
        /// held, and by then the app has shown what was typed before it.
        private mutating func holdDelete() {
            guard truth.count > 6 else { return }
            shown = states.count - 1
            let sent = roll(2..<6), taken = roll(1..<sent + 1)
            told.append("hold delete, \(taken) of \(sent)")
            for count in 1...sent {
                if count <= taken { states.append(String(truth.dropLast())) }
                keys.apply { String($0.dropLast()) }
            }
            keys.settleAfterAHeldKey()
        }

        private mutating func deleteTheLine() {
            told.append("delete line")
            states.append("")
            keys.apply(keepingStatesWhenUnknown: true) { _ in nil }
        }

        /// The app catches up, and the field has been quiet for long enough to be trusted.
        private mutating func pause() {
            told.append("pause")
            shown = states.count - 1
            lineAbove = nil
            keys.settle(on: truth)
        }

        /// Cotabby replaces the last letters, which it only does when the text is known.
        private mutating func pick() {
            guard let text = keys.text, text.count >= 3 else { return }
            let word = String((0..<3).map { _ in newLetter() })
            told.append("pick \(word)")
            let stem = String(text.dropLast(2))
            let steps = [String(text.dropLast(1)), stem, stem + word.prefix(1), stem + word.prefix(2)]
            states += steps + [stem + word]
            keys.jump(to: stem + word, through: steps)
        }

        /// The app shows some of what it had still to show, and the read is taken the way
        /// `WordPredictionController` takes one.
        private mutating func read() {
            // A text expander's 4 ms a key into an app 400 ms behind.
            shown = max(shown, states.count - 1 - 100)
            let behind = states.count - 1 - shown
            shown += behind == 0 ? 0 : roll(0..<behind + 1)
            let read = states[shown]
            told.append("read \(read.suffix(8)), \(states.count - 1 - shown) keys behind")
            if let line = lineAbove {
                if keys.placeNewLine(in: read, below: line) {
                    lineAbove = nil
                    return
                }
                guard let typed = keys.text, !typed.isEmpty, TextFromKeys.ends(read, with: typed) else { return }
                lineAbove = nil
            }
            if keys.isWaitingForAnyRead {
                // It may be from before the arrow: the pause that follows tells.
                guard !keys.isFromBeforeTheUnknown(read) else { return }
            }
            if keys.isEarlierState(read) { return }
            if keys.isShortOfTheKeys(read) {
                _ = keys.catchUp(with: read)
                return
            }
            keys.settle(on: read)
        }
    }

    func test_whateverIsTypedIntoAnAppThatIsBehind_aTextTheKeysTellIsTheRightOne() {
        // `TEST_RUNNER_COTABBY_STORIES=1000000` for a night.
        let stories = ProcessInfo.processInfo.environment["COTABBY_STORIES"].flatMap(Int.init) ?? 10_000
        var known = 0, steps = 0
        for seed in 1...UInt64(stories) {
            var story = Story(seed: seed)
            for _ in 0..<40 {
                story.step()
                steps += 1
                guard let text = story.keys.text else { continue }
                known += 1
                guard text == story.toldText else {
                    return XCTFail("""
                    seed \(seed): the keys say …\(text.suffix(12)), the field will hold …\(story.toldText.suffix(12))
                    \(story.told.joined(separator: "\n"))
                    """)
                }
            }
        }
        // Knowing nothing is never wrong, and no help to a writer.
        XCTAssertGreaterThan(Double(known) / Double(steps), 0.44)
        print("MODEL known \(known) of \(steps)")
    }
}
