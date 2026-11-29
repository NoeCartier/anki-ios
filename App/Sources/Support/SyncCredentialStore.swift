// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import Foundation

/// Serializes access to the installation marker and the account's secure storage.
final class SyncCredentialStore<Credential: Sendable>: @unchecked Sendable {
    private enum Marker: String {
        case cleanupPending = "1:cleanup-pending"
        case ready = "1:ready"
    }

    private let markerURL: URL
    private let legacyCollectionURL: URL
    private let read: @Sendable () throws -> Credential?
    private let write: @Sendable (Credential) throws -> Void
    private let delete: @Sendable () throws -> Void
    private let lock = NSLock()

    init(
        markerURL: URL,
        legacyCollectionURL: URL,
        read: @escaping @Sendable () throws -> Credential?,
        write: @escaping @Sendable (Credential) throws -> Void,
        delete: @escaping @Sendable () throws -> Void
    ) {
        self.markerURL = markerURL
        self.legacyCollectionURL = legacyCollectionURL
        self.read = read
        self.write = write
        self.delete = delete
    }

    /// Run before opening the collection, since opening creates the legacy migration evidence.
    func prepareInstallation() throws {
        try lock.withLock { _ = try installationMarker() }
    }

    func prepareForAuthentication() throws {
        try lock.withLock { try finishPendingCleanup() }
    }

    func restore() throws -> Credential? {
        try lock.withLock {
            try finishPendingCleanup()
            return try read()
        }
    }

    func save(_ credential: Credential) throws {
        try lock.withLock {
            try finishPendingCleanup()
            try write(credential)
        }
    }

    func clear() throws {
        try lock.withLock {
            // Persist the intent first so a failed deletion or interrupted logout
            // cannot restore the account on the next launch.
            do {
                try setMarker(.cleanupPending)
            } catch {
                // Logout can still succeed if only the filesystem write failed.
                try delete()
                return
            }
            try finishPendingCleanup()
        }
    }

    private func finishPendingCleanup() throws {
        guard try installationMarker() == .cleanupPending else { return }
        try delete()
        try setMarker(.ready)
    }

    private func installationMarker() throws -> Marker {
        do {
            let data = try Data(contentsOf: markerURL)
            guard let value = String(data: data, encoding: .utf8),
                  let marker = Marker(rawValue: value) else { throw InvalidMarker() }
            return marker
        } catch where Self.isMissingFile(error) {
            // Older builds opened this database on every launch, before a user
            // could sign in. A retained sandbox therefore has this file.
            let marker: Marker = try hasLegacyCollection() ? .ready : .cleanupPending
            try setMarker(marker)
            return marker
        }
    }

    private func hasLegacyCollection() throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: legacyCollectionURL.path)
            return attributes[.type] as? FileAttributeType == .typeRegular
        } catch where Self.isMissingFile(error) {
            return false
        }
    }

    private func setMarker(_ marker: Marker) throws {
        try FileManager.default.createDirectory(
            at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(marker.rawValue.utf8).write(to: markerURL, options: .atomic)
    }

    private static func isMissingFile(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    private struct InvalidMarker: LocalizedError {
        var errorDescription: String? { "The sync installation marker could not be read." }
    }
}
