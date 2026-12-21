import AppKit
import Combine
import SwiftUI

/// File overview:
/// The two small surfaces of the problem note: the "Give feedback" button that comes up beside a
/// double-clicked word, and the card the note is written on. Pure renderers over
/// `ProblemNoteViewModel`; `ProblemNoteController` decides when they show and saves the note.

@MainActor
final class ProblemNoteViewModel: ObservableObject {
    /// What went wrong; a note can be about several things at once.
    @Published var kinds: Set<ProblemNote.Kind> = [.noWords]
    @Published var text = ""
    @Published var showsDetails = false
    @Published var isSaved = false
    /// The last Save did not reach the disk; the text stays on the card for another try.
    @Published var saveFailed = false
    /// A picture (PNG) of the screen: the window the writer was typing in, taken as the card
    /// opened, or a screenshot of their own pasted or dropped on the card. Nil until there is one.
    @Published var picture: Data? {
        didSet { thumbnail = picture.flatMap(NSImage.init(data:)) }
    }
    /// The picture decoded once for the card, not at every redraw of it.
    private(set) var thumbnail: NSImage?
    /// Whether the picture goes with the note. On: the writer asked to show the screen with a
    /// note, and sees on the card exactly what would go.
    @Published var addsPicture = true
    /// Where the picture stands, said on the card in every case: with nothing said when none
    /// could be taken, a writer never learned a picture could go with a note at all.
    @Published var pictureState = PictureState.taking
    /// Where the writer last tried to give a picture of their own and none came: the clipboard
    /// held only text, or what was dropped was not a picture. Said on the card, so a try that
    /// did nothing is never silent.
    @Published var noPictureFrom: PictureSource?
    /// A screenshot is being dragged over the card: the drop box lights up to say it will take it.
    @Published var isDropTargeted = false
    var moment = ProblemNote.Moment()
    /// Set by `ProblemNoteController` as the card opens.
    var allowScreenRecording: () -> Void = {}
    var pastePicture: () -> Void = {}

    enum PictureState: Equatable {
        case taking, taken, notAllowed, failed
    }

    enum PictureSource: Equatable {
        case clipboard, drop
    }

    func start(with moment: ProblemNote.Moment) {
        self.moment = moment
        // The likeliest answer is picked already, so a writer in a hurry only types.
        kinds = [moment.shown.isEmpty ? .noWords : .wrongWords]
        text = ""
        showsDetails = false
        isSaved = false
        saveFailed = false
        picture = nil
        addsPicture = true
        pictureState = .taking
        noPictureFrom = nil
        isDropTargeted = false
    }

    func toggle(_ kind: ProblemNote.Kind) {
        if kinds.contains(kind) { kinds.remove(kind) } else { kinds.insert(kind) }
    }

    func show(_ taken: ProblemNotePictures.Taken) {
        switch taken {
        case let .picture(data):
            picture = data
            pictureState = .taken
        case .notAllowed: pictureState = .notAllowed
        case .failed: pictureState = .failed
        }
    }

    /// A screenshot the writer gave themselves, pasted or dropped, replaces the one taken as the
    /// card opened: they gave it because that one did not show what went wrong.
    func usePicture(_ data: Data?, from source: PictureSource) {
        guard let data else {
            noPictureFrom = source
            return
        }
        noPictureFrom = nil
        picture = data
        addsPicture = true
        pictureState = .taken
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
            HStack(alignment: .firstTextBaseline) {
                Text("What went wrong?")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(PopupTheme.primaryText)
                Text("Pick all that fit")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(PopupTheme.secondaryText)
            }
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
            screenshot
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
        .frame(width: 440)
        .onAppear { isWriting = true }
    }

