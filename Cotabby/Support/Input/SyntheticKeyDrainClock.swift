import Foundation

/// File overview:
/// The clock for "Cotabby's own keys are still going out". `SyntheticEventPoster` posts an edit's
/// keys from a background queue, a few milliseconds apart, and the rest of the app asks this clock
/// whether that is over: the typing hold in `InputMonitor` ends on it, a second deleting edit is
/// refused until it has settled, and a read of the field waits for it.
///
/// It exists as its own value because the answer used to be an estimate and nothing else: the
/// number of keys times the pause between them, counted from the moment the edit was handed over.
/// On a loaded Mac the queue starts late or a pause runs long, and the estimate said "out" while
/// only the first Backspace of a fix had been posted. The hold ended there, the writer's next key
/// went through, and it landed between the two Backspaces (`it is` came out as `iIt i`). So the
/// clock also counts the batches that have been handed over and not yet reported posted, and is
/// never "drained" while one is: the estimate now only says how long that will probably take.
///
/// Pure: times come in as uptime nanoseconds, so the rules are tested without posting a key.
/// `SyntheticEventPoster` owns the one instance and guards it with its lock.
struct SyntheticKeyDrainClock {
    /// When the last key handed over will have been posted, by the estimate, or the moment a batch
    /// that ran late really finished. Zero is "long ago": nothing has been posted yet.
    private(set) var drainedAt: UInt64 = 0
    /// Batches handed to the posting queue that have not reported back.
    private(set) var batchesBeingPosted = 0

    /// A batch has been handed to the posting queue and is expected to take `duration`. Batches
    /// queue behind one another, so each starts where the one before is expected to end.
    mutating func willPost(lastingNanoseconds duration: UInt64, at now: UInt64) {
        drainedAt = max(drainedAt, now) + duration
        batchesBeingPosted += 1
    }

    /// The posting queue has posted the last key of a batch. A batch that finished after its
    /// estimate moves the clock to the real time, so "how long since Cotabby's keys went out" is
    /// not counted from a moment at which they had not.
    mutating func didPost(at now: UInt64) {
        batchesBeingPosted = max(0, batchesBeingPosted - 1)
        if now > drainedAt { drainedAt = now }
    }

    /// Nanoseconds until every key handed over has been posted. While a batch is still with the
    /// queue this is at least `floor` (one pause between keys), however late the queue is running,
    /// so a caller that waits and asks again keeps waiting for as long as keys are really unposted.
    func nanosecondsUntilDrained(at now: UInt64, whilePostingAtLeast floor: UInt64) -> UInt64 {
        let estimate = drainedAt > now ? drainedAt - now : 0
        return batchesBeingPosted > 0 ? max(estimate, floor) : estimate
    }

    /// Nanoseconds since the last key was posted; zero while keys are still going out.
    func nanosecondsSinceDrained(at now: UInt64) -> UInt64 {
        guard batchesBeingPosted == 0, now > drainedAt else { return 0 }
        return now - drainedAt
    }
}
