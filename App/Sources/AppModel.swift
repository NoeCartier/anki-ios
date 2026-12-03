// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import Foundation
import OSLog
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
        case connecting
        case synchronizingCollection(SyncProgress)
        case synchronizingMedia(SyncProgress?)
        case finalizing(SyncProgress)
        case cancelling(String)
        case completed
        case cancelled(collectionSynced: Bool)
        case failed
    }

    private enum SyncTarget: Equatable {
        case login, collection, media
    }

    private final class SyncSession: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var collectionProgressReady = false

        func requestCancellation() {
            lock.withLock { cancelled = true }
        }

        var isCancelled: Bool { lock.withLock { cancelled } }
        var canReadCollectionProgress: Bool { lock.withLock { collectionProgressReady } }

        func checkCancellation() throws {
            if isCancelled { throw CancellationError() }
        }

        func prepare(_ service: SyncService) throws {
            try checkCancellation()
            try service.prepareCollectionSync()
            lock.withLock { collectionProgressReady = true }
            // The cancel RPC may have reached the backend before preparation.
            if isCancelled { try service.abortCollectionSync() }
        }
    }

    // All app models share the same installation gate and Keychain serialization.
    private static let syncAccount = Result {
        Keychain.credentialStore(for: try CollectionPaths.appDefault())
    }

    private let syncLog = Logger(subsystem: "com.anki.unofficial.ios", category: "sync")
    private let syncControl = DispatchQueue(label: "anki.sync.control", qos: .userInitiated)
    private var syncSession: SyncSession?
    private var syncTarget: SyncTarget?
    private var abortTask: Task<Void, Never>?
    private var syncTimedOut = false

    var isSyncing: Bool { syncSession != nil }
    var canCancelSync: Bool { syncTarget != nil && syncSession?.isCancelled == false }

    @Published private(set) var decks: [DeckRow] = []
    @Published private(set) var statisticsRevision = 0
    @Published private(set) var studiedToday = ""
    @Published private(set) var syncState: SyncState = .idle
    @Published private(set) var credentials: SyncCredentials?
    @Published var fullSyncPrompt: FullSyncChoice?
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
        do {
            // Persist the migration decision before opening can create a database.
            let store = try Self.syncAccount.get()
            try store.prepareInstallation()
            do {
                credentials = try store.restore()
            } catch {
                show(error, title: "Couldn't restore the sync account")
            }
            let col = try AnkiCollection(paths: CollectionPaths.appDefault())
            try col.open()
            collection = col
        } catch {
            loadError = error.localizedDescription
        }
    }

    var backend: AnkiBackend? { collection?.backend }

    // MARK: - Deck list

    func invalidateStatistics() { statisticsRevision &+= 1 }

    func refresh(showErrors: Bool = true) async {
        guard let collection else { return }
        invalidateStatistics()
        do {
            let (rows, today) = try await collection.run { b in
                (try b.deckRows(), (try? b.studiedToday()) ?? "")
            }
            decks = rows
            studiedToday = today
        } catch {
            if showErrors { show(error, title: "Couldn't load decks") }
            else { syncLog.error("Could not refresh decks after sync") }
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
        guard let collection, !isSyncing else { throw SyncFlowError.unavailable }
        let store = try Self.syncAccount.get()
        try store.prepareForAuthentication()
        let session = beginSync(target: .login)
        let service = SyncService(backend: collection.backend)
        do {
            let creds = try await withSyncCancellation(session, service: service) {
                try await collection.run { _ in
                    try session.prepare(service)
                    return try service.login(username: username, password: password, endpoint: endpoint)
                }
            }
            try session.checkCancellation()
            try store.save(creds)
            credentials = creds
            await finishSync(.idle)
        } catch {
            let cancelled = wasCancelled(error, session: session)
            let timedOut = syncTimedOut
            await finishSync(cancelled && !timedOut ? .cancelled(collectionSynced: false) : .failed)
            if timedOut { throw SyncFlowError.timedOut }
            if cancelled { throw CancellationError() }
            throw error
        }
    }

    func logout() {
        guard !isSyncing else { return }
        fullSyncPrompt = nil
        credentials = nil
        do {
            try Self.syncAccount.get().clear()
        } catch {
            show(error, title: "Couldn't finish logout")
        }
    }

    private func invalidateCredentials() {
        fullSyncPrompt = nil
        credentials = nil
        do { try Self.syncAccount.get().clear() } catch { syncLog.error("Could not clear expired credentials") }
    }

    func sync() async {
        guard fullSyncPrompt == nil else { return }
        await synchronize(confirmedUpload: nil)
    }

    func fullSync(upload: Bool, choice: FullSyncChoice) async {
        guard upload ? choice.canUpload : choice.canDownload else { return }
        await synchronize(confirmedUpload: upload)
    }

    private func synchronize(confirmedUpload: Bool?) async {
        guard let collection, let credentials, !isSyncing else { return }
        fullSyncPrompt = nil
        let session = beginSync(target: .collection)
        let service = SyncService(backend: collection.backend)
        let includeMedia = settings.syncMedia
        let logger = syncLog
        var collectionSynced = false

        do {
            let choice: FullSyncChoice? = try await withSyncCancellation(session, service: service) {
                let (decision, updated) = try await collection.run { _ in
                    try session.prepare(service)
                    var updated = credentials
                    let decision = try service.syncCollection(&updated)
                    return (decision, updated)
                }
                if updated != credentials {
                    self.credentials = updated
                    do { try Self.syncAccount.get().save(updated) } catch { syncLog.error("Could not persist sync endpoint update") }
                }

                if let decision {
                    try session.checkCancellation()
                    guard let upload = confirmedUpload,
                          upload ? decision.canUpload : decision.canDownload else { return decision }
                    syncState = .connecting
                    syncLog.info("One-way collection sync started")
                    try await collection.run { _ in
                        try session.checkCancellation()
                        if !upload { try collection.backupIfDue(force: true) }
                        try session.prepare(service)
                        try service.fullSync(updated, upload: upload)
                    }
                }

                collectionSynced = true
                syncLog.info("Collection sync finished")
                if includeMedia {
                    try session.checkCancellation()
                    syncTarget = .media
                    syncState = .synchronizingMedia(nil)
                    syncLog.info("Media sync started")
                    try await collection.run { _ in
                        try session.checkCancellation()
                        try service.startMediaSync(updated)
                        // An abort sent before media startup had no handle to signal.
                        if session.isCancelled {
                            do { try service.abortMediaSync() }
                            catch { logger.error("Backend cancellation request failed after media startup") }
                        }
                        try service.waitForMediaSync()
                    }
                    syncLog.info("Media sync finished")
                }
                return nil
            }

            syncTarget = nil
            if let choice {
                await finishSync(.idle)
                fullSyncPrompt = choice
            } else {
                await finishSync(.completed)
                await refresh(showErrors: false)
            }
        } catch {
            let target = syncTarget
            syncTarget = nil
            let interrupted = wasCancelled(error, session: session)
            let timedOut = syncTimedOut
            let expired = (error as? BackendError)?.isSyncAuthError == true
            if expired { invalidateCredentials() }
            if interrupted && !timedOut {
                await finishSync(.cancelled(collectionSynced: collectionSynced))
            } else {
                let reported: Error
                if timedOut {
                    reported = SyncFlowError.timedOut
                } else if expired {
                    reported = SyncFlowError.credentialsRejected
                } else if (error as? BackendError)?.isInterrupted == true {
                    reported = SyncFlowError.unexpectedInterruption
                } else {
                    reported = error
                }
                let kind = (error as? BackendError).map { String(describing: $0.kind) } ?? "app error"
                syncLog.error("Sync failed in \(String(describing: target), privacy: .public), error kind \(kind, privacy: .public)")
                await finishSync(.failed)
                let title = target == .media ? "Collection synced, media sync failed" : "Sync failed"
                show(reported, title: title)
            }
            await refresh(showErrors: false)
        }
    }

    func cancelSync() {
        guard let collection, let session = syncSession else { return }
        requestCancellation(session, service: SyncService(backend: collection.backend))
    }

    private func beginSync(target: SyncTarget) -> SyncSession {
        let session = SyncSession()
        syncSession = session
        syncTarget = target
        syncTimedOut = false
        syncState = .connecting
        syncLog.info("Sync started in \(String(describing: target), privacy: .public)")
        return session
    }

    private func finishSync(_ terminal: SyncState) async {
        await abortTask?.value
        abortTask = nil
        syncTarget = nil
        syncSession = nil
        syncState = terminal
        syncLog.info("Sync ended in \(String(describing: terminal), privacy: .public)")
    }

    private func requestCancellation(_ session: SyncSession, service: SyncService) {
        guard syncSession === session, let target = syncTarget, !session.isCancelled else { return }
        session.requestCancellation()
        syncState = .cancelling(syncTimedOut ? "Sync timed out. Waiting for the backend to stop…" :
            "Cancelling… Waiting for the backend to finish.")
        syncLog.info("Cancellation requested in \(String(describing: target), privacy: .public)")
        abortTask = Task {
            do {
                try await runSyncControl {
                    if target == .media {
                        try service.abortMediaSync()
                    } else {
                        try service.abortCollectionSync()
                    }
                }
            } catch {
                syncLog.error("Backend cancellation request failed")
            }
        }
    }

    private func withSyncCancellation<T: Sendable>(
        _ session: SyncSession, service: SyncService, operation: @MainActor () async throws -> T
    ) async throws -> T {
        let progress = startProgressPolling(session, service: service)
        defer { progress.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await operation()
        } onCancel: {
            Task { @MainActor in self.requestCancellation(session, service: service) }
        }
    }

    private func startProgressPolling(_ session: SyncSession, service: SyncService) -> Task<Void, Never> {
        Task {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(7_200))
            var loggedPollFailure = false
            var lastLoggedPhase: SyncProgress.Phase?
            while !Task.isCancelled, !session.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard syncSession === session, let target = syncTarget, !session.isCancelled else { return }
                if clock.now >= deadline {
                    syncTimedOut = true
                    requestCancellation(session, service: service)
                    return
                }
                guard target != .login else { continue }
                // Until Rust resets the snapshot, it can still describe the previous sync.
                if target == .collection && !session.canReadCollectionProgress { continue }
                do {
                    let progress = try await runSyncControl { try service.progress() }
                    guard !Task.isCancelled, syncSession === session,
                          syncTarget == target, !session.isCancelled else { return }
                    let nextState: SyncState
                    switch (target, progress.phase) {
                    case (.collection, .collectionFinalizing), (.media, .mediaFinalizing):
                        nextState = .finalizing(progress)
                    case (.media, .media):
                        nextState = .synchronizingMedia(progress)
                    case (.collection, .collection):
                        nextState = .synchronizingCollection(progress)
                    default:
                        continue
                    }
                    if progress.phase != lastLoggedPhase {
                        syncLog.info("Backend phase: \(String(describing: progress.phase), privacy: .public)")
                        lastLoggedPhase = progress.phase
                    }
                    if nextState != syncState { syncState = nextState }
                } catch {
                    if !loggedPollFailure {
                        loggedPollFailure = true
                        syncLog.error("Sync progress query failed")
                    }
                }
            }
        }
    }

    private func runSyncControl<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            syncControl.async {
                continuation.resume(with: Result { try body() })
            }
        }
    }

    private func wasCancelled(_ error: Error, session: SyncSession) -> Bool {
        if error is CancellationError { return true }
        return session.isCancelled && (error as? BackendError)?.isInterrupted == true
    }

    private enum SyncFlowError: LocalizedError {
        case unavailable, timedOut, credentialsRejected, unexpectedInterruption

        var errorDescription: String? {
            switch self {
            case .unavailable: "The collection is unavailable or a sync is already running."
            case .timedOut: "Sync exceeded its time limit. Try again to continue syncing."
            case .credentialsRejected: "The server rejected your sync credentials. Log in again to continue."
            case .unexpectedInterruption: "The sync connection was interrupted. Try syncing again."
            }
        }
    }

    // MARK: - Import / export

    func importFile(_ url: URL) async {
        guard let collection else { return }
        let local: URL
        do {
            local = try await collection.run { _ in try Self.copyToTemp(url) }
        } catch {
            return show(error, title: "Couldn't read file")
        }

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
        guard let collection, !isSyncing else { return }
        Task {
            do {
                _ = try await collection.run { _ in try collection.backupIfDue() }
            } catch {
                syncLog.error("Background collection backup failed")
            }
        }
    }

    // MARK: - Helpers

    func show(_ error: Error, title: String) {
        alert = AlertMessage(title: title, message: error.localizedDescription)
    }

    private nonisolated static func copyToTemp(_ url: URL) throws -> URL {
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
