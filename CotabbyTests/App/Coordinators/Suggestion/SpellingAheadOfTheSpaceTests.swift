import XCTest
@testable import Cotabby

/// A slip's fix is worked out in the pause after its last letter, so that the Space only has to use it.
extension SuggestionCoordinatorSpellingModelTests {
    private func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func test_ahead_aSlipThatCanBecomeNoWord_isWorkedOutBeforeItsSpace() async throws {
        // #given a slip typed to its last letter, and someone who wants to know of its fix
        let coordinator = try makeRig(text: "We left early becuase").coordinator
        var foreseen: [String] = []
        coordinator.onFixForeseen = { foreseen.append($0) }

        // #when the writer's finger is on its way to the space bar
        coordinator.getReadyForTheSpace(after: "We left early becuase", textAfter: "")
        try await pause(0.2)

        // #then the work for the text with the Space is done, and the text after the fix is known
        XCTAssertEqual(coordinator.typoGateAfterTheSpace?.precedingText, "We left early becuase ")
        XCTAssertEqual(foreseen, ["We left early because "])
    }

    func test_ahead_theDecisionAtTheSpaceIsTheSame_madeAheadOrNot() async throws {
        // #given a few slips and right words
        for word in ["becuase", "recieve", "wich", "because", "table", "thnaks", "Lindqvist"] {
            let text = "We left early " + word
            let late = try makeRig(text: text).coordinator, early = try makeRig(text: text).coordinator

            // #when one coordinator had the pause to work in and the other had none
            early.getReadyForTheSpace(after: text, textAfter: "")
            try await pause(0.12)

            // #then both decide alike
            XCTAssertEqual(
                early.prepareTypoGate(precedingText: text + " ", textAfter: ""),
                late.prepareTypoGate(precedingText: text + " ", textAfter: ""), word
            )
        }
    }

    func test_ahead_theBeginningOfAWord_costsNothing() async throws {
        // #given letters on their way to a word, a misspelling only until the next one
        let coordinator = try makeRig(text: "We left early beca").coordinator
        coordinator.getReadyForTheSpace(after: "We left early beca", textAfter: "")
        try await pause(0.2)

        // #then nothing was worked out for them
        XCTAssertNil(coordinator.typoGateAfterTheSpace)
    }

    func test_ahead_theNextKeyEndsThePause() async throws {
        // #given a slip, and another letter before the pause is over
        let coordinator = try makeRig(text: "We left early becuase").coordinator
        var foreseen: [String] = []
        coordinator.onFixForeseen = { foreseen.append($0) }
        coordinator.getReadyForTheSpace(after: "We left early becuase", textAfter: "")
        coordinator.getReadyForTheSpace(after: "We left early becuases", textAfter: "")
        try await pause(0.2)

        // #then only the later text counts
        XCTAssertLessThanOrEqual(foreseen.count, 1)
        XCTAssertEqual(coordinator.typoGateAfterTheSpace?.precedingText, "We left early becuases ")
    }

    func test_ahead_workForAnotherTextIsNotUsed() async throws {
        // #given the work for one text
        let coordinator = try makeRig(text: "We left early becuase").coordinator
        coordinator.getReadyForTheSpace(after: "We left early becuase", textAfter: "")
        try await pause(0.2)

        // #when another is decided about
        let decision = coordinator.prepareTypoGate(precedingText: "We left early table ", textAfter: "")

        // #then that is what the decision is about, and the old work is gone
        XCTAssertEqual(decision, .proceed)
        XCTAssertNil(coordinator.typoGateAfterTheSpace)
    }
}
