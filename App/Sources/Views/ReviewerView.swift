// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// The study screen (AnkiDroid's Reviewer / desktop's reviewer.py).

import AnkiKit
import SwiftUI

@MainActor
final class ReviewerModel: ObservableObject {
    @Published private(set) var reviewRevision = 0
    @Published private(set) var current: StudyCard?
    @Published private(set) var html = ""
    @Published private(set) var showingAnswer = false
    @Published private(set) var finished = false
    @Published private(set) var congrats: Anki_Scheduler_CongratsInfoResponse?
    @Published private(set) var undoLabel: String?
    @Published private(set) var marked = false
    @Published var toast: String?
    @Published var editingNoteID: Int64?

    private let collection: AnkiCollection
    private let session: StudySession
    let audio: AudioPlayer
    private var typedAnswer = ""
    private var visible = true
    var nightMode = false
    var showPlayButtons = true
    var autoplay = true

    init(collection: AnkiCollection) {
        self.collection = collection
        session = StudySession(backend: collection.backend)
        audio = AudioPlayer(mediaFolder: collection.paths.mediaFolder)
    }

    private var pageBuilder: CardPageBuilder {
        var opts = CardHTML.PageOptions()
        opts.nightMode = nightMode
        return CardPageBuilder(options: opts, showPlayButtons: showPlayButtons)
    }

    func reviewAppeared() { visible = true }

    func reviewDisappeared() {
        visible = false
        audio.stop()
    }

    func loadNext() async {
        guard visible, !Task.isCancelled else { return }
        audio.stop()
        typedAnswer = ""
        do {
            let session = session
            let next = try await collection.run { _ in try session.nextCard() }
            undoLabel = try? await collection.run { _ in try session.undoLabel() }
            guard visible, !Task.isCancelled else { return }
            current = next
            showingAnswer = false
            guard let next else {
                finished = true
                congrats = try? await collection.run { try $0.congratsInfo() }
                html = ""
                return
            }
            finished = false
            html = pageBuilder.questionPage(next.rendered)
            let note = try? await collection.run { try $0.getNote(nid: next.card.noteID) }
            marked = note?.tags.contains { $0.lowercased() == "marked" } ?? false
            if visible, !Task.isCancelled, autoplay { audio.play(next.rendered.questionAvTags) }
        } catch {
            toast = error.localizedDescription
        }
    }

    func showAnswer() async {
        guard let card = current, !showingAnswer else { return }
        var comparison: String?
        if card.rendered.typeAnswer != nil, let expected = card.rendered.expectedTypedAnswer {
            let typed = typedAnswer
            let combining = card.rendered.typeAnswer?.combining ?? true
            comparison = try? await collection.run {
                try $0.compareAnswer(expected: expected, provided: typed, combining: combining)
            }
        }
        guard visible, !Task.isCancelled else { return }
        html = pageBuilder.answerPage(card.rendered, comparison: comparison)
        showingAnswer = true
        if autoplay { audio.play(card.rendered.answerAvTags) } else { audio.stop() }
    }

    func answer(_ rating: Rating) async {
        guard let card = current, showingAnswer else { return }
        do {
            let session = session
            try await collection.run { _ in try session.answer(card, rating: rating) }
            reviewRevision &+= 1
        } catch {
            toast = error.localizedDescription
        }
        await loadNext()
    }

    func handle(_ message: CardWebMessage) {
        switch message {
        case let .playSound(ref):
            guard let card = current, let (side, idx) = CardHTML.parsePlayLink("playsound:" + ref) else { return }
            let tags = side == .question ? card.rendered.questionAvTags : card.rendered.answerAvTags
            if idx < tags.count { audio.play([tags[idx]]) }
        case let .typedAnswer(text):
            typedAnswer = text
        case .submitTypedAnswer:
            Task { await showAnswer() }
        case .tap:
            if !showingAnswer { Task { await showAnswer() } }
        }
    }

    func replayAudio() {
        guard let card = current else { return }
        audio.play(showingAnswer ? card.rendered.answerAvTags : card.rendered.questionAvTags)
    }

    // MARK: Card actions

    private func perform(_ label: String, reload: Bool = true, _ body: @escaping @Sendable (StudySession) throws -> Void) async {
        let session = session
        do {
            try await collection.run { _ in try body(session) }
            reviewRevision &+= 1
            toast = label
        } catch {
            toast = error.localizedDescription
        }
        if reload { await loadNext() }
    }

    func undo() async {
        let session = session
        let label = try? await collection.run { _ in try session.undo() }
        if let label {
            reviewRevision &+= 1
            toast = "Undid \(label)"
        }
        await loadNext()
    }

