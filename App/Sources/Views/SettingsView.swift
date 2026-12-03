// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @AppStorage("syncMedia") private var syncMedia = true
    @AppStorage("autoSyncOnOpen") private var autoSyncOnOpen = false
    @AppStorage("showPlayButtons") private var showPlayButtons = true
    @AppStorage("autoplayAudio") private var autoplay = true
    @AppStorage("customSyncServer") private var customServer = ""
    @AppStorage("cardZoom") private var cardZoom = 100.0
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var showingLogin = false
    @State private var showingImporter = false

    var body: some View {
        Form {
            Section("Sync") {
                if let creds = app.credentials {
                    LabeledContent("Account", value: creds.username)
                    Button("Log Out", role: .destructive) { app.logout() }
                        .disabled(app.isSyncing)
                } else {
                    Button("Log In to AnkiWeb…") { showingLogin = true }
                        .disabled(app.isSyncing)
                }
                Toggle("Sync media", isOn: $syncMedia)
                Toggle("Sync when app opens", isOn: $autoSyncOnOpen)
                TextField("Custom sync server (optional)", text: $customServer)
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
            }
            Section("Review") {
                Toggle("Play audio automatically", isOn: $autoplay)
                Toggle("Show audio play buttons", isOn: $showPlayButtons)
                VStack(alignment: .leading) {
                    Text("Card zoom: \(Int(cardZoom))%")
                    Slider(value: $cardZoom, in: 50...200, step: 10)
                }
            }
            Section("Collection") {
                Button { showingImporter = true } label: {
                    Label("Import…", systemImage: "square.and.arrow.down")
                }
                .disabled(app.isSyncing)
                Button("Check Database") { Task { await app.checkDatabase() } }
                Button {
                    Task {
                        exporting = true
                        exportURL = await app.exportCollection()
                        exporting = false
                    }
                } label: {
                    HStack {
                        Text("Export Collection (.colpkg)")
                        if exporting { Spacer(); ProgressView() }
                    }
                }
                if let exportURL {
                    ShareLink(item: exportURL) { Label("Share \(exportURL.lastPathComponent)", systemImage: "square.and.arrow.up") }
                }
            }
            Section("About") {
                Text("""
                Built on Anki's open-source core (ankitects/anki, AGPL-3.0) and \
                ideas from AnkiDroid (GPL-3.0). This app is free software under \
                the GNU AGPL v3 or later. Not affiliated with Ankitects.
                """)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        .navigationTitle("Settings")
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.ankiPackage, .ankiCollectionPackage]
        ) { result in
            if case let .success(url) = result {
                Task { await app.importFile(url) }
            }
        }
        .sheet(isPresented: $showingLogin) {
            #if os(macOS)
            SyncLoginView().frame(idealWidth: 380, idealHeight: 255)
            #else
            NavigationStack { SyncLoginView() }
            #endif
        }
    }
}
