import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

/// Times one focus capture (`FocusSnapshotResolver.resolveSnapshot`, run on every publish poll and
/// timer tick) against a real AppKit field in the test host, and records which tree reads it makes.
/// Self-process Accessibility has no IPC, so the times understate what a busy host app costs; the
/// read counts are what carry over.
@MainActor
final class FocusReadSpeedTests: XCTestCase {
    private static var window: NSWindow?
    private static var textView: NSTextView?
    private static var elements: (text: AXUIElement, scroll: AXUIElement)?

    private static let identifier = "cotabby-speed-field"
    private static let scrollIdentifier = "cotabby-speed-scroll"
    private static let prose: String = {
        let sentence = "The canonical pipeline reads each record, checks it and writes the result to the store. "
        return String(String(repeating: sentence, count: 80).prefix(6_000)) + "and then we conside"
    }()

    private func fieldElements() throws -> (text: AXUIElement, scroll: AXUIElement) {
        if let elements = Self.elements { return elements }
        if Self.window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 120, y: 120, width: 640, height: 480),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = "Cotabby speed test host"
            let scroll = ContainerScrollView(frame: NSRect(x: 10, y: 10, width: 620, height: 200))
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
            textView.string = Self.prose
            textView.font = NSFont.systemFont(ofSize: 13)
            textView.setAccessibilityIdentifier(Self.identifier)
            scroll.documentView = textView
            scroll.hasVerticalScroller = true
            scroll.setAccessibilityIdentifier(Self.scrollIdentifier)
            window.contentView?.addSubview(scroll)
            // A chat window's worth of sibling nodes, so the child arrays are not trivially small.
            for index in 0..<40 {
                let label = NSTextField(labelWithString: "Message \(index) in the thread")
                label.frame = NSRect(x: 10, y: 220 + CGFloat(index) * 6, width: 300, height: 6)
                window.contentView?.addSubview(label)
            }
            window.orderFrontRegardless()
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (Self.prose as NSString).length, length: 0))
            Self.window = window
            Self.textView = textView
        }

        let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            var text: AXUIElement?
            var scroll: AXUIElement?
            Self.find(under: app, depth: 0, text: &text, scroll: &scroll)
            if let text, let scroll {
                Self.elements = (text, scroll)
                return (text, scroll)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        throw XCTSkip("Self-process AX is unavailable in this environment")
    }

    private static func find(under element: AXUIElement, depth: Int, text: inout AXUIElement?, scroll: inout AXUIElement?) {
        guard depth <= 8 else { return }
        switch AXHelper.accessibilityIdentifier(of: element) {
        case identifier: text = element
        case scrollIdentifier: scroll = element
        default: break
        }
        for child in AXHelper.childElements(of: element) {
            find(under: child, depth: depth + 1, text: &text, scroll: &scroll)
        }
    }

    private func measure(_ name: String, calls: Int = 400, _ body: () -> Void) {
        for _ in 0..<20 { body() }
        let clock = ContinuousClock()
        var best = Duration.seconds(3_600)
        for _ in 0..<5 {
            let elapsed = clock.measure {
                for _ in 0..<calls { body() }
            }
            best = min(best, elapsed)
        }
        let milliseconds = Double(best.components.attoseconds) / 1e15 + Double(best.components.seconds) * 1_000
        print("SPEED \(name): \(String(format: "%.4f", milliseconds / Double(calls))) ms")
    }

    private func signature(_ snapshot: FocusSnapshot) -> String {
        guard let context = snapshot.context else { return snapshot.capability.summary }
        return [
            snapshot.capability.summary, context.role, context.subrole ?? "-",
            "\(context.precedingText.utf16.count)", String(context.precedingText.suffix(20)), context.trailingText,
            "\(context.selection)", "\(context.caretRect)", "\(String(describing: context.inputFrameRect))",
            "\(context.caretSource)", "\(context.caretQuality)", "\(context.textIsWhole)", "\(context.textBeginsMidField)"
        ].joined(separator: " | ")
    }

    func test_speed_captureOfTheFocusedField() throws {
        let elements = try fieldElements()
        let resolver = FocusSnapshotResolver()
        var snapshot: FocusSnapshot?

        measure("capture-focused-field") {
            snapshot = resolver.resolveSnapshot(
                focusedElement: elements.text, application: .current, focusChangeSequence: 1)
        }

        let resolved = try XCTUnwrap(snapshot)
        print("SPEEDOUT focused: \(signature(resolved))")
        XCTAssertEqual(resolved.capability, .supported)
        XCTAssertEqual(resolved.context?.precedingText, Self.prose)
        XCTAssertEqual(resolved.context?.trailingText, "")
    }

    func test_speed_captureThroughAWrapper() throws {
        let elements = try fieldElements()
        let resolver = FocusSnapshotResolver()
        var snapshot: FocusSnapshot?

        measure("capture-through-wrapper") {
            snapshot = resolver.resolveSnapshot(
                focusedElement: elements.scroll, application: .current, focusChangeSequence: 2)
        }

        let resolved = try XCTUnwrap(snapshot)
        print("SPEEDOUT wrapper: \(signature(resolved))")
        XCTAssertEqual(resolved.capability, .supported)
        XCTAssertEqual(resolved.context?.precedingText, Self.prose)
    }

    func test_capture_ofAFocusedFieldThatQualifiesNeverAsksForItsNeighbours() throws {
        // #given a focused text field inside a scroll view that also holds a scroll bar
        let elements = try fieldElements()
        let resolver = FocusSnapshotResolver()
        ContainerScrollView.childReads = 0

        // #when
        let snapshot = resolver.resolveSnapshot(
            focusedElement: elements.text, application: .current, focusChangeSequence: 3)
        print("SPEED neighbour-child-reads-per-capture: \(ContainerScrollView.childReads)")

        // #then the field answers for itself
        XCTAssertEqual(snapshot.capability, .supported)
        XCTAssertEqual(ContainerScrollView.childReads, 0)
    }
}

private final class ContainerScrollView: NSScrollView {
    static var childReads = 0

    override func accessibilityChildren() -> [Any]? {
        Self.childReads += 1
        return super.accessibilityChildren()
    }
}
