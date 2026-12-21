import CoreGraphics
import Foundation

/// The record could not take the note.
struct ProblemNoteNotSaved: Error {}

/// Where the screenshot on a note comes from. Closures, so the card is tested without a screen.
struct ProblemNotePictures {
    /// What came of trying to take a picture of the window the writer was typing in.
    enum Taken: Equatable, Sendable {
        case picture(Data)
        /// Cotabby has no Screen Recording permission. Said on the card, with a button to ask:
        /// a card that showed nothing at all left the writer not knowing a picture could go.
        case notAllowed
        /// Allowed, but there was no window to take (or the app was Cotabby itself).
        case failed
    }

    var take: () async -> Taken = { .failed }
    /// Asks macOS for Screen Recording, or opens its pane in System Settings once asked before.
    var askForPermission: () -> Void = {}
    /// The picture on the clipboard as PNG, when there is one: a screenshot the writer took.
    var fromClipboard: () -> Data? = { nil }
}

/// File overview:
/// Lets the writer say what went wrong, at the moment it goes wrong: opens the note card, keeps what
/// was true when it was opened, and hands the finished note to the training record.
///
/// Four ways in, for the states the writer can be in:
/// - nothing of Cotabby's is on screen: a double-click in the text brings up a small button
///   (`FeedbackHint` says when);
/// - the strip is up: its right-click menu;
/// - any time: Control+Option+F, or the menu bar.
///
/// What it needs to know about the rest of the app comes in as closures, so it depends on none of
/// the controllers whose failures the notes are about. `CotabbyAppEnvironment` builds it and owns it.
@MainActor
final class ProblemNoteController {
    static let hintSeconds = 4.0
    static let savedSeconds = 1.4
    static let secondsForAThirdClick = 0.35

    private let panel: any ProblemNotePresenting
    private let moment: () -> ProblemNote.Moment
    /// Saves the note, with the picture of the screen when the writer kept it on the card.
    private let save: (ProblemNote, Data?) throws -> Void
    /// The picture of the window the writer was typing in, asked for as the card opens (for the
    /// screen as it was), and the other ways to put one on the note.
    private let pictures: ProblemNotePictures
    /// The picture being taken for the card that is up. Held so a test can wait for it.
    private(set) var pictureTask: Task<Void, Never>?
    private let version: String?
    private let secondsNow: () -> Double
    private var lastLetter: (seconds: Double, app: String?)?
    private var hintTimer: Task<Void, Never>?
    private var savedTimer: Task<Void, Never>?
    /// The moment the button was brought up for: by the time it is clicked, the double-click has
    /// selected a word and the strip's reasons have moved on.
    private var momentOfTheHint: ProblemNote.Moment?
    private let model = ProblemNoteViewModel()

    init(
        panel: any ProblemNotePresenting, version: String?,
        moment: @escaping () -> ProblemNote.Moment, save: @escaping (ProblemNote, Data?) throws -> Void,
        pictures: ProblemNotePictures = .init(),
        secondsNow: @escaping () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    ) {
        self.panel = panel
        self.version = version
        self.moment = moment
        self.save = save
        self.pictures = pictures
        self.secondsNow = secondsNow
    }

    /// A key went to the app in front: typing on takes the button away.
    func noteKey(_ event: CapturedInputEvent, app: String?) {
        hideHint()
        if event.kind == .textMutation { lastLetter = (secondsNow(), app) }
    }

    /// Every left click, with how many in a row it makes. Only a click that ends at two counts: the
    /// button waits long enough for a third, which selects a paragraph and is not about one word.
    func noteClick(count: Int, at point: CGPoint, scene: @autoclosure () -> Scene) {
        guard !panel.isOnHint(point) else { return }
        hideHint()
        guard count == 2 else { return }
        let scene = scene()
        hintTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.secondsForAThirdClick * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.showHint(at: point, scene: scene)
        }
    }

    /// What the rest of the app looked like at the double-click.
    struct Scene {
        var app: String?
        var isPanelUp = false
        var isSecureField = false
    }

    func showHint(at point: CGPoint, scene: Scene) {
        guard !panel.isCardUp, FeedbackHint.shouldShow(
            secondsSinceLastLetter: lastLetter.map { secondsNow() - $0.seconds },
            isSameAppAsLastLetter: lastLetter?.app == scene.app,
            isPanelUp: scene.isPanelUp, isSecureField: scene.isSecureField
        ) else { return }
        momentOfTheHint = moment()
        panel.showHint(near: point) { [weak self] in
            guard let self else { return }
            let moment = self.momentOfTheHint
            self.hideHint()
            self.open(near: point, about: moment)
        }
        hintTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.hintSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hideHint()
        }
    }

    var isCardUp: Bool { panel.isCardUp }

    /// Whether the card is what the writer is typing in. With the card left up behind a click into
    /// their text, it is not, and their keys are theirs.
    var cardHasKeys: Bool { panel.cardHasKeys }

    /// Control+Option+F. Held here so that it lives as long as what it opens.
    var shortcut: GlobalHotKey?

    /// Called as the card opens, so whatever else Cotabby has on screen can go.
    var onOpen: (() -> Void)?

    /// Opens the card. Pressed again with the card up, it leaves what was typed alone and, if the
    /// writer had clicked away, gives the card the keyboard back.
    /// `shown` is what was on the panel whose menu was used, which the menu itself may have hidden.
    func open(near point: CGPoint, about earlier: ProblemNote.Moment? = nil, shown: [String] = []) {
        guard !panel.isCardUp || model.isSaved else {
            panel.focusCard()
            return
        }
        savedTimer?.cancel()
        hideHint()
        var about = earlier ?? moment()
        if !shown.isEmpty { about.shown = shown }
        model.start(with: about)
        let pictures = pictures
        model.allowScreenRecording = pictures.askForPermission
        model.pastePicture = { [weak model] in model?.usePicture(pictures.fromClipboard(), from: .clipboard) }
        // Asked before the card is drawn: the picture is of the window the writer was typing in,
        // which the card would otherwise sit on. It comes in a moment later and the card shows it.
        pictureTask?.cancel()
        pictureTask = Task { [weak self] in
            let taken = await pictures.take()
            guard !Task.isCancelled, let self, !self.model.isSaved else { return }
            self.model.show(taken)
        }
        onOpen?()
        panel.showCard(model, near: point, onSave: { [weak self] in self?.saveNote() }, onCancel: { [weak self] in self?.close() })
    }

    private func saveNote() {
        guard !model.isSaved else { return }
        do {
            let picture = model.addsPicture ? model.picture : nil
            let kinds = ProblemNote.Kind.allCases.filter(model.kinds.contains)
            try save(ProblemNote(kinds: kinds, text: model.text, moment: model.moment, version: version), picture)
        } catch {
            model.saveFailed = true
            return
        }
        model.saveFailed = false
        model.isSaved = true
        savedTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.savedSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    private func close() {
        savedTimer?.cancel()
        pictureTask?.cancel()
        panel.hideCard()
    }

    private func hideHint() {
        hintTimer?.cancel()
        hintTimer = nil
        momentOfTheHint = nil
        panel.hideHint()
    }
}
