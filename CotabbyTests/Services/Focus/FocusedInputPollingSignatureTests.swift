import XCTest
@testable import Cotabby

/// Which reads of the focused field are reads of one and the same field.
///
/// The frames are Onesheet's, a notes app whose whole sheet is one web text area: it grows with every
/// new row, and it moves and resizes for half a second when another section opens.
final class FocusedInputPollingSignatureTests: XCTestCase {
    private let sheet = CGRect(x: 0, y: 401, width: 640, height: 733)

    private func signature(
        element: String = "sheet", frame: CGRect?, role: String = "AXTextArea", process: Int32 = 7
    ) -> FocusedInputPollingSignature {
        FocusedInputPollingSignature(context: FocusedInputSnapshot(
            applicationName: "Onesheet", bundleIdentifier: "com.example.onesheet", processIdentifier: process,
            elementIdentifier: element, role: role, subrole: nil,
            caretRect: .zero, inputFrameRect: frame, caretSource: "test", caretQuality: .exact, observedCharWidth: nil,
            precedingText: "", trailingText: "", selection: NSRange(location: 0, length: 0), isSecure: false
        ))
    }

    func test_aFieldThatGrowsARow_isTheSameField() {
        // #given the sheet before Return, #when it is one row taller
        let taller = CGRect(x: 0, y: 363, width: 640, height: 771)

        // #then
        XCTAssertTrue(signature(frame: taller).isSameField(as: signature(frame: sheet)))
    }

    func test_aFieldThatMovesWhileASectionOpens_isTheSameFieldAtEveryStep() {
        // #given a read on each frame of the movement
        let steps = (0...12).map { signature(frame: sheet.offsetBy(dx: 0, dy: CGFloat($0) * -9).insetBy(dx: 0, dy: CGFloat($0))) }

        // #then
        for (before, after) in zip(steps, steps.dropFirst()) { XCTAssertTrue(after.isSameField(as: before)) }
    }

    func test_aFieldWhoseFrameWentUnanswered_isTheSameField() {
        XCTAssertTrue(signature(frame: nil).isSameField(as: signature(frame: sheet)))
        XCTAssertTrue(signature(frame: sheet).isSameField(as: signature(frame: nil)))
    }

    func test_aNewElementInTheSamePlace_isTheSameField() {
        // Some hosts hand out a new element for a field that stays where it is.
        XCTAssertTrue(signature(element: "another", frame: sheet).isSameField(as: signature(frame: sheet)))
    }

    func test_anotherElementSomewhereElse_isAnotherField() {
        XCTAssertFalse(signature(element: "another", frame: sheet.offsetBy(dx: 0, dy: 40)).isSameField(as: signature(frame: sheet)))
    }

    func test_aRecycledIdentifierFarFromTheOldField_isAnotherField() {
        // #given two lines of a form, #when macOS reuses the first one's identifier for the second
        let first = CGRect(x: 20, y: 500, width: 200, height: 22), second = first.offsetBy(dx: 0, dy: -60)

        // #then
        XCTAssertFalse(signature(frame: second).isSameField(as: signature(frame: first)))
    }

    func test_anotherAppOrKindOfField_isAnotherField() {
        XCTAssertFalse(signature(frame: sheet, process: 8).isSameField(as: signature(frame: sheet)))
        XCTAssertFalse(signature(frame: sheet, role: "AXTextField").isSameField(as: signature(frame: sheet)))
    }
}