    func buryCard() async {
        guard let id = current?.card.id else { return }
        await perform("Card buried") { try $0.bury(cardIDs: [id]) }
    }

    func buryNote() async {
        guard let id = current?.card.noteID else { return }
        await perform("Note buried") { try $0.buryNote(noteID: id) }
    }

    func suspendCard() async {
        guard let id = current?.card.id else { return }
        await perform("Card suspended") { try $0.suspend(cardIDs: [id]) }
    }

    func suspendNote() async {
        guard let id = current?.card.noteID else { return }
        await perform("Note suspended") { try $0.suspendNote(noteID: id) }
    }

    func deleteNote() async {
        guard let id = current?.card.noteID else { return }
        await perform("Note deleted") { try $0.deleteNote(noteID: id) }
    }

    func toggleMark() async {
        guard let id = current?.card.noteID else { return }
        let session = session
        if let nowMarked = try? await collection.run({ _ in try session.toggleMark(noteID: id) }) {
            marked = nowMarked
            toast = nowMarked ? "Note marked" : "Note unmarked"
        }
    }

    func setFlag(_ flag: UInt32) async {
        guard let id = current?.card.id else { return }
        await perform(flag == 0 ? "Flag removed" : "Flag set", reload: false) { try $0.setFlag(flag, cardIDs: [id]) }
    }

    /// Re-render after the current note was edited.
    func reloadCurrent() async {
        await loadNext()
    }

    var currentFlag: UInt32 { (current?.card.flags ?? 0) & 0b111 }
}

struct ReviewerView: View {
    @EnvironmentObject private var app: AppModel
    @StateObject private var model: ReviewerModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showPlayButtons") private var showPlayButtons = true
    @AppStorage("autoplayAudio") private var autoplay = true
    @AppStorage("cardZoom") private var cardZoom = 100.0
    let deckName: String

    init(collection: AnkiCollection, deckName: String) {
        _model = StateObject(wrappedValue: ReviewerModel(collection: collection))
        self.deckName = deckName
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.finished {
                CongratsView(info: model.congrats, onDone: { dismiss() })
            } else {
                if let counts = model.current?.counts {
                    CountsBar(counts: counts, queue: model.current?.queue)
                }
                CardWebView(
                    html: model.html,
                    mediaFolder: app.collection!.paths.mediaFolder,
                    zoom: cardZoom,
                    onMessage: model.handle
                )
                .ignoresSafeArea(edges: .horizontal)
                AnswerBar(model: model)
            }
        }
        .navigationTitle(deckName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { toolbar }
        .overlay(alignment: .top) { ToastView(text: $model.toast) }
        .sheet(item: Binding(
            get: { model.editingNoteID.map(IdentifiedID.init) },
            set: { model.editingNoteID = $0?.id }
        )) { item in
            #if os(macOS)
            NoteEditorView(mode: .edit(noteID: item.id)) {
                Task { await model.reloadCurrent() }
            }
            .frame(idealWidth: 475, idealHeight: 420)
            #else
            NavigationStack {
                NoteEditorView(mode: .edit(noteID: item.id)) {
                    Task { await model.reloadCurrent() }
                }
            }
            #endif
        }
        .task {
            model.nightMode = colorScheme == .dark
            model.showPlayButtons = showPlayButtons
            model.autoplay = autoplay
            if model.current == nil, !model.finished { await model.loadNext() }
        }
        .onChange(of: model.reviewRevision) { _, _ in app.invalidateStatistics() }
        .onAppear { model.reviewAppeared() }
        .onDisappear {
            model.reviewDisappeared()
            Task { await app.refresh() }
        }
    }

