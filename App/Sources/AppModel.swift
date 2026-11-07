// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let ankiPackage = UTType(importedAs: "net.ankiweb.apkg")
    static let ankiCollectionPackage = UTType(importedAs: "net.ankiweb.colpkg")
}

/// App-wide state: the open collection, the deck list and sync status.
/// Plays the role of AnkiDroid's DeckPicker view model + CollectionManager.
@MainActor
final class AppModel: ObservableObject {
    enum SyncState: Equatable {
        case idle
        case syncing(String)
        case mediaSyncing(String)
    }

    @Published private(set) var decks: [DeckRow] = []
    @Published private(set) var studiedToday = ""
    @Published private(set) var syncState: SyncState = .idle
    @Published private(set) var credentials: SyncCredentials?
    @Published var fullSyncPrompt: String?
    @Published var alert: AlertMessage?
    @Published var pendingCollectionImport: URL?
    @Published private(set) var loadError: String?

    let settings = AppSettings()
    private(set) var collection: AnkiCollection?

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    init() {
        credentials = Keychain.loadCredentials()
        do {
            let col = try AnkiCollection(paths: CollectionPaths.appDefault())
            try col.open()
            collection = col
        } catch {
            loadError = error.localizedDescription
        }
    }

    var backend: AnkiBackend? { collection?.backend }

    // MARK: - Deck list

    func refresh() async {
        guard let collection else { return }
        do {
            let (rows, today) = try await collection.run { b in
                (try b.deckRows(), (try? b.studiedToday()) ?? "")
            }
            decks = rows
            studiedToday = today
        } catch {
            show(error, title: "Couldn't load decks")
        }
    }

    func selectDeck(_ id: Int64) async {
        _ = try? await collection?.run { try $0.setCurrentDeck(did: id) }
    }

    func createDeck(named name: String) async {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, let collection else { return }
        do {
            _ = try await collection.run { try $0.createDeck(named: name) }
            await refresh()
        } catch { show(error, title: "Couldn't create deck") }
    }

    func renameDeck(_ id: Int64, to name: String) async {
        guard let collection else { return }
        do {
            _ = try await collection.run { try $0.renameDeck(deckId: id, newName: name) }
            await refresh()
        } catch { show(error, title: "Couldn't rename deck") }
    }

    func deleteDeck(_ id: Int64) async {
        guard let collection else { return }
        do {
            _ = try await collection.run { try $0.removeDecks(dids: [id]) }
            await refresh()
        } catch { show(error, title: "Couldn't delete deck") }
    }

    func toggleCollapsed(_ row: DeckRow) async {
        _ = try? await collection?.run { try $0.toggleCollapsed(deckID: row.id, collapsed: !row.collapsed) }
        await refresh()
    }

    // MARK: - Sync

    func login(username: String, password: String, endpoint: String?) async throws {
        guard let collection else { return }
        let creds = try await collection.run { b in
            try SyncService(backend: b).login(username: username, password: password, endpoint: endpoint)
        }
        Keychain.save(creds)
        credentials = creds
    }

    func logout() {
        Keychain.clear()
        credentials = nil
    }

    func sync() async {
        guard let collection, var creds = credentials, syncState == .idle else { return }
        syncState = .syncing("Syncing…")
        let progress = startProgressPolling(collection)
        defer { progress.cancel() }
        do {
            let syncMedia = settings.syncMedia
            let current = creds
            let (outcome, updated) = try await collection.run { b -> (SyncOutcome, SyncCredentials) in
                var c = current
                let outcome = try SyncService(backend: b).sync(&c, syncMedia: syncMedia)
                return (outcome, c)
            }
            if updated != creds {
                creds = updated
                Keychain.save(updated)
                credentials = updated
            }
            if case let .fullSyncRequired(message) = outcome {
                fullSyncPrompt = message
            }
        } catch {
            handleSyncError(error)
        }
        syncState = .idle
        await refresh()
        if settings.syncMedia { await watchMediaSync() }
    }

