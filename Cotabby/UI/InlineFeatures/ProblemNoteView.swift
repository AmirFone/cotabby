import Combine
import SwiftUI

/// File overview:
/// The two small surfaces of the problem note: the "Give feedback" button that comes up beside a
/// double-clicked word, and the card the note is written on. Pure renderers over
/// `ProblemNoteViewModel`; `ProblemNoteController` decides when they show and saves the note.

@MainActor
final class ProblemNoteViewModel: ObservableObject {
    @Published var kind = ProblemNote.Kind.noWords
    @Published var text = ""
    @Published var showsDetails = false
    @Published var isSaved = false
    /// The last Save did not reach the disk; the text stays on the card for another try.
    @Published var saveFailed = false
    var moment = ProblemNote.Moment()

    func start(with moment: ProblemNote.Moment) {
        self.moment = moment
        // The likeliest answer is picked already, so a writer in a hurry only types.
        kind = moment.shown.isEmpty ? .noWords : .wrongWords
        text = ""
        showsDetails = false
        isSaved = false
        saveFailed = false
    }
}

struct FeedbackHintView: View {
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Text("Cotabby")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(PopupTheme.primaryText)
            Text("Give feedback")
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(PopupTheme.secondaryText)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .popupHUDChrome()
        .contentShape(Rectangle())
        // A tap gesture and not a `Button`: it answers the first click on a panel that is not key.
        .onTapGesture(perform: onOpen)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Give Cotabby feedback")
    }
}

struct ProblemNoteView: View {
    @ObservedObject var model: ProblemNoteViewModel
    let onSave: () -> Void
    let onCancel: () -> Void

    @FocusState private var isWriting: Bool

    var body: some View {
        Group {
            if model.isSaved {
                Label("Saved. It goes out with your next export.", systemImage: "checkmark")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(PopupTheme.primaryText)
                    .padding(14)
            } else {
                card
            }
        }
        .popupHUDChrome()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What went wrong?")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(PopupTheme.primaryText)
            kinds
            TextField("Type what happened. Slips are fine.", text: $model.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(PopupTheme.primaryText)
                .lineLimit(3...6)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.28)))
                .focused($isWriting)
            if model.saveFailed {
                Text("Could not save the note. Your text is still here: try again.")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(PopupTheme.primaryText)
            }
            DisclosureGroup("See what gets saved with it", isExpanded: $model.showsDetails) {
                ProblemMomentView(moment: model.moment)
                    .padding(.top, 6)
            }
            .font(.system(size: 12, design: .rounded))
            .foregroundStyle(PopupTheme.secondaryText)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save \u{2318}\u{21A9}", action: onSave)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 400)
        .onAppear { isWriting = true }
    }

    /// Two rows by hand: five titles do not fit one row at this width, and a wrapping layout is
    /// more machinery than five fixed words need.
    private var kinds: some View {
        VStack(alignment: .leading, spacing: 6) {
            row([.noWords, .wrongWords, .badFix])
            row([.missedSlip, .slow])
        }
    }

    private func row(_ kinds: [ProblemNote.Kind]) -> some View {
        HStack(spacing: 6) {
            ForEach(kinds, id: \.self) { kind in
                let isPicked = model.kind == kind
                Button(kind.title) { model.kind = kind }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: isPicked ? .semibold : .regular, design: .rounded))
                    .foregroundStyle(isPicked ? Color.black : PopupTheme.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(isPicked ? Color.white : Color.white.opacity(0.12)))
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
            }
        }
    }
}

/// What a note carries besides the writer's words, said in full before it is saved.
struct ProblemMomentView: View {
    let moment: ProblemNote.Moment

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            part("Text around the caret") {
                if let around {
                    ScrollView {
                        Text(around)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 84)
                    .defaultScrollAnchor(.bottom)
                } else {
                    Text("Cotabby could not read this text box.")
                }
            }
            part("What Cotabby showed") {
                Text(moment.shown.isEmpty ? "Nothing. \(moment.status)" : moment.shown.joined(separator: ", "))
            }
            part("The last 30 seconds") {
                Text("Word strips: \(moment.recent.strips). Fixes: \(moment.recent.fixes). Slowest read: \(moment.recent.slowestRead) ms.")
            }
        }
        .font(.system(size: 12, design: .rounded))
        .foregroundStyle(PopupTheme.secondaryText)
    }

    private var around: String? {
        guard let before = moment.before else { return nil }
        return before + "|" + (moment.after ?? "")
    }

    private func part(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(PopupTheme.primaryText)
            content()
        }
    }
}
