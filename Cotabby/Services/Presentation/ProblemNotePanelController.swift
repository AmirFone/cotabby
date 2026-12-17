import AppKit
import Combine
import SwiftUI

/// The panels behind the problem note, as `ProblemNoteController` needs them. A protocol so the
/// controller's rules can be tested without putting windows on the screen.
@MainActor
protocol ProblemNotePresenting: AnyObject {
    var isCardUp: Bool { get }
    func showHint(near point: CGPoint, onOpen: @escaping () -> Void)
    func hideHint()
    /// Whether a click at this place is on the button itself.
    func isOnHint(_ point: CGPoint) -> Bool
    func showCard(_ model: ProblemNoteViewModel, near point: CGPoint, onSave: @escaping () -> Void, onCancel: @escaping () -> Void)
    func hideCard()
}

/// File overview:
/// Owns the two windows of the problem note: the small button and the card.
///
/// The button is like Cotabby's other panels: it can never take the keyboard, so the writer's next
/// key still goes to their text. The card has to take it, since a note is typed. It is a
/// *non-activating* panel that can become key: macOS gives it the keys while the app underneath stays
/// the active app, so when the card closes the writer is back in their text box with no click.
@MainActor
final class ProblemNotePanelController: ProblemNotePresenting {
    private static let gap: CGFloat = 12
    private var hint: NotePanel?
    private var card: NotePanel?
    /// Where the card hangs from, kept so that a taller card grows downwards from the same place.
    private var cardAnchor = CGPoint.zero
    private var cardChanges: AnyCancellable?

    var isCardUp: Bool { card != nil }
    var cardFrame: CGRect? { card?.frame }

    func showHint(near point: CGPoint, onOpen: @escaping () -> Void) {
        hideHint()
        let panel = NotePanel(takesKeys: false)
        panel.contentView = FirstClickHostingView(rootView: AnyView(FeedbackHintView(onOpen: onOpen)))
        place(panel, below: point)
        panel.orderFrontRegardless()
        hint = panel
    }

    func hideHint() {
        hint?.orderOut(nil)
        hint = nil
    }

    func isOnHint(_ point: CGPoint) -> Bool { hint?.frame.contains(point) ?? false }

    func showCard(
        _ model: ProblemNoteViewModel, near point: CGPoint, onSave: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        hideCard()
        let panel = NotePanel(takesKeys: true)
        panel.contentView = FirstClickHostingView(
            rootView: AnyView(ProblemNoteView(model: model, onSave: onSave, onCancel: onCancel))
        )
        cardAnchor = point
        place(panel, below: point)
        panel.makeKeyAndOrderFront(nil)
        card = panel
        // The card grows with the text, the details, and shrinks to one line once saved. Received on
        // the next turn of the run loop: the model says so before it changes, and SwiftUI lays the
        // card out after.
        cardChanges = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.fitCard() }
        }
    }

    func hideCard() {
        cardChanges = nil
        card?.orderOut(nil)
        card = nil
    }

    private func fitCard() {
        guard let card else { return }
        place(card, below: cardAnchor)
    }

    /// Below the point, or above it where the screen ends, and always whole on that screen.
    private func place(_ panel: NSPanel, below point: CGPoint) {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        panel.setFrame(Self.frame(for: content.fittingSize, below: point, in: visible), display: true)
    }

    nonisolated static func frame(for size: CGSize, below point: CGPoint, in visible: CGRect) -> CGRect {
        let below = point.y - gap - size.height
        let top = below >= visible.minY ? below : min(point.y + gap, visible.maxY - size.height)
        let left = min(max(point.x - size.width / 3, visible.minX + gap), visible.maxX - size.width - gap)
        return CGRect(x: left, y: max(top, visible.minY), width: size.width, height: size.height).integral
    }
}

/// Answers the first click: in a window that is not key, AppKit otherwise spends it on making the
/// window key. Not generic, for the compiler's sake (see `CandidateListHostingView`).
private final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class NotePanel: NSPanel {
    private let takesKeys: Bool

    init(takesKeys: Bool) {
        self.takesKeys = takesKeys
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 240), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        ScreenSharePrivacy.shared.protect(self)
    }

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
}