    private var reviewToolbarPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: reviewToolbarPlacement) {
            if model.current != nil {
                Button { model.replayAudio() } label: { Image(systemName: "speaker.wave.2") }
                    .accessibilityLabel("Replay audio")
                Button { Task { await model.toggleMark() } } label: {
                    Image(systemName: model.marked ? "star.fill" : "star")
                }
                .accessibilityLabel(model.marked ? "Unmark note" : "Mark note")
            }
            Menu {
                Button { Task { await model.undo() } } label: {
                    Label(model.undoLabel.map { "Undo \($0)" } ?? "Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(model.undoLabel == nil)
                if let card = model.current {
                    Button { model.editingNoteID = card.card.noteID } label: {
                        Label("Edit Note", systemImage: "pencil")
                    }
                    Menu {
                        ForEach(Flag.allCases) { flag in
                            Button { Task { await model.setFlag(flag.rawValue) } } label: {
                                Label(flag.name, systemImage: model.currentFlag == flag.rawValue ? "checkmark" : "flag.fill")
                            }
                        }
                    } label: { Label("Flag", systemImage: "flag") }
                    Button { Task { await model.buryCard() } } label: { Label("Bury Card", systemImage: "eye.slash") }
                    Button { Task { await model.buryNote() } } label: { Label("Bury Note", systemImage: "eye.slash") }
                    Button { Task { await model.suspendCard() } } label: { Label("Suspend Card", systemImage: "pause.circle") }
                    Button { Task { await model.suspendNote() } } label: { Label("Suspend Note", systemImage: "pause.circle") }
                    Button(role: .destructive) { Task { await model.deleteNote() } } label: {
                        Label("Delete Note", systemImage: "trash")
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
        }
    }
}

struct IdentifiedID: Identifiable {
    let id: Int64
}

enum Flag: UInt32, CaseIterable, Identifiable {
    case off = 0, red, orange, green, blue, pink, turquoise, purple
    var id: UInt32 { rawValue }
    var name: String {
        switch self {
        case .off: return "No Flag"
        case .red: return "Red"
        case .orange: return "Orange"
        case .green: return "Green"
        case .blue: return "Blue"
        case .pink: return "Pink"
        case .turquoise: return "Turquoise"
        case .purple: return "Purple"
        }
    }
}

private struct CountsBar: View {
    let counts: QueueCounts
    let queue: Anki_Scheduler_QueuedCards.Queue?

    var body: some View {
        HStack(spacing: 14) {
            count(counts.new, .blue, active: queue == .new)
            count(counts.learning, .red, active: queue == .learning)
            count(counts.review, .green, active: queue == .review)
        }
        .font(.subheadline.monospacedDigit())
        .padding(.vertical, 6)
    }

    private func count(_ n: Int, _ color: Color, active: Bool) -> some View {
        Text("\(n)")
            .foregroundStyle(color)
            .underline(active)
            .fontWeight(active ? .bold : .regular)
    }
}

private struct AnswerBar: View {
    @ObservedObject var model: ReviewerModel

    var body: some View {
        Group {
            if model.showingAnswer, let labels = model.current?.intervalLabels {
                HStack(spacing: 8) {
                    ForEach(Rating.allCases, id: \.rawValue) { rating in
                        let idx = rating.rawValue - 1
                        Button {
                            Task { await model.answer(rating) }
                        } label: {
                            #if os(macOS)
                            VStack(spacing: 2) {
                                Text(rating.title).foregroundStyle(rating.color)
                                if idx < labels.count {
                                    Text(labels[idx]).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            #else
                            VStack(spacing: 2) {
                                Text(idx < labels.count ? labels[idx] : "").font(.caption2)
                                Text(rating.title).font(.headline)
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            #endif
                        }
                        #if os(macOS)
                        .buttonStyle(.bordered)
                        .help(idx < labels.count ? labels[idx] : rating.title)
                        .accessibilityValue(idx < labels.count ? labels[idx] : "")
                        #else
                        .buttonStyle(.borderedProminent)
                        .tint(rating.color)
                        #endif
                    }
                }
            } else {
                Button {
                    Task { await model.showAnswer() }
                } label: {
                    #if os(macOS)
                    Text("Show Answer")
                    #else
                    Text("Show Answer").frame(maxWidth: .infinity, minHeight: 44)
                    #endif
                }
                .buttonStyle(.bordered)
                .disabled(model.current == nil)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

extension Rating {
    var title: String {
        switch self {
        case .again: return "Again"
        case .hard: return "Hard"
        case .good: return "Good"
        case .easy: return "Easy"
        }
    }

    var color: Color {
        switch self {
        case .again: return .red
        case .hard: return .orange
        case .good: return .green
        case .easy: return .blue
        }
    }
}

private struct CongratsView: View {
    let info: Anki_Scheduler_CongratsInfoResponse?
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.seal.fill").font(.system(size: 56)).foregroundStyle(.green)
            Text("Congratulations!").font(.title.bold())
            Text("You have finished this deck for now.").foregroundStyle(.secondary)
            if let info {
                if info.learnRemaining > 0 {
                    Text("\(info.learnRemaining) learning card(s) due in \(Self.minutes(info.secsUntilNextLearn)).")
                        .multilineTextAlignment(.center)
                }
                if info.haveSchedBuried || info.haveUserBuried {
                    Text("Some related or buried cards were delayed until tomorrow.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("Done", action: onDone).buttonStyle(.bordered)
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
    }

    static func minutes(_ secs: UInt32) -> String {
        secs < 60 ? "less than a minute" : "\(secs / 60) minute(s)"
    }
}

struct ToastView: View {
    @Binding var text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(.subheadline)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.thinMaterial, in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { self.text = nil }
                }
        }
    }
}
