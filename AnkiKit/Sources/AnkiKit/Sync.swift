// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import Foundation
import SwiftProtobuf

public struct FullSyncChoice: Equatable, Sendable {
    public let message: String
    public let canUpload: Bool
    public let canDownload: Bool
}

public struct SyncProgress: Equatable, Sendable {
    public enum Phase: UInt8, Sendable {
        case connecting, collection, collectionFinalizing, media, mediaFinalizing
    }

    public let phase: Phase
    public let detail: String
    public let fraction: Double?
}

public struct SyncCredentials: Codable, Equatable, Sendable {
    public var username: String
    public var hkey: String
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

public struct SyncService: Sendable {
    private enum BridgeMethod: UInt32 {
        case prepareCollection, waitForMedia, progress, clearProgress
    }

    private let backend: AnkiBackend

    public init(backend: AnkiBackend) {
        self.backend = backend
    }

    public func login(username: String, password: String, endpoint: String?) throws -> SyncCredentials {
        let auth = try backend.syncLogin(username: username, password: password, endpoint: endpoint)
        return SyncCredentials(
            username: username,
            hkey: auth.hkey,
            endpoint: auth.hasEndpoint ? auth.endpoint : endpoint
        )
    }

    /// Collection-only sync. A one-way replacement always requires confirmation.
    public func syncCollection(_ credentials: inout SyncCredentials) throws -> FullSyncChoice? {
        let response = try backend.syncCollection(auth: credentials.auth, syncMedia: false)
        if response.hasNewEndpoint, !response.newEndpoint.isEmpty {
            credentials.endpoint = response.newEndpoint
        }

        switch response.required {
        case .noChanges, .normalSync:
            return nil
        case .fullSync, .fullDownload, .fullUpload:
            return FullSyncChoice(
                message: response.serverMessage,
                canUpload: response.required != .fullDownload,
                canDownload: response.required != .fullUpload
            )
        case .UNRECOGNIZED:
            throw BackendError(kind: .invalidInput, message: "The server returned an unknown sync decision.")
        }
    }

    public func fullSync(_ credentials: SyncCredentials, upload: Bool) throws {
        try backend.fullUploadOrDownload(auth: credentials.auth, upload: upload, serverUsn: nil)
    }

    public func startMediaSync(_ credentials: SyncCredentials) throws {
        _ = try iosMethod(.clearProgress) // Clear the previous phase before starting the worker.
        try backend.syncMedia(credentials.auth)
    }

    public func waitForMediaSync() throws {
        _ = try iosMethod(.waitForMedia)
    }

    public func prepareCollectionSync() throws {
        _ = try iosMethod(.prepareCollection)
    }

    public func abortCollectionSync() throws {
        try backend.abortSync()
    }

    public func abortMediaSync() throws {
        try backend.abortMediaSync()
    }

    public func progress() throws -> SyncProgress {
        let snapshot = try iosMethod(.progress)
        guard let phaseByte = snapshot.first, let phase = SyncProgress.Phase(rawValue: phaseByte) else {
            throw BackendError(kind: .invalidInput, message: "The backend returned an unknown sync phase.")
        }
        let progress = try Anki_Collection_Progress(serializedBytes: Data(snapshot.dropFirst()))
        let lines: [String]
        var fraction: Double?

        switch progress.value {
        case let .normalSync(p)?:
            lines = [p.added, p.removed]
        case let .fullSync(p)?:
            let transferred = ByteCountFormatter.string(fromByteCount: Int64(p.transferred), countStyle: .file)
            if p.total > 0, p.transferred <= p.total {
                fraction = Double(p.transferred) / Double(p.total)
                let total = ByteCountFormatter.string(fromByteCount: Int64(p.total), countStyle: .file)
                lines = ["\(transferred) of \(total)"]
            } else {
                lines = p.transferred > 0 ? ["\(transferred) transferred"] : []
            }
        case let .mediaSync(p)?:
            lines = [p.checked, p.added, p.removed]
        default:
            lines = []
        }

        return SyncProgress(phase: phase, detail: lines.filter { !$0.isEmpty }.joined(separator: "\n"),
                            fraction: fraction)
    }

    private func iosMethod(_ method: BridgeMethod) throws -> Data {
        try backend.runMethodRaw(service: UInt32.max, method: method.rawValue, input: Data())
    }
}