    /// The screenshot part of the card, in every state, so a writer always sees that a picture
    /// can go with the note and how. Before, it showed only once a picture had been taken, and
    /// without Screen Recording the card never said a word about pictures.
    private var screenshot: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Screenshot")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(PopupTheme.primaryText)
            switch model.pictureState {
            case .taking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    caption("Taking a picture of the window you were typing in\u{2026}")
                }
            case .taken:
                if let thumbnail = model.thumbnail { pictureRow(thumbnail) }
            case .notAllowed:
                caption("Cotabby can add a picture of the window you were typing in. It needs Screen Recording "
                    + "permission: allow it, then open the note again.")
                Button("Allow Screen Recording\u{2026}") { model.allowScreenRecording() }
                    .controlSize(.small)
            case .failed:
                caption("Cotabby could not take a picture of that window.")
            }
            dropBox
            switch model.noPictureFrom {
            case .clipboard:
                caption("No picture on the clipboard. Press \u{2303}\u{21E7}\u{2318}4, drag over the screen, then Paste.")
            case .drop:
                caption("That was not a picture. Drop a screenshot file (PNG or JPEG) or a picture from an app.")
            case nil:
                EmptyView()
            }
        }
    }

    /// Where a screenshot of the writer's own goes: dropped anywhere on the card (the whole card
    /// takes it, `NoteCardDropView`), or pasted. Drawn as a box so it is plain that something can
    /// be dropped here; it lights up while a picture is over the card.
    private var dropBox: some View {
        let isLit = model.isDropTargeted
        return HStack(spacing: 10) {
            Image(systemName: isLit ? "arrow.down.circle.fill" : "photo.badge.plus")
                .font(.system(size: 20))
                .foregroundStyle(isLit ? Color.accentColor : PopupTheme.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text(isLit ? "Let go to add it" : (model.pictureState == .taken
                    ? "Or drop your own screenshot here" : "Drop a screenshot here"))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(PopupTheme.primaryText)
                caption("\u{21E7}\u{2318}4, then drag the picture in. Or \u{2303}\u{21E7}\u{2318}4, then Paste.")
            }
            Spacer(minLength: 0)
            Button("Paste Screenshot") { model.pastePicture() }
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(isLit ? Color.accentColor.opacity(0.22) : Color.black.opacity(0.18)))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isLit ? Color.accentColor : PopupTheme.secondaryText.opacity(0.6),
                              style: StrokeStyle(lineWidth: isLit ? 2 : 1, dash: isLit ? [] : [5, 4]))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drop a screenshot here")
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, design: .rounded))
            .foregroundStyle(PopupTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The picture, small, beside the box that says whether it goes with the note.
    private func pictureRow(_ thumbnail: NSImage) -> some View {
        HStack(spacing: 10) {
            Toggle("Add this picture to the note", isOn: $model.addsPicture)
                .toggleStyle(.checkbox)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(PopupTheme.primaryText)
            Spacer(minLength: 0)
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 140, maxHeight: 76)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .opacity(model.addsPicture ? 1 : 0.35)
                .accessibilityLabel("Picture of the screen")
        }
    }

    /// Every kind, as many to a row as fit. More than one can be on: a strip that never came
    /// and a Tab that went into the text are two things, and a note had room for one.
    private var kinds: some View {
        FlowRows(spacing: 6) {
            ForEach(ProblemNote.Kind.allCases, id: \.self) { kind in
                let isPicked = model.kinds.contains(kind)
                Button { model.toggle(kind) } label: {
                    HStack(spacing: 4) {
                        if isPicked { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                        Text(kind.title)
                    }
                }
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

/// Lays its views out left to right, starting a new row where the next one would not fit.
private struct FlowRows: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = Self.frames(for: subviews.map { $0.sizeThatFits(.unspecified) }, width: width, spacing: spacing)
        let used = frames.reduce(CGRect.zero) { $0.union($1) }
        return CGSize(width: proposal.width ?? used.width, height: used.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        for (subview, frame) in zip(subviews, Self.frames(for: sizes, width: bounds.width, spacing: spacing)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }

    private static func frames(for sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        for size in sizes {
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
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
