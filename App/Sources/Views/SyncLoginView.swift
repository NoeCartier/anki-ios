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
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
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
            Section {
                Button {
                    Task { await login() }
                } label: {
                    HStack {
                        Text("Log In")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(username.isEmpty || password.isEmpty || busy)
            }
        }
        .navigationTitle("Sync Account")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
    }

    private func login() async {
        busy = true
        defer { busy = false }
        do {
            let endpoint = customServer.trimmingCharacters(in: .whitespaces)
            try await app.login(username: username, password: password, endpoint: endpoint.isEmpty ? nil : endpoint)
            dismiss()
            await app.sync()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
