import XCTest
@testable import Cotabby

/// Compiled only into the copy that `Tools/mutants/run.py` makes. Tells `Broken` which test is
/// running, and ends the process at the first failure: one failing test is all it takes for a break
/// to be noticed. XCTest asks every class for its suite before the first test, which is where the
/// observer is put in place.
final class BrokenTests: XCTestCase {
    private static let observer: Observer = {
        let observer = Observer()
        XCTestObservationCenter.shared.addTestObserver(observer)
        return observer
    }()

    override class var defaultTestSuite: XCTestSuite {
        _ = observer
        return super.defaultTestSuite
    }

    func test_theObserverIsInPlace() {
        XCTAssertNotNil(Self.observer)
    }

    private final class Observer: NSObject, XCTestObservation {
        private let verdict = ProcessInfo.processInfo.environment["COTABBY_VERDICT"]

        func testCaseWillStart(_ testCase: XCTestCase) { Broken.begin(testCase.name) }
        func testCaseDidFinish(_ testCase: XCTestCase) { Broken.end(after: testCase.testRun?.testDuration ?? 0) }
        func testBundleDidFinish(_ testBundle: Bundle) {
            Broken.write()
            end("missed")
        }
        func testCase(_ testCase: XCTestCase, didRecord issue: XCTIssue) {
            end("noticed\t\(testCase.name)\t\(issue.compactDescription.prefix(200))")
        }

        private func end(_ line: String) {
            guard let verdict else { return }
            try? line.write(toFile: verdict, atomically: true, encoding: .utf8)
            _exit(0)
        }
    }
}
