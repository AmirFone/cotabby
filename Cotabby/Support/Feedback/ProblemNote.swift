import Foundation

/// File overview:
/// A note the writer leaves when Cotabby did something wrong ("nothing came up after I pasted the
/// JSON"), with what was going on at that moment saved beside it. Pure values and rules; the card is
/// shown by `ProblemNoteController` and the note kept by `TrainingLog`.
///
/// Why this exists next to the training record: the record holds what Cotabby *did*, sentence by
/// sentence, and leaves out code, links and anything near them. A strip that never came up leaves no
/// line there, and neither does a slip typed under a pasted log, which is where help was missed most.
/// A note is written because the writer asked for it, so it may hold what the record must not: the
/// text around the caret as it was, code included.
nonisolated struct ProblemNote: Codable, Equatable, Sendable, Identifiable {
    /// What went wrong, in the words on the card. A note can be about several at once (no words
    /// came, and the Tab that should have typed one went into the text).
    enum Kind: String, Codable, CaseIterable, Sendable {
        case noWords, wrongWords, badFix, missedSlip, keys, notLearned, inTheWay, wrongPlace, slow, other

        var title: String {
            switch self {
            case .noWords: return "No words showed"
            case .wrongWords: return "Wrong words"
            case .badFix: return "Bad fix"
            case .missedSlip: return "Missed a slip"
            case .keys: return "Tab or arrows didn't work"
            case .notLearned: return "Didn't learn my word"
            case .inTheWay: return "Got in the way"
            case .wrongPlace: return "Showed in the wrong place"
            case .slow: return "Slow"
            case .other: return "Something else"
            }
        }
    }

    /// What was true when the card was opened. Taken then and not at Save: writing the note moves
    /// the focus to the card, and by the end of it the moment the note is about is gone.
    struct Moment: Codable, Equatable, Sendable {
        /// The text on either side of the caret. Nil when Cotabby could not read the field, which is
        /// itself the most useful thing a note about a missing strip can say.
        var before: String?
        var after: String?
        /// How much text stood before the caret as read, which can be more than `before` keeps.
        var textLength: Int?
        /// The app (bundle identifier), and the Accessibility role of the field.
        var app: String?
        var field: String?
        /// Why nothing was on screen, in the fixed words the debug log uses.
        var status = ""
        /// The words that were on screen; empty when none were.
        var shown: [String] = []
        var recent = RecentActivity.Summary()
    }

    let id: String
    /// The first kind picked, for readers of the record from before a note could have several.
    let kind: Kind
    /// Every kind picked. Nil in notes written before there could be more than one.
    let kinds: [Kind]?
    let text: String
    let moment: Moment
    var version: String?
    /// The file name of the picture of the screen saved with the note, in the folder beside the
    /// record (`TrainingLog.pictureFolderName`). Nil for a note without one, and for every note
    /// written before notes could have one.
    var picture: String?
    /// The picture itself, as PNG, in an export only: there it is written into the note as
    /// base64 (how `JSONEncoder` writes `Data`), so the export is one file that can be handed
    /// over whole. The live record keeps the picture as a file and this stays nil there, so the
    /// record a writer opens stays small and readable.
    var picturePNG: Data?

    init(id: String = UUID().uuidString, kind: Kind, text: String, moment: Moment, version: String? = nil) {
        self.init(id: id, kinds: [kind], text: text, moment: moment, version: version)
    }

    /// With no kind picked the note is "something else": the writer's words say what it is.
    init(id: String = UUID().uuidString, kinds: [Kind], text: String, moment: Moment, version: String? = nil) {
        self.id = id
        let picked = kinds.isEmpty ? [.other] : kinds
        self.kind = picked[0]
        self.kinds = picked
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.moment = moment
        self.version = version
    }

    /// Every kind the note is about, also for a note written with one.
    var allKinds: [Kind] { kinds ?? [kind] }

    /// Enough to type the moment again in a test: the fault often depends on what stood well above
    /// the caret (an open code block, a long paste).
    static let mostBefore = 4_000
    static let mostAfter = 500

    /// The AX identifier of the card's window. The focus tracker lets Cotabby work in the card's one
    /// text box (`SelfCaptureGate`): the writer types a note as they type anything, slips included,
    /// and asked for the strip and the fixes there too. Set on the window and not on the box, because
    /// the box is a SwiftUI `TextField` and its identifier never reaches the AppKit field.
    static let cardAccessibilityIdentifier = "com.cotabby.problem-note.card"
}

