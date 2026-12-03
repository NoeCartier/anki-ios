// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import SwiftUI

struct SyncLoginView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("customSyncServer") private var customServer = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Email", text: $username)
                    .textContentType(.username)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            } footer: {
                Text(customServer.isEmpty
                    ? "Sign in with your AnkiWeb account to sync with Anki on other devices."
                    : "Signing in to \(customServer)")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            #if os(macOS)
            if busy {
                Section {
                    Label(app.canCancelSync ? "Connecting…" : "Cancelling…", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            #else
            Section {
                Button {
                    Task { await login() }
                } label: {
                    HStack {
                        Text("Log In")
                        if busy {
                            Spacer()
                            Text(app.canCancelSync ? "Connecting…" : "Cancelling…")
                            ProgressView()
                        }
                    }
                }
                .disabled(username.isEmpty || password.isEmpty || busy)
            }
            #endif
        }
        .interactiveDismissDisabled(busy)
        .navigationTitle("Sync Account")
        #if os(macOS)
        .formStyle(.grouped)
        .modifier(DesktopSheetChrome(title: "Sync Account") {
            cancelButton.keyboardShortcut(.cancelAction)
            Button("Log In") { Task { await login() } }
                .keyboardShortcut(.defaultAction)
                .disabled(username.isEmpty || password.isEmpty || busy)
        })
        #else
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { cancelButton }
        }
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel") {
            if busy { app.cancelSync() } else { dismiss() }
        }
        .disabled(busy && !app.canCancelSync)
    }

    private func login() async {
        busy = true
        defer { busy = false }
        do {
            let endpoint = customServer.trimmingCharacters(in: .whitespaces)
            try await app.login(username: username, password: password, endpoint: endpoint.isEmpty ? nil : endpoint)
            dismiss()
            await app.sync()
        } catch is CancellationError {
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
