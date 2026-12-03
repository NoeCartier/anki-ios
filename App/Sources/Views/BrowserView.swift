// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Card browser using Anki's search syntax (AnkiDroid's CardBrowser).

import AnkiKit
import SwiftUI

struct BrowserView: View {
    @EnvironmentObject private var app: AppModel
    @Binding var query: String
    @State private var loadedRevision: Int?
    @State private var rows: [BrowserRowModel] = []
    @State private var error: String?
    @State private var editing: IdentifiedID?
    @State private var searching = false
    #if os(macOS)
    @State private var selectedCard: Int64?
    #endif

    var body: some View {
        resultsView
        .overlay {
            if let error {
                ContentUnavailableView("Search error", systemImage: "exclamationmark.magnifyingglass", description: Text(error))
            } else if rows.isEmpty, !searching {
                ContentUnavailableView.search(text: query)
            }
        }
        #if os(macOS)
        .searchable(text: $query, placement: .toolbar, prompt: "Search cards")
        #else
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "deck:French is:due")
        .textInputAutocapitalization(.never)
        #endif
        .autocorrectionDisabled()
        .onSubmit(of: .search) { Task { await search() } }
        .navigationTitle("Browse")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: app.statisticsRevision) {
            guard loadedRevision != app.statisticsRevision else { return }
            await search()
        }
        .sheet(item: $editing, onDismiss: { Task { await search() } }) { item in
            #if os(macOS)
            NoteEditorView(mode: .edit(noteID: item.id)).frame(idealWidth: 475, idealHeight: 420)
            #else
            NavigationStack { NoteEditorView(mode: .edit(noteID: item.id)) }
            #endif
        }
    }

    @ViewBuilder private var resultsView: some View {
        #if os(macOS)
        Table(rows, selection: $selectedCard) {
            TableColumn("Card") { row in
                HStack(spacing: 5) {
                    if let color = row.color.background {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(color)
                            .frame(width: 6, height: 12)
                            .accessibilityHidden(true)
                    }
                    Text(column(0, in: row)).lineLimit(1)
                }
            }
            .width(min: 155, ideal: 320)
            TableColumn("Deck") { row in
                Text(column(1, in: row)).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 85, ideal: 150)
            TableColumn("Due") { row in
                Text(column(2, in: row)).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 60, ideal: 95)
        }
        .contextMenu(forSelectionType: Int64.self) { selection in
            if selection.count == 1, let id = selection.first {
                Button("Edit Note") { Task { await edit(cardID: id) } }
            }
        } primaryAction: { selection in
            if selection.count == 1, let id = selection.first {
                Task { await edit(cardID: id) }
            }
        }
        #else
        List(rows) { row in
            Button {
                Task { await edit(cardID: row.id) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.columns.first ?? "").lineLimit(2).foregroundStyle(.primary)
                    HStack {
                        Text(row.columns.count > 1 ? row.columns[1] : "")
                        Spacer()
                        Text(row.columns.count > 2 ? row.columns[2] : "")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(row.color.background)
        }
        .listStyle(.plain)
        #endif
    }

    #if os(macOS)
    private func column(_ index: Int, in row: BrowserRowModel) -> String {
        row.columns.indices.contains(index) ? row.columns[index] : ""
    }
    #endif

    private func search() async {
        guard let collection = app.collection else { return }
        searching = true
        defer { searching = false }
        let q = query
        let revision = app.statisticsRevision
        do {
            let result = try await collection.run { try $0.searchCardRows(q) }
            guard !Task.isCancelled, q == query, revision == app.statisticsRevision else { return }
            rows = result
            error = nil
            loadedRevision = revision
        } catch {
            guard !Task.isCancelled, q == query, revision == app.statisticsRevision else { return }
            rows = []
            self.error = error.localizedDescription
        }
    }

    private func edit(cardID: Int64) async {
        guard let collection = app.collection else { return }
        if let nid = try? await collection.run({ try $0.getCard(cid: cardID).noteID }) {
            editing = IdentifiedID(id: nid)
        }
    }
}

extension Anki_Search_BrowserRow.Color {
    var background: Color? {
        switch self {
        case .marked: return Color.purple.opacity(0.12)
        case .suspended: return Color.yellow.opacity(0.18)
        case .buried: return Color.gray.opacity(0.15)
        case .flagRed: return Color.red.opacity(0.15)
        case .flagOrange: return Color.orange.opacity(0.15)
        case .flagGreen: return Color.green.opacity(0.15)
        case .flagBlue: return Color.blue.opacity(0.15)
        case .flagPink: return Color.pink.opacity(0.15)
        case .flagTurquoise: return Color.teal.opacity(0.15)
        case .flagPurple: return Color.indigo.opacity(0.15)
        default: return nil
        }
    }
}
