import AppKit
import SwiftUI

/// File overview:
/// Shows the offer to add a word to My Words, and turns the writer's answer into a change to the
/// list (`MyWords`).
///
/// Why it looks and behaves this way: it comes up while the writer is typing, so it must never take
/// the keyboard. It is a non-activating panel that cannot become key (the keys go on to the field),
/// in the top right corner of the screen with the caret, away from the text, the word strip and the
/// spelling bar. It goes away by itself after `defaultSecondsShown`; going away unanswered is neither yes
/// nor no, and the word is offered again after as many corrections. Like Cotabby's other panels it
/// is kept out of screen sharing (`ScreenSharePrivacy`): it names a word the writer misspells.
///
/// Owned by `CotabbyAppEnvironment`, which calls `offer` when the correction journal reports the
/// correction that makes a word worth offering (`noteCorrection`).
@MainActor
final class MyWordsOfferPanelController {
    static let defaultSecondsShown: TimeInterval = 15
    /// Clear of the menu bar and the screen's edge.
    private static let margin: CGFloat = 12

    private let myWords: MyWords
    private let secondsShown: TimeInterval
    private let model = MyWordsOfferViewModel()
    private var hideTask: Task<Void, Never>?
    private(set) var isVisible = false
    /// An offer was made (`offered`) or answered (`added`, `declined`), for the training record:
    /// how often the question is asked and what the writer says to it.
    var onNote: ((TrainingNote) -> Void)?

    init(myWords: MyWords, secondsShown: TimeInterval = MyWordsOfferPanelController.defaultSecondsShown) {
        self.myWords = myWords
        self.secondsShown = secondsShown
    }

    private lazy var panel: MyWordsOfferPanel = {
        let panel = MyWordsOfferPanel(
            contentRect: CGRect(x: 0, y: 0, width: 280, height: 90),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ScreenSharePrivacy.shared.protect(panel)
        panel.hidesOnDeactivate = false
        return panel
    }()

    private lazy var hostingView = NSHostingView(
        rootView: MyWordsOfferView(
            model: model,
            onAdd: { [weak self] in self?.answer(add: true) },
            onDecline: { [weak self] in self?.answer(add: false) }
        )
    )

    /// The correction journal reported a correction to `word`, made with the caret at `caretRect`
    /// (or anywhere, when nil).
    /// - Parameter before: the text in front of the word, for the training record: it is what
    ///   places the offer in its sentence there. Without it the offer was only placed when the
    ///   word began the sentence, and otherwise exported as an event with no sentence.
    func noteCorrection(to word: String, before: String? = nil, caretRect: CGRect?) {
        guard !isVisible, let offered = myWords.noteCorrection(to: word) else { return }
        note("offered", word: offered, before: before)
        offer(offered, because: .corrected, caretRect: caretRect)
    }

    /// The writer typed `word`, a name, an address or a term the caller judged worth keeping
    /// (`MyWords.noteUse`). Asks once it has been typed often enough over enough days.
    func noteUse(of word: String, onDay day: String, caretRect: CGRect?) {
        guard !isVisible, let offered = myWords.noteUse(of: word, onDay: day) else { return }
        note("offeredForUses", word: offered)
        offer(offered, because: .typedOften(uses: MyWords.usesBeforeOffer, days: MyWords.daysBeforeOffer), caretRect: caretRect)
    }

    func offer(_ word: String, because reason: MyWordsOfferViewModel.Reason = .corrected, caretRect: CGRect?) {
        model.word = word
        model.reason = reason
        if panel.contentView !== hostingView { panel.contentView = hostingView }
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        let screen = caretRect.flatMap { rect in NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        let origin = CGPoint(x: visible.maxX - size.width - Self.margin, y: visible.maxY - size.height - Self.margin)
        panel.setFrame(CGRect(origin: origin, size: size).integral, display: true)
        panel.orderFrontRegardless()
        isVisible = true
        hideTask?.cancel()
        let seconds = secondsShown
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func answer(add: Bool) {
        let word = model.word
        if add {
            myWords.add(word)
        } else {
            myWords.decline(word)
        }
        note(add ? "added" : "declined", word: word)
        hide()
    }

    private func note(_ how: String, word: String, before: String? = nil) {
        var note = TrainingNote(kind: "myWords", how: how)
        // A username or an address is the writer's personal data: the record keeps its outline.
        note.word = MyWords.isPlainWord(word) ? word : RecentWords.shape(of: word)
        if let before { note.before = before }
        onNote?(note)
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        guard isVisible else { return }
        isVisible = false
        panel.orderOut(nil)
    }
}

/// Non-activating: a click on the offer must never pull keyboard focus away from the field.
private final class MyWordsOfferPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
