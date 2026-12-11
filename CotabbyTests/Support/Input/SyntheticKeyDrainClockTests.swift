import XCTest
@testable import Cotabby

/// The clock behind "Cotabby's own keys are still going out". These lock down the one thing the
/// old estimate got wrong: a batch that is posted later than expected is not "out" until the
/// posting queue says so.
final class SyntheticKeyDrainClockTests: XCTestCase {
    private let gap: UInt64 = 4_000_000

    func test_beforeAnythingWasPosted_isDrainedLongAgo() {
        // #given a clock nothing was posted on
        let clock = SyntheticKeyDrainClock()

        // #then nothing is going out, and the last key was a long time ago
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 5_000_000_000, whilePostingAtLeast: gap), 0)
        XCTAssertEqual(clock.nanosecondsSinceDrained(at: 5_000_000_000), 5_000_000_000)
    }

    func test_batchOnTime_isDrainedWhenTheEstimateSaysAndTheQueueAgrees() {
        // #given three keys handed over, expected to take 12 ms
        var clock = SyntheticKeyDrainClock()
        clock.willPost(lastingNanoseconds: 12_000_000, at: 1_000_000_000)

        // #when half the time has gone
        // #then half is left
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 1_006_000_000, whilePostingAtLeast: gap), 6_000_000)

        // #when the queue reports the keys posted a little early and the estimate runs out
        clock.didPost(at: 1_009_000_000)

        // #then the keys are out, counted from the estimate
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 1_012_000_000, whilePostingAtLeast: gap), 0)
        XCTAssertEqual(clock.nanosecondsSinceDrained(at: 1_020_000_000), 8_000_000)
    }

    func test_batchRunningLate_isNotDrainedWhenTheEstimateRunsOut() {
        // #given three keys handed over, expected to take 12 ms
        var clock = SyntheticKeyDrainClock()
        clock.willPost(lastingNanoseconds: 12_000_000, at: 1_000_000_000)

        // #when the estimate has run out and the queue has not reported the keys posted
        let late: UInt64 = 1_030_000_000

        // #then the keys still count as going out, and no time has passed "since"
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: late, whilePostingAtLeast: gap), gap)
        XCTAssertEqual(clock.nanosecondsSinceDrained(at: late), 0)
    }

    func test_batchThatFinishedLate_countsFromWhenItReallyFinished() {
        // #given a batch the queue finished 28 ms after its estimate
        var clock = SyntheticKeyDrainClock()
        clock.willPost(lastingNanoseconds: 12_000_000, at: 1_000_000_000)
        clock.didPost(at: 1_040_000_000)

        // #then it is out, and "since" starts at the real finish
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 1_040_000_000, whilePostingAtLeast: gap), 0)
        XCTAssertEqual(clock.nanosecondsSinceDrained(at: 1_045_000_000), 5_000_000)
    }

    func test_secondBatchQueuedBehindTheFirst_keepsTheClockRunningUntilBothAreOut() {
        // #given two batches handed over one after the other
        var clock = SyntheticKeyDrainClock()
        clock.willPost(lastingNanoseconds: 8_000_000, at: 1_000_000_000)
        clock.willPost(lastingNanoseconds: 8_000_000, at: 1_001_000_000)

        // #then the estimate covers both
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 1_001_000_000, whilePostingAtLeast: gap), 15_000_000)

        // #when the first finishes late, after the whole estimate
        clock.didPost(at: 1_020_000_000)

        // #then the second is still going out
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 1_020_000_000, whilePostingAtLeast: gap), gap)

        // #when the second finishes
        clock.didPost(at: 1_029_000_000)

        // #then everything is out
        XCTAssertEqual(clock.nanosecondsUntilDrained(at: 1_029_000_000, whilePostingAtLeast: gap), 0)
    }
}