/// What Cotabby did in the last half minute, kept in memory and written only into a note the writer
/// saves. It answers the first questions a note raises: was anything drawn at all, was a fix made,
/// was the app in front slow to answer.
///
/// Fed with the training record's own events whether or not the record is on (`TrainingLog`), so
/// nothing new has to be reported from the typing path.
nonisolated struct RecentActivity: Sendable {
    struct Summary: Codable, Equatable, Sendable {
        var strips = 0
        var fixes = 0
        var offers = 0
        /// The slowest of each, in milliseconds: one read of the field, a strip after its key, and
        /// one pass of the strip's language model.
        var slowestRead = 0
        var slowestStrip = 0
        var slowestModel = 0
        /// What went wrong in that time by the machinery's own account, as `kind: reason`.
        var troubles: [String] = []
    }

    static let secondsKept = 30.0
    private static let mostKept = 60
    private var events: [(uptime: UInt64, event: TrainingLogEvent)] = []

    mutating func add(_ event: TrainingLogEvent, at uptime: UInt64) {
        events.append((uptime, event))
        if events.count > Self.mostKept { events.removeFirst(events.count - Self.mostKept) }
    }

    func summary(at now: UInt64) -> Summary {
        let oldest = now - min(now, UInt64(Self.secondsKept * 1_000_000_000))
        var summary = Summary()
        var offered: Set<String> = []
        for (uptime, event) in events where uptime >= oldest {
            switch event {
            case let .strip(use):
                summary.strips += use.draws.isEmpty ? 0 : 1
                summary.slowestRead = max(summary.slowestRead, use.timing?.read ?? 0)
                summary.slowestStrip = max(summary.slowestStrip, use.timing?.strip ?? 0)
                summary.slowestModel = max(summary.slowestModel, use.timing?.model ?? 0)
            // One word is judged several times over (at the key, and again once the app shows it).
            case let .decision(record) where record.action != "fixed":
                offered.insert(record.typed)
            case let .note(note) where note.kind == "fixRoute":
                summary.fixes += 1
            case let .note(note) where Self.troubleKinds.contains(note.kind):
                summary.troubles.append("\(note.kind): \(note.how)")
            default:
                break
            }
        }
        summary.offers = offered.count
        return summary
    }

    private static let troubleKinds: Set<String> = ["pickMiss", "fixMiss", "noStrip", "tap", "tabPassed"]
}

/// Whether a double-click should bring up the small "Give feedback" button.
///
/// Why a double-click: with nothing on screen there is nothing of Cotabby's to right-click, and
/// double-clicking the word that got no help is what the hand does anyway. Why not always:
/// double-click also opens files, selects a word to copy and maximizes windows, all day long. So it
/// counts only in the app the writer typed in within the last minute, with nothing of Cotabby's up
/// (what is up has its own menu), and never in a password field.
nonisolated enum FeedbackHint {
    static let typedWithinSeconds = 60.0

    static func shouldShow(
        secondsSinceLastLetter: Double?, isSameAppAsLastLetter: Bool, isPanelUp: Bool, isSecureField: Bool
    ) -> Bool {
        guard let secondsSinceLastLetter, secondsSinceLastLetter <= typedWithinSeconds else { return false }
        return isSameAppAsLastLetter && !isPanelUp && !isSecureField
    }
}
