// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Add / edit notes (AnkiDroid's NoteEditor). Fields are edited as raw HTML,
// which round-trips exactly; images can be attached from the photo library.

import AnkiKit
import PhotosUI
import SwiftUI

struct NoteEditorView: View {
    enum Mode: Equatable {
        case add
        case edit(noteID: Int64)
    }

    let mode: Mode
    var onSaved: () -> Void = {}

    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var notetypes: [Anki_Notetypes_NotetypeNameId] = []
    @State private var decks: [Anki_Decks_DeckNameId] = []
    @State private var draft: NoteDraft?
    @State private var tagsText = ""
    @State private var error: String?
    @State private var toast: String?
    @State private var photoItem: PhotosPickerItem?
    @State private var photoTargetField = 0
    @FocusState private var focusedField: Int?

    var body: some View {
        Form {
            if let draft {
                if mode == .add {
                    Section {
                        Picker("Type", selection: notetypeBinding) {
                            ForEach(notetypes, id: \.id) { Text($0.name).tag($0.id) }
                        }
                        Picker("Deck", selection: deckBinding) {
                            ForEach(decks, id: \.id) { Text($0.name).tag($0.id) }
                        }
                    }
                }
                ForEach(draft.fieldNames.indices, id: \.self) { idx in
                    Section {
                        TextEditor(text: fieldBinding(idx))
                            .frame(minHeight: 70)
                            .focused($focusedField, equals: idx)
                            #if os(iOS)
                            .textInputAutocapitalization(.sentences)
                            #endif
                    } header: {
                        HStack {
                            Text(draft.fieldNames[idx])
                            Spacer()
                            PhotosPicker(selection: Binding(
                                get: { photoItem },
                                set: { photoTargetField = idx; photoItem = $0 }
                            ), matching: .images) {
                                Image(systemName: "photo")
                            }
                            .accessibilityLabel("Attach image to \(draft.fieldNames[idx])")
                        }
                    }
                }
                Section("Tags") {
                    TextField("space-separated", text: $tagsText)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                }
            } else if error == nil {
                ProgressView()
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(mode == .add ? "Add" : "Edit Note")
        #if os(macOS)
        .formStyle(.grouped)
        .modifier(DesktopSheetChrome(title: mode == .add ? "Add Note" : "Edit Note") {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(mode == .add ? "Add" : "Save") { Task { await save() } }
                .disabled(draft == nil)
        })
        #else
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(mode == .add ? "Add" : "Save") { Task { await save() } }
                    .disabled(draft == nil)
            }
        }
        #endif
        .overlay(alignment: .top) { ToastView(text: $toast) }
        .task { await load() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await attach(item, to: photoTargetField) }
        }
    }

    private var collection: AnkiCollection? { app.collection }

    private func load() async {
        guard let collection else { return }
        do {
            let mode = mode
            let (nts, dks, d) = try await collection.run { b -> ([Anki_Notetypes_NotetypeNameId], [Anki_Decks_DeckNameId], NoteDraft) in
                let nts = try b.getNotetypeNames()
                let dks = try b.getDeckNames(skipEmptyDefault: false, includeFiltered: false)
                switch mode {
                case .add:
                    return (nts, dks, try b.newNoteDraft())
                case let .edit(noteID):
                    let note = try b.getNote(nid: noteID)
                    var d = try b.noteDraft(notetypeID: note.notetypeID, deckID: 0)
                    d.fields = note.fields
                    d.tags = note.tags
                    return (nts, dks, d)
                }
            }
            notetypes = nts
            decks = dks
            draft = d
            tagsText = d.tags.joined(separator: " ")
            focusedField = 0
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        guard let collection, var d = draft else { return }
        d.tags = tagsText.split(separator: " ").map(String.init)
        let mode = mode
        let toSave = d
        do {
            try await collection.run { b in
                switch mode {
                case .add: try b.add(toSave)
                case let .edit(noteID): try b.update(noteID: noteID, fields: toSave.fields, tags: toSave.tags)
                }
            }
            onSaved()
            switch mode {
            case .add:
                // Stay open for rapid entry, like AnkiDroid; keep type/deck/tags.
                d.fields = Array(repeating: "", count: d.fields.count)
                draft = d
                error = nil
                toast = "Note added"
                focusedField = 0
            case .edit:
                dismiss()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func attach(_ item: PhotosPickerItem, to field: Int) async {
        guard let collection, let data = try? await item.loadTransferable(type: Data.self) else { return }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        let desired = "paste-\(UUID().uuidString.prefix(8)).\(ext)"
        do {
            let name = try await collection.run { try $0.addMediaFile(desiredName: desired, data: data) }
            if var d = draft, field < d.fields.count {
                d.fields[field] += "<img src=\"\(CardHTML.escapeAttribute(name))\">"
                draft = d
            }
        } catch {
            self.error = error.localizedDescription
        }
        photoItem = nil
    }

    // MARK: Bindings

    private func fieldBinding(_ idx: Int) -> Binding<String> {
        Binding(
            get: { draft.map { idx < $0.fields.count ? $0.fields[idx] : "" } ?? "" },
            set: { if draft != nil, idx < draft!.fields.count { draft!.fields[idx] = $0 } }
        )
    }

    private var notetypeBinding: Binding<Int64> {
        Binding(
            get: { draft?.notetypeID ?? 0 },
            set: { newID in
                guard let collection, let old = draft else { return }
                Task {
                    let deckID = old.deckID
                    if var d = try? await collection.run({ try $0.noteDraft(notetypeID: newID, deckID: deckID) }) {
                        // Carry over field contents by position.
                        for i in d.fields.indices where i < old.fields.count { d.fields[i] = old.fields[i] }
                        d.tags = old.tags
                        draft = d
                    }
                }
            }
        )
    }

    private var deckBinding: Binding<Int64> {
        Binding(get: { draft?.deckID ?? 0 }, set: { draft?.deckID = $0 })
    }
}
