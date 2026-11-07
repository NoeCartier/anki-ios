// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Home screen: the deck tree with due counts (AnkiDroid's DeckPicker).

import AnkiKit
import SwiftUI

struct DeckListView: View {
    @EnvironmentObject private var model: AppModel
    @State private var path = NavigationPath()
    @State private var showingAddNote = false
    @State private var showingImporter = false
    @State private var showingLogin = false
    @State private var showingSettings = false
    @State private var newDeckName: String?
    @State private var renaming: DeckRow?
    @State private var renameText = ""
    @State private var deleting: DeckRow?
    @State private var optionsFor: DeckRow?

    enum Route: Hashable {
        case study(deckID: Int64, name: String)
        case browse(query: String)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if case let .syncing(text) = model.syncState {
                    SyncBanner(text: text, cancellable: true) { model.cancelSync() }
                } else if case let .mediaSyncing(text) = model.syncState {
                    SyncBanner(text: text.isEmpty ? "Syncing media…" : text, cancellable: false) {}
                }
                ForEach(model.decks) { row in
                    DeckRowView(row: row) {
                        Task { await model.toggleCollapsed(row) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { study(row) }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { deleting = row } label: { Label("Delete", systemImage: "trash") }
                        Button { optionsFor = row } label: { Label("Options", systemImage: "gearshape") }
                            .tint(.gray)
                    }
                    .contextMenu {
                        Button { study(row) } label: { Label("Study", systemImage: "play") }
                        Button { path.append(Route.browse(query: "deck:\"\(row.fullName)\"")) } label: {
                            Label("Browse", systemImage: "magnifyingglass")
                        }
                        Button { renameText = row.fullName; renaming = row } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button { optionsFor = row } label: { Label("Options", systemImage: "gearshape") }
                        Button(role: .destructive) { deleting = row } label: { Label("Delete", systemImage: "trash") }
                    }
                }
                if !model.studiedToday.isEmpty {
                    Text(model.studiedToday)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.decks.isEmpty {
                    ContentUnavailableView {
                        Label("No decks", systemImage: "rectangle.stack")
                    } description: {
                        Text("Add notes, import an .apkg deck, or sync with AnkiWeb.")
                    }
                }
            }
            .refreshable {
                if model.credentials != nil { await model.sync() } else { await model.refresh() }
            }
            .navigationTitle("Decks")
            .toolbar { toolbar }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case let .study(_, name):
                    if let col = model.collection {
                        ReviewerView(collection: col, deckName: name)
                    }
                case let .browse(query):
                    BrowserView(initialQuery: query)
                }
            }
        }
        .task {
            await model.refresh()
            if model.settings.autoSyncOnOpen { await model.sync() }
        }
        .sheet(isPresented: $showingAddNote, onDismiss: { Task { await model.refresh() } }) {
            NavigationStack { NoteEditorView(mode: .add) }
        }
        .sheet(isPresented: $showingLogin) { NavigationStack { SyncLoginView() } }
        .sheet(isPresented: $showingSettings) { NavigationStack { SettingsView() } }
        .sheet(item: $optionsFor, onDismiss: { Task { await model.refresh() } }) { row in
            NavigationStack { DeckOptionsView(deckID: row.id, deckName: row.fullName) }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.ankiPackage, .ankiCollectionPackage]
        ) { result in
            if case let .success(url) = result {
                Task { await model.importFile(url) }
            }
        }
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
        .confirmationDialog(
            "Full sync required",
            isPresented: Binding(get: { model.fullSyncPrompt != nil }, set: { if !$0 { model.fullSyncPrompt = nil } }),
            titleVisibility: .visible
        ) {
            Button("Download from AnkiWeb") { Task { await model.fullSync(upload: false) } }
            Button("Upload to AnkiWeb", role: .destructive) { Task { await model.fullSync(upload: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((model.fullSyncPrompt.map { $0.isEmpty ? "" : $0 + "\n\n" } ?? "")
                + "Your collection can't be merged. Choose which copy to keep; the other will be overwritten.")
        }
        .confirmationDialog(
            "Replace your collection?",
            isPresented: Binding(
                get: { model.pendingCollectionImport != nil },
                set: { if !$0 { model.pendingCollectionImport = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Replace Collection", role: .destructive) { Task { await model.confirmCollectionImport() } }
        } message: {
            Text("Importing a .colpkg replaces all decks, notes and review history on this device.")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button { newDeckName = "" } label: { Label("Create Deck", systemImage: "folder.badge.plus") }
                Button { showingImporter = true } label: { Label("Import…", systemImage: "square.and.arrow.down") }
                Button { path.append(Route.browse(query: "deck:current")) } label: {
                    Label("Browse", systemImage: "magnifyingglass")
                }
                Button { showingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
            } label: { Image(systemName: "line.3.horizontal") }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                if model.credentials == nil { showingLogin = true } else { Task { await model.sync() } }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .disabled(model.syncState != .idle)
            .accessibilityLabel("Sync")
            Button { showingAddNote = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add note")
        }
    }

    private func study(_ row: DeckRow) {
        Task {
            await model.selectDeck(row.id)
            path.append(Route.study(deckID: row.id, name: row.name))
        }
    }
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
            Text(row.name)
                .foregroundStyle(row.filtered ? Color.blue : Color.primary)
                .lineLimit(2)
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
    let text: String
    let cancellable: Bool
    let onCancel: () -> Void

    var body: some View {
        HStack {
            ProgressView()
            Text(text).font(.footnote).lineLimit(3)
            Spacer()
            if cancellable {
                Button("Cancel", action: onCancel).font(.footnote)
            }
        }
    }
}