    /// Called after the user picks a direction for a required full sync.
    func fullSync(upload: Bool) async {
        guard let collection, let creds = credentials else { return }
        fullSyncPrompt = nil
        syncState = .syncing(upload ? "Uploading collection…" : "Downloading collection…")
        let progress = startProgressPolling(collection)
        defer { progress.cancel() }
        do {
            let syncMedia = settings.syncMedia
            try await collection.run { b in
                try SyncService(backend: b).fullSync(creds, upload: upload, syncMedia: syncMedia)
            }
        } catch {
            handleSyncError(error)
        }
        syncState = .idle
        await refresh()
    }

    func cancelSync() {
        if let collection { SyncService(backend: collection.backend).abort() }
    }

    private func startProgressPolling(_ collection: AnkiCollection) -> Task<Void, Never> {
        Task { [weak self] in
            let service = SyncService(backend: collection.backend)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if let text = service.progressText(), !text.isEmpty {
                    self?.syncState = .syncing(text)
                }
            }
        }
    }

    private func watchMediaSync() async {
        guard let collection else { return }
        let service = SyncService(backend: collection.backend)
        while let status = try? service.mediaSyncStatus(), status.active {
            syncState = .mediaSyncing(status.progress)
            try? await Task.sleep(for: .milliseconds(500))
        }
        syncState = .idle
    }

    private func handleSyncError(_ error: Error) {
        if let e = error as? BackendError {
            if e.isInterrupted { return }
            if e.isSyncAuthError { logout() }
        }
        show(error, title: "Sync failed")
    }

    // MARK: - Import / export

    func importFile(_ url: URL) async {
        guard let collection else { return }
        let local: URL
        do { local = try copyToTemp(url) } catch { return show(error, title: "Couldn't read file") }

        if local.pathExtension.lowercased() == "colpkg" {
            // Replaces everything: confirm first.
            pendingCollectionImport = local
            return
        }
        do {
            let summary = try await collection.run { b in try b.importDeckPackage(at: local).summary }
            alert = AlertMessage(title: "Import complete", message: summary)
        } catch {
            show(error, title: "Import failed")
        }
        try? FileManager.default.removeItem(at: local)
        await refresh()
    }

    func confirmCollectionImport() async {
        guard let collection, let file = pendingCollectionImport else { return }
        pendingCollectionImport = nil
        do {
            try await collection.run { _ in try collection.importCollectionPackage(file) }
            alert = AlertMessage(title: "Collection replaced", message: "The collection package was imported.")
        } catch {
            show(error, title: "Import failed")
        }
        try? FileManager.default.removeItem(at: file)
        await refresh()
    }

    func exportCollection() async -> URL? {
        guard let collection else { return nil }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("collection-\(Int(Date().timeIntervalSince1970)).colpkg")
        do {
            try await collection.run { _ in try collection.exportCollectionPackage(to: out) }
            return out
        } catch {
            show(error, title: "Export failed")
            return nil
        }
    }

    func checkDatabase() async {
        guard let collection else { return }
        do {
            let problems = try await collection.run { try $0.checkDatabase() }
            alert = AlertMessage(
                title: "Check Database",
                message: problems.isEmpty ? "Database rebuilt and optimized." : problems.joined(separator: "\n")
            )
        } catch { show(error, title: "Check failed") }
        await refresh()
    }

    func appDidEnterBackground() {
        _ = try? collection?.backupIfDue()
    }

    // MARK: - Helpers

    func show(_ error: Error, title: String) {
        alert = AlertMessage(title: title, message: error.localizedDescription)
    }

    private func copyToTemp(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }
}

/// User preferences that live outside the collection.
final class AppSettings: ObservableObject {
    @AppStorage("syncMedia") var syncMedia = true
    @AppStorage("autoSyncOnOpen") var autoSyncOnOpen = false
    @AppStorage("showPlayButtons") var showPlayButtons = true
    @AppStorage("autoplayAudio") var autoplayAudio = true
    @AppStorage("customSyncServer") var customSyncServer = ""
    @AppStorage("cardZoom") var cardZoom = 100.0
}
