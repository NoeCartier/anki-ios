// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Home screen: the deck tree with due counts (AnkiDroid's DeckPicker).

import AnkiKit
import SwiftUI

struct DeckListView: View {
    @EnvironmentObject private var model: AppModel
    let browse: (String) -> Void
    let startReview: (DeckRow) -> Void
    @State private var showingAddNote = false
    @State private var showingLogin = false
    @State private var newDeckName: String?
    @State private var renaming: DeckRow?
    @State private var renameText = ""
    @State private var deleting: DeckRow?
    @State private var optionsFor: DeckRow?
    #if os(macOS)
    @State private var selectedDeck: Int64?
    #endif

    var body: some View {
        deckContent
        .overlay {
            if model.decks.isEmpty && !model.isSyncing {
                ContentUnavailableView {
                    Label("No decks", systemImage: "rectangle.stack")
                } description: {
                    Text("Add notes, import an .apkg deck, or sync with AnkiWeb.")
                }
                .allowsHitTesting(false)
            }
        }
        .refreshable {
            if model.credentials != nil { await model.sync() } else { await model.refresh() }
        }
        .navigationTitle("Decks")
        .toolbar { toolbar }
        #if os(iOS)
        .sheet(isPresented: $showingAddNote, onDismiss: { Task { await model.refresh() } }) {
            NavigationStack { NoteEditorView(mode: .add) }
        }
        .sheet(isPresented: $showingLogin) { NavigationStack { SyncLoginView() } }
        .sheet(item: $optionsFor, onDismiss: { Task { await model.refresh() } }) { row in
            NavigationStack { DeckOptionsView(deckID: row.id, deckName: row.fullName) }
        }
        #else
        .sheet(item: $optionsFor, onDismiss: { Task { await model.refresh() } }) { row in
            DeckOptionsView(deckID: row.id, deckName: row.fullName)
                .frame(idealWidth: 460, idealHeight: 460)
        }
        #endif
        .alert("New Deck", isPresented: Binding(get: { newDeckName != nil }, set: { if !$0 { newDeckName = nil } })) {
            TextField("Name (use :: for subdecks)", text: Binding(get: { newDeckName ?? "" }, set: { newDeckName = $0 }))
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newDeckName ?? ""
                Task { await model.createDeck(named: name) }
            }
        }
        .alert("Rename Deck", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let row = renaming {
                    let name = renameText
                    Task { await model.renameDeck(row.id, to: name) }
                }
            }
        }
        .confirmationDialog(
            "Delete \(deleting?.fullName ?? "deck") and all its cards?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let row = deleting { Task { await model.deleteDeck(row.id) } }
            }
        }
    }

    @ViewBuilder private var deckContent: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Table(model.decks, selection: $selectedDeck) {
                TableColumn("Deck") { row in
                    HStack(spacing: 4) {
                        Color.clear.frame(width: CGFloat(min(row.depth, 8)) * 10, height: 1)
                        if row.hasChildren {
                            Button {
                                Task { await model.toggleCollapsed(row) }
                            } label: {
                                Image(systemName: row.collapsed ? "chevron.right" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .frame(width: 14)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(row.collapsed ? "Expand \(row.name)" : "Collapse \(row.name)")
                        } else {
                            Color.clear.frame(width: 14, height: 1)
                        }
                        Text(row.name).lineLimit(1)
                        if row.filtered {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Filtered deck")
                        }
                    }
                }
                .width(min: 130, ideal: 300)
                TableColumn("New") { row in desktopCount(row.newCount) }.width(55)
                TableColumn("Learn") { row in desktopCount(row.learnCount) }.width(55)
                TableColumn("Due") { row in desktopCount(row.reviewCount) }.width(55)
            }
            .contextMenu(forSelectionType: Int64.self) { selection in
                if selection.count == 1, let row = model.decks.first(where: { selection.contains($0.id) }) {
                    deckActions(row)
                }
            } primaryAction: { selection in
                if selection.count == 1, let row = model.decks.first(where: { selection.contains($0.id) }) {
                    startReview(row)
                }
            }
            .disabled(model.isSyncing)

            if desktopHasStatus || !model.studiedToday.isEmpty {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { desktopStatus }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) { desktopStatus }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
        #else
        List {
            SyncBanner(state: model.syncState, cancellable: model.canCancelSync) { model.cancelSync() }
            ForEach(model.decks) { row in
                DeckRowView(row: row) {
                    Task { await model.toggleCollapsed(row) }
                }
                .contentShape(Rectangle())
                .onTapGesture { startReview(row) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { deleting = row } label: { Label("Delete", systemImage: "trash") }
                    Button { optionsFor = row } label: { Label("Options", systemImage: "gearshape") }
                        .tint(.gray)
                }
                .contextMenu { deckActions(row) }
            }
            .disabled(model.isSyncing)
            if !model.studiedToday.isEmpty {
                Text(model.studiedToday)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        #endif
    }

    #if os(macOS)
    @ViewBuilder private var desktopStatus: some View {
        if desktopHasStatus {
            SyncBanner(state: model.syncState, cancellable: false) {}
        }
        if !model.studiedToday.isEmpty {
            Text(model.studiedToday)
        }
    }

    private var desktopHasStatus: Bool {
        if case .idle = model.syncState { return false }
        return true
    }

    private func desktopCount(_ count: Int) -> some View {
        Text(count.formatted())
            .monospacedDigit()
            .foregroundStyle(count == 0 ? .secondary : .primary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
    #endif

    @ViewBuilder private func deckActions(_ row: DeckRow) -> some View {
        Button { startReview(row) } label: { Label("Study", systemImage: "play") }
        Button { browse("deck:\"\(row.fullName)\"") } label: { Label("Browse", systemImage: "magnifyingglass") }
        Button { renameText = row.fullName; renaming = row } label: { Label("Rename", systemImage: "pencil") }
        Button { optionsFor = row } label: { Label("Options", systemImage: "gearshape") }
        Button(role: .destructive) { deleting = row } label: { Label("Delete", systemImage: "trash") }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(macOS)
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                if let row = model.decks.first(where: { $0.id == selectedDeck }) { startReview(row) }
            } label: { Label("Study", systemImage: "play") }
            .disabled(selectedDeck == nil || model.isSyncing)
            Button { newDeckName = "" } label: { Label("Create Deck", systemImage: "folder.badge.plus") }
                .disabled(model.isSyncing)
        }
        #else
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { newDeckName = "" } label: { Label("Create Deck", systemImage: "folder.badge.plus") }
                .disabled(model.isSyncing)
            Button {
                if model.credentials == nil { showingLogin = true } else { Task { await model.sync() } }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .disabled(model.isSyncing || model.fullSyncPrompt != nil)
            .accessibilityLabel("Sync")
            Button { showingAddNote = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add note")
                .disabled(model.isSyncing)
        }
        #endif
    }

}

struct DeckBrowserView: View {
    @State var query: String

    var body: some View { BrowserView(query: $query) }
}

private struct DeckRowView: View {
    let row: DeckRow
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(row.depth) * 16, height: 1)
            if row.hasChildren {
                Button(action: onToggle) {
                    Image(systemName: row.collapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.collapsed ? "Expand" : "Collapse")
            } else {
                Color.clear.frame(width: 20, height: 1)
            }
            Text(row.name).lineLimit(2)
            if row.filtered {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Filtered deck")
            }
            Spacer()
            HStack(spacing: 10) {
                count(row.newCount, .blue)
                count(row.learnCount, .red)
                count(row.reviewCount, .green)
            }
            .font(.subheadline.monospacedDigit())
        }
        .padding(.vertical, 6)
    }

    private func count(_ n: Int, _ color: Color) -> some View {
        Text("\(n)")
            .foregroundStyle(n == 0 ? Color.secondary.opacity(0.5) : color)
            .frame(minWidth: 24, alignment: .trailing)
    }
}

private struct SyncBanner: View {
    let state: AppModel.SyncState
    let cancellable: Bool
    let onCancel: () -> Void

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .connecting:
            working("Connecting to the sync server…")
        case let .synchronizingCollection(progress):
            working("Synchronizing collection…", progress: progress)
        case let .synchronizingMedia(progress):
            working("Synchronizing media…", progress: progress)
        case let .finalizing(progress):
            working(progress.phase == .mediaFinalizing ? "Checking media with the sync server…" :
                "Finalizing collection sync…", progress: progress)
        case let .cancelling(text):
            working(text)
        case .completed:
            Text("Sync complete").font(.footnote)
        case let .cancelled(collectionSynced):
            Text(collectionSynced ? "Collection synced. Media sync cancelled." : "Sync cancelled")
                .font(.footnote)
        case .failed:
            Text("Sync failed").font(.footnote)
        }
    }

    private func working(_ title: String, progress: SyncProgress? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let progress, !progress.detail.isEmpty {
                    Text(progress.detail).foregroundStyle(.secondary)
                }
                if let fraction = progress?.fraction {
                    ProgressView(value: fraction)
                }
            }
            .font(.footnote)
            if progress?.fraction == nil { ProgressView() }
            Spacer()
            if cancellable {
                Button("Cancel", action: onCancel)
                    .font(.footnote)
                    .buttonStyle(.borderless)
            }
        }
    }
}
