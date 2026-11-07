// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Card browser using Anki's search syntax (AnkiDroid's CardBrowser).

import AnkiKit
import SwiftUI

struct BrowserView: View {
    @EnvironmentObject private var app: AppModel
    @State private var query: String
    @State private var rows: [BrowserRowModel] = []
    @State private var error: String?
    @State private var editing: IdentifiedID?
    @State private var searching = false

    init(initialQuery: String) {
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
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
        .overlay {
            if let error {
                ContentUnavailableView("Search error", systemImage: "exclamationmark.magnifyingglass", description: Text(error))
            } else if rows.isEmpty, !searching {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "deck:French is:due")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search) { Task { await search() } }
        .navigationTitle("Browse")
        .navigationBarTitleDisplayMode(.inline)
        .task { await search() }
        .sheet(item: $editing, onDismiss: { Task { await search() } }) { item in
            NavigationStack { NoteEditorView(mode: .edit(noteID: item.id)) }
        }
    }

    private func search() async {
        guard let collection = app.collection else { return }
        searching = true
        defer { searching = false }
        let q = query
        do {
            rows = try await collection.run { try $0.searchCardRows(q) }
            error = nil
        } catch {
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
