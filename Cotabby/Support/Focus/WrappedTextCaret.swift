import AppKit
import CoreText

/// File overview:
/// Works out where the caret is in a piece of text that wrapped over several lines, when the app
/// tells the frame of the whole piece and nothing about its lines or letters.
///
/// Teams is such an app: asked for the frame of a letter, or which line it is on, it answers with
/// empty values. A message that wrapped then had only the message box to go by. The word strip was
/// placed by a guess that laid the message out in that box, with the quoted message above a reply
/// laid out in front of it, and it jumped whenever a read went from one line to the guess.
///
/// The frame says more than it seems to. Its height is a whole number of lines, and its width is that
/// of the widest line. So the text is laid out here in the frame alone: the number of lines at
/// which the letters fill the frame's height gives the line height, and the widest line gives the exact
/// size of the letters. Where one line was seen before the text wrapped, both are known beforehand. No question to the app is needed.
///
/// Pure apart from remembering the last layout: the field is read several times for each key, and the
/// text between two of them is mostly the same. `AXTextGeometryResolver` is the only caller.
@MainActor
enum WrappedTextCaret {
    /// The caret's frame (2 points wide, one line tall) at `offset` UTF-16 units into `text`, which is
    /// drawn in `frame` (Cocoa coordinates). Nil when the text and the frame do not go together.
    /// `seen` is a line of this field from before the text wrapped, nil when none was seen.
    static func rect(at offset: Int, in text: String, frame: CGRect, seen: SeenLine? = nil) -> CGRect? {
        guard let layout = layout(of: text, in: frame, seen: seen), offset >= 0, offset <= text.utf16.count else { return nil }
        // At a break the caret stands where the next letter goes, except behind the last one.
        let index = layout.lines.lastIndex { $0.start <= offset } ?? 0
        let line = layout.lines[index]
        let distance = CTLineGetOffsetForStringIndex(line.line, offset, nil) * layout.scale
        return CGRect(
            x: min(frame.minX + distance, frame.maxX),
            y: frame.maxY - CGFloat(index + 1) * layout.lineHeight,
            width: 2,
            height: layout.lineHeight
        )
    }

    /// What a text on one line tells about the lines of this field.
    struct SeenLine: Equatable {
        let height: CGFloat
        /// How large the letters are drawn, against the size they are measured at here.
        let scale: CGFloat

        /// Nil for a text too short to measure letters by.
        @MainActor
        init?(text: String, frame: CGRect) {
            guard text.utf16.count >= 12, lineHeights.contains(frame.height) else { return nil }
            let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: measuredSize)]).width
            guard width > 0 else { return nil }
            (height, scale) = (frame.height, frame.width / width)
        }
    }

    private struct Line {
        let start: Int
        let line: CTLine
    }

    private struct Layout {
        let lines: [Line]
        let lineHeight: CGFloat
        /// From the size the text was measured at to the size it is drawn at.
        let scale: CGFloat
    }

    private struct Question: Equatable {
        let text: String
        let frame: CGRect
        let seen: SeenLine?
    }

    private static var last: (question: Question, layout: Layout?)?

    private static func layout(of text: String, in frame: CGRect, seen: SeenLine?) -> Layout? {
        let question = Question(text: text, frame: frame, seen: seen)
        if let last, last.question == question { return last.layout }
        let layout = makeLayout(question)
        last = (question, layout)
        return layout
    }

    /// Longer than any message that fits a chat box, and short enough to lay out between two keys.
    private static let longestText = 6_000
    private static let measuredSize: CGFloat = 14
    /// The size of the letters next to the height of their line. Chat boxes draw 14 point letters in
    /// lines of 19 or 20; the widest line corrects what this is off by.
    private static let letterSizeInLine: CGFloat = 0.72
    private static let lineHeights: ClosedRange<CGFloat> = 11...60

    private static func makeLayout(_ question: Question) -> Layout? {
        let (text, frame) = (question.text, question.frame)
        guard !text.isEmpty, text.utf16.count <= longestText, frame.width > 20, frame.height >= lineHeights.lowerBound else {
            return nil
        }
        let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: measuredSize)])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        func starts(scale: CGFloat, upTo most: Int) -> [Int]? {
            // Half a point more, or the widest line, which fills the width, breaks on a rounding error.
            lineStarts(typesetter, length: string.length, width: (frame.width + 0.5) / scale, upTo: most)
        }
        func made(_ starts: [Int], count: Int) -> Layout {
            layout(typesetter, starts: starts, length: string.length, lineHeight: frame.height / CGFloat(count), width: frame.width)
        }
        if let seen = question.seen {
            let count = max(1, Int((frame.height / seen.height).rounded()))
            if let starts = starts(scale: seen.scale, upTo: count), starts.count == count {
                return made(starts, count: count)
            }
        }
        // More lines in the same height are smaller letters, which need fewer lines. So the two
        // counts cross once, and the search can stop there.
        let fewest = max(1, Int((frame.height / lineHeights.upperBound).rounded(.up)))
        let most = Int(frame.height / lineHeights.lowerBound)
        for count in fewest...max(fewest, most) {
            let scale = frame.height / CGFloat(count) * letterSizeInLine / measuredSize
            guard let starts = starts(scale: scale, upTo: count) else { continue }
            // One line more or less is a word that only just fits. Further apart, this is another text.
            guard count - starts.count <= 1 else { return nil }
            return made(starts, count: count)
        }
        return nil
    }

    /// Where each line starts, or nil when the text needs more than `most` lines.
    private static func lineStarts(_ typesetter: CTTypesetter, length: Int, width: CGFloat, upTo most: Int) -> [Int]? {
        var starts: [Int] = []
        var start = 0
        while start < length {
            guard starts.count < most else { return nil }
            starts.append(start)
            start += max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
        }
        return starts
    }

    private static func layout(
        _ typesetter: CTTypesetter, starts: [Int], length: Int, lineHeight: CGFloat, width: CGFloat
    ) -> Layout {
        var widest: CGFloat = 0
        let lines = starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : length
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
            let drawn = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            widest = max(widest, CGFloat(drawn))
            return Line(start: start, line: line)
        }
        return Layout(lines: lines, lineHeight: lineHeight, scale: widest > 0 ? width / widest : 1)
    }
}
