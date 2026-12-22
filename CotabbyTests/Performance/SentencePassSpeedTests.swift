import Combine
import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// The sentence pass reads the whole field on every key to forget the sentences that left it.
@MainActor
final class SentencePassSpeedTests: XCTestCase {
    private var retained: [AnyObject] = []
    private var read: [String] = []

    private static let openers = ["We", "They", "I", "You", "Our team", "The client", "My manager", "Someone"]
    private static let endings = [
        "shipped the report on time and moved on", "asked for the canonical copy of the data",
        "will look at the failing build tomorrow morning", "want a shorter summary before the meeting"
    ]

    private static func sentence(_ index: Int) -> String {
        "\(openers[index % openers.count]) on day \(index) \(endings[index / openers.count % endings.count]). "
    }

    private static func field(sentences: Int) -> String {
        (0..<sentences).map(sentence).joined()
    }

    func test_sentencesStillInTheField_areNotReadAgain_andOnesThatLeftItAre() {
        let controller = makeController()
        let first = Self.sentence(1), second = Self.sentence(2)
        func note(_ text: String) { controller.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1) }

        note(first)
        note(first + second)
        note(first + second + "and th")
        note(first + second)
        XCTAssertEqual(read.count, 2)

        // #when the first sentence leaves the field and is typed again
        note(second)
        note(second + first)

        // #then only it is read again
        XCTAssertEqual(read, [first, second, first].map { $0.trimmingCharacters(in: .whitespaces) })
    }

    func test_speed_keyInALongField_fewSentencesRead() {
        measureKey("sentence-pass-10-read", sentencesRead: 10)
    }

    func test_speed_keyInALongField_everySentenceRead() {
        measureKey("sentence-pass-all-read", sentencesRead: 100)
    }

    func test_speed_keyInALongField_noSentenceRead() {
        measureKey("sentence-pass-none-read", sentencesRead: 0)
    }

    private func measureKey(_ name: String, sentencesRead: Int) {
        let controller = makeController()
        var text = ""
        var index = 0
        while text.utf16.count < 6_000 {
            text += Self.sentence(index)
            if index < sentencesRead {
                controller.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1)
            }
            index += 1
        }
        let typing = text + "and then we don’t abou"
        // Both forms a field's text arrives in: a Swift string and one still backed by a `CFString`.
        let units = Array(typing.utf16)
        let forms = [
            ("native", String(decoding: units, as: UTF16.self)),
            ("bridged", CFStringCreateWithCharacters(nil, units, units.count) as String)
        ]
        let before = read.count

        for (form, field) in forms {
            let rounds = 200
            let elapsed = ContinuousClock().measure {
                for _ in 0..<rounds {
                    controller.noteTypedText(field, caretRect: .zero, focusChangeSequence: 1)
                }
            }
            print("SPEED \(name)-\(form): \(elapsed / rounds / .milliseconds(1)) ms")
        }
        XCTAssertEqual(read.count, before)
    }

    private func makeController() -> SentenceCheckController {
        let suite = "SentencePassSpeedTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let panel = SilentPanel()
        let focus = EmptyFocus()
        let inserter = RigInserter()
        let metrics = SuggestionQualityMetricsStore(userDefaults: defaults)
        let controller = SentenceCheckController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            client: OpenAICompatibleAPIClient(),
            configurationProvider: { throw CancellationError() },
            apiKeyProvider: { nil },
            rateGovernor: nil,
            isEnabled: { false },
            knownTerms: { nil },
            acceptKeyLabel: { "Tab" },
            isWordAcceptKey: { $0.keyCode == 48 },
            qualityMetricsStore: metrics,
            localProofread: { [unowned self] finished in
                read.append(finished.sentence)
                return nil
            },
            modelProofread: { _ in nil },
            isLocalEnabled: { true },
            appliesLocalFixes: { true }
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, metrics] as [AnyObject])
        return controller
    }
}

@MainActor
private final class SilentPanel: CandidateListPanelPresenting {
    var onSelectIndex: ((Int) -> Void)?
    var onClickOutside: (() -> Void)?

    func show(offer: CandidateOffer, selectedIndex: Int, acceptKeyLabel: String) {}
    func setSelectedIndex(_ index: Int) {}
    func showFlash(typo: String, correction: String, caretRect: CGRect) {}
    func showWordStrip(words: [String], selectedIndex: Int?, caretRect: CGRect) {}
    func showSentenceFlash(segments: [SentenceFixSegment], caretRect: CGRect) {}
    func showSentenceReview(_ review: SentenceReviewPresentation, caretRect: CGRect, acceptKeyLabel: String) {}
    func showSentenceFix(segments: [SentenceFixSegment], caretRect: CGRect, acceptKeyLabel: String) {}
    func hide() {}
}

@MainActor
private final class EmptyFocus: SuggestionFocusProviding {
    let snapshot = FocusSnapshot(applicationName: "TestApp", bundleIdentifier: "com.test.app", capability: .supported, context: nil)
    var snapshotPublisher: AnyPublisher<FocusSnapshot, Never> { Empty().eraseToAnyPublisher() }
    func refreshNow() {}
}
