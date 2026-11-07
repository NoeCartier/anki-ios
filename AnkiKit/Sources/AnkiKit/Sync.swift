// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// AnkiWeb (or self-hosted sync server) synchronisation, following the flow in
// AnkiDroid's Sync.kt / SyncWorker.kt and desktop's aqt/sync.py.

import Foundation

public enum SyncOutcome: Equatable, Sendable {
    case noChanges
    case synced
    /// Both sides changed in incompatible ways; the user must choose a
    /// direction and call `fullSync(upload:)`.
    case fullSyncRequired(serverMessage: String)
    case fullSyncCompleted(uploaded: Bool)
}

public struct SyncCredentials: Codable, Equatable, Sendable {
    public var username: String
    public var hkey: String
    /// Endpoint returned by the server (AnkiWeb shards users) or a custom
    /// self-hosted server URL.
    public var endpoint: String?

    public init(username: String, hkey: String, endpoint: String?) {
        self.username = username
        self.hkey = hkey
        self.endpoint = endpoint
    }

    var auth: Anki_Sync_SyncAuth {
        var a = Anki_Sync_SyncAuth()
        a.hkey = hkey
        if let endpoint, !endpoint.isEmpty { a.endpoint = endpoint }
        a.ioTimeoutSecs = 60
        return a
    }
}

public final class SyncService: @unchecked Sendable {
    private let backend: AnkiBackend

    public init(backend: AnkiBackend) {
        self.backend = backend
    }

    /// - Parameter endpoint: custom sync server URL, or nil for AnkiWeb.
    public func login(username: String, password: String, endpoint: String?) throws -> SyncCredentials {
        let auth = try backend.syncLogin(username: username, password: password, endpoint: endpoint)
        return SyncCredentials(
            username: username,
            hkey: auth.hkey,
            endpoint: auth.hasEndpoint ? auth.endpoint : endpoint
        )
    }

    /// Normal (incremental) sync. Media is synced in the background by the
    /// backend when `syncMedia` is true; poll `mediaSyncStatus()` for progress.
    /// `credentials` is updated in place if the server redirects us.
    public func sync(_ credentials: inout SyncCredentials, syncMedia: Bool) throws -> SyncOutcome {
        let response = try backend.syncCollection(auth: credentials.auth, syncMedia: syncMedia)
        if response.hasNewEndpoint, !response.newEndpoint.isEmpty {
            credentials.endpoint = response.newEndpoint
        }
        lastServerMediaUsn = response.serverMediaUsn
        switch response.required {
        case .noChanges:
            return .noChanges
        case .normalSync:
            return .synced
        case .fullSync:
            return .fullSyncRequired(serverMessage: response.serverMessage)
        case .fullDownload:
            try fullSync(credentials, upload: false, syncMedia: syncMedia)
            return .fullSyncCompleted(uploaded: false)
        case .fullUpload:
            try fullSync(credentials, upload: true, syncMedia: syncMedia)
            return .fullSyncCompleted(uploaded: true)
        case .UNRECOGNIZED:
            return .synced
        }
    }

    private var lastServerMediaUsn: Int32?

    /// One-way sync replacing the remote (upload) or local (download)
    /// collection. rslib closes and reopens the collection itself.
    public func fullSync(_ credentials: SyncCredentials, upload: Bool, syncMedia: Bool) throws {
        try backend.fullUploadOrDownload(
            auth: credentials.auth,
            upload: upload,
            serverUsn: syncMedia ? lastServerMediaUsn : nil
        )
        if syncMedia {
            try backend.syncMedia(credentials.auth)
        }
    }

    public func syncMediaOnly(_ credentials: SyncCredentials) throws {
        try backend.syncMedia(credentials.auth)
    }

    /// Whether the collection has local changes / needs a full sync.
    public func status(_ credentials: SyncCredentials) throws -> Anki_Sync_SyncStatusResponse.Required {
        try backend.syncStatus(credentials.auth).required
    }

    public func mediaSyncStatus() throws -> (active: Bool, progress: String) {
        let s = try backend.mediaSyncStatus()
        let p = s.progress
        return (s.active, [p.checked, p.added, p.removed].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Human-readable progress for the current collection sync, if any.
    public func progressText() -> String? {
        guard let progress = try? backend.latestProgress() else { return nil }
        switch progress.value {
        case let .normalSync(p)?:
            return [p.stage, p.added, p.removed].filter { !$0.isEmpty }.joined(separator: "\n")
        case let .fullSync(p)?:
            guard p.total > 0 else { return nil }
            let pct = Int(Double(p.transferred) / Double(p.total) * 100)
            return "\(pct)%"
        case let .mediaSync(p)?:
            return [p.checked, p.added, p.removed].filter { !$0.isEmpty }.joined(separator: "\n")
        default:
            return nil
        }
    }

    /// Ask an in-flight sync to stop. It will fail with an Interrupted error.
    public func abort() {
        try? backend.abortSync()
    }
}
