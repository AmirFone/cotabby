import AppKit
import SwiftUI
import XCTest
@testable import Cotabby

/// Times the main-thread work of drawing Cotabby's panels. The numbers are printed, never asserted:
/// they differ between Macs. Nothing here is visible: the strip's window is never ordered front, and
/// the indicator is placed far outside every screen.
@MainActor
final class PanelDrawSpeedTests: XCTestCase {
    private static let rounds = 300
    private static let offscreen = CGRect(x: -20_000, y: -20_000, width: 2, height: 18)
    private static let words = ["canonical", "consider", "continue", "control", "confirm"]

    func test_speed_stripDrawnAgainWithTheSameWords() {
        let strip = StripUnderTest()
        strip.draw(Self.words, selected: 0)

        time("strip-same-words-reassigned") { _ in
            strip.model.content = .words(Self.words)
            strip.model.selectedIndex = 0
            strip.layOut()
        }
        time("strip-same-words-updated") { _ in
            strip.model.update(content: .words(Self.words), selectedIndex: 0)
            strip.layOut()
        }
        time("strip-new-words") { round in
            strip.draw(round.isMultiple(of: 2) ? Self.words : ["the", "then", "there", "these", "they"], selected: 0)
        }
    }

    func test_speed_indicatorShownAgainForTheSameField() {
        let controller = ActivationIndicatorController()
        defer { controller.hide(reason: "test over") }
        let field = CGRect(x: -20_000, y: -20_000, width: 400, height: 120)

        time("indicator-same-field") { _ in
            controller.show(enabled: true, caretRect: Self.offscreen, inputFrameRect: field)
        }

        // #then the icon is where it was before the size was kept: against the field's left edge
        let expected = CGRect(x: field.minX - 14, y: field.midY - 7, width: 14, height: 14)
        XCTAssertTrue(NSApp.windows.contains { $0.isVisible && $0.frame == expected })
    }

    func test_updateAnnouncesOnlyWhatChanged() {
        // #given a strip already showing its words
        let model = CandidateListViewModel()
        model.update(content: .words(Self.words), selectedIndex: 0)
        var announcements = 0
        let subscription = model.objectWillChange.sink { announcements += 1 }
        defer { subscription.cancel() }

        // #when the same words and slot come again, then each value changes once
        model.update(content: .words(Self.words), selectedIndex: 0)
        XCTAssertEqual(announcements, 0)
        model.update(selectedIndex: 1)
        model.update(content: .words(["canonical"]), selectedIndex: 1, acceptKeyLabel: "Tab")
        model.update(acceptKeyLabel: "Right")

        // #then
        XCTAssertEqual(announcements, 3)
        XCTAssertEqual(model.content, .words(["canonical"]))
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertEqual(model.acceptKeyLabel, "Right")
    }

    /// The view after a skipped write must be the view after a repeated one, state for state.
    func test_stripLooksTheSameWhetherEqualValuesAreWrittenOrSkipped() throws {
        let assigned = StripUnderTest()
        let updated = StripUnderTest()
        let states: [([String], Int)] = [
            (Self.words, 0), (Self.words, 0), (Self.words, 2), (["the", "then"], 1),
            (["the", "then"], -1), (["the", "then"], -1), (Self.words, 0)
        ]

        var pictures: Set<Data> = []

        for (words, selected) in states {
            assigned.draw(words, selected: selected)
            updated.model.update(content: .words(words), selectedIndex: selected)

            XCTAssertEqual(assigned.layOut(), updated.layOut())
            let picture = try updated.picture()
            XCTAssertEqual(try assigned.picture(), picture, "\(words) \(selected)")
            pictures.insert(picture)
        }
        // Without this the comparison could pass on pictures that never change.
        XCTAssertEqual(pictures.count, 4)
    }

    private func time(_ name: String, _ body: (Int) -> Void) {
        for round in 0..<20 { body(round) }
        var samples: [Duration] = []
        let clock = ContinuousClock()
        for round in 0..<Self.rounds {
            samples.append(clock.measure { body(round) })
        }
        samples.sort()
        let median = Double(samples[samples.count / 2].components.attoseconds) / 1e15
        let total = samples.reduce(Duration.zero, +)
        let mean = Double(total.components.seconds) * 1000 / Double(Self.rounds)
            + Double(total.components.attoseconds) / 1e15 / Double(Self.rounds)
        print("SPEED \(name): \(String(format: "%.4f", median)) ms (mean \(String(format: "%.4f", mean)))")
    }
}

/// The strip's view as the panel controller hosts it, in a window that is never ordered front.
@MainActor
private struct StripUnderTest {
    let model = CandidateListViewModel()
    let host: NSHostingView<CandidateListView>
    private let window: NSWindow

    init() {
        host = NSHostingView(rootView: CandidateListView(model: model, onSelect: { _ in }))
        host.sizingOptions = [.intrinsicContentSize]
        window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 400, height: 60),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
    }

    func draw(_ words: [String], selected: Int) {
        model.content = .words(words)
        model.selectedIndex = selected
        layOut()
    }

    @discardableResult
    func layOut() -> CGSize {
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    func picture() throws -> Data {
        host.setFrameSize(layOut())
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }
}
