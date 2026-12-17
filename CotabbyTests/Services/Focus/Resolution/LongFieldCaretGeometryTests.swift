import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

/// Where the caret is put in fields of hundreds or thousands of lines whose app gives one static
/// text per line and no character bounds. The walk over those pieces is bounded, so which of them it
/// reads decides whether the strip stands at the writer's line or at one far away.
@MainActor
final class LongFieldCaretGeometryTests: XCTestCase {
    private final class PagedField: NSView {
        static let lineHeight: CGFloat = 2
        var lines: [String] = []
        var caret = 0
        private lazy var pieces: [NSAccessibilityElement] = makePieces()
        var text: String { lines.joined(separator: "\n") }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
        override func accessibilityIdentifier() -> String { "cotabby-paged-field" }
        override func accessibilityChildren() -> [Any]? { pieces }
        override func accessibilityValue() -> Any? { text }
        override func accessibilityNumberOfCharacters() -> Int { (text as NSString).length }
        override func accessibilitySelectedTextRange() -> NSRange { NSRange(location: caret, length: 0) }
        override func accessibilityString(for range: NSRange) -> String? { (text as NSString).substring(with: range) }

        var screenFrame: NSRect { window?.convertToScreen(convert(bounds, to: nil)) ?? .zero }

        private func makePieces() -> [NSAccessibilityElement] {
            let frame = screenFrame
            return lines.enumerated().map { index, line in
                let piece = NSAccessibilityElement()
                piece.setAccessibilityRole(.staticText)
                piece.setAccessibilityValue(line)
                piece.setAccessibilityParent(self)
                piece.setAccessibilityFrame(NSRect(
                    x: frame.minX, y: frame.maxY - CGFloat(index + 1) * Self.lineHeight,
                    width: max(1, CGFloat((line as NSString).length) * 6), height: Self.lineHeight
                ))
                return piece
            }
        }

        func offset(line: Int, column: Int) -> Int {
            lines[..<line].reduce(0) { $0 + ($1 as NSString).length + 1 } + column
        }
        func line(of rect: CGRect) -> Int { Int(((screenFrame.maxY - rect.midY) / Self.lineHeight).rounded(.down)) }
    }

    private var window: NSWindow?
    override func tearDown() async throws { window?.orderOut(nil); window = nil }

    private func element(_ id: String, under root: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if AXHelper.accessibilityIdentifier(of: root) == id { return root }
        guard depth < 6 else { return nil }
        return AXHelper.childElements(of: root).lazy.compactMap { self.element(id, under: $0, depth: depth + 1) }.first
    }

    private func show(_ lines: [String]) throws -> (PagedField, AXUIElement) {
        let field = PagedField(frame: NSRect(x: 0, y: 0, width: 600, height: CGFloat(lines.count) * PagedField.lineHeight))
        field.lines = lines
        let window = NSWindow(contentRect: field.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(field)
        window.orderFrontRegardless()
        self.window = window
        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        guard let target = element("cotabby-paged-field", under: app) else { throw XCTSkip("no self AX") }
        return (field, target)
    }

    private func lineOfTheCaret(_ field: PagedField, _ target: AXUIElement) throws -> Int {
        let context = try XCTUnwrap(FocusSnapshotResolver()
            .resolveSnapshot(focusedElement: target, application: .current, focusChangeSequence: 1).context)
        return field.line(of: context.caretRect)
    }

    func test_caretIsOnItsLine_wherever_inALongField() throws {
        // #given 2,500 lines, and fields short enough to be read whole
        for (count, lines) in [(20, [3, 19]), (120, [10, 60, 119]), (2_500, [50, 150, 250, 2_499])] {
            for line in lines {
                let (field, target) = try show((0..<count).map { "row \($0) has plain words about the green box number \($0) and more" })
                // #when the caret is at the end of one of them
                field.caret = field.offset(line: line, column: (field.lines[line] as NSString).length)
                // #then it is found on that line
                XCTAssertEqual(try lineOfTheCaret(field, target), line, "line \(line) of \(count)")
                window?.orderOut(nil)
            }
        }
    }

    func test_sentenceThatRepeatsAShortLineOfThePaste_staysOnItsOwnLine() throws {
        let sentence = "Yes I think we can do that"
        for size in [10, 100, 290, 2_000] {
            // #given a paste with a line that only says `Yes`
            var paste = (0..<size).map { "Speaker \($0) says that the plan for the week looks fine to everyone" }
            paste[max(0, size - 290) + 3] = "Yes"
            for count in [1, 3, 4, sentence.count] {
                // #when the writer starts a sentence with that word below it
                let (field, target) = try show(paste + [String(sentence.prefix(count))])
                field.caret = (field.text as NSString).length
                // #then the caret is on the line being written
                XCTAssertEqual(try lineOfTheCaret(field, target), field.lines.count - 1, "'\(sentence.prefix(count))' below \(size) lines")
                window?.orderOut(nil)
            }
        }
    }
}
