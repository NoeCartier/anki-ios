// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Owns the backend and the on-disk collection, like AnkiDroid's
// CollectionManager. All work is pushed off the main thread.

import Foundation

public struct CollectionPaths: Sendable {
    public let folder: URL
    public var collection: URL { folder.appendingPathComponent("collection.anki2") }
    public var mediaFolder: URL { folder.appendingPathComponent("collection.media", isDirectory: true) }
    public var mediaDB: URL { folder.appendingPathComponent("collection.media.db") }
    public var backups: URL { folder.appendingPathComponent("backups", isDirectory: true) }

    public init(folder: URL) {
        self.folder = folder
    }

    /// <App>/Library/Application Support/AnkiCollection
    public static func appDefault() throws -> CollectionPaths {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return CollectionPaths(folder: base.appendingPathComponent("AnkiCollection", isDirectory: true))
    }
}

public final class AnkiCollection: @unchecked Sendable {
    public let backend: AnkiBackend
    public let paths: CollectionPaths
    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "anki.collection", qos: .userInitiated)
    private var _isOpen = false

    public var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isOpen
    }

    public init(paths: CollectionPaths, backend: AnkiBackend? = nil) throws {
        self.paths = paths
        self.backend = try backend ?? AnkiBackend()
    }

    /// Open (creating if needed) the collection.
    public func open() throws {
        lock.lock(); defer { lock.unlock() }
        if _isOpen { return }
        let fm = FileManager.default
        try fm.createDirectory(at: paths.folder, withIntermediateDirectories: true)
        // rslib expects the media folder to exist (export fails otherwise).
        try fm.createDirectory(at: paths.mediaFolder, withIntermediateDirectories: true)
        try reopenLocked()
    }

    public func close(downgrade: Bool = false) throws {
        lock.lock(); defer { lock.unlock() }
        guard _isOpen else { return }
        try backend.closeCollection(downgradeToSchema11: downgrade)
        _isOpen = false
    }

    /// Run blocking backend work on a background thread.
    public func run<T: Sendable>(_ body: @escaping @Sendable (AnkiBackend) throws -> T) async throws -> T {
        let backend = backend
        return try await withCheckedThrowingContinuation { continuation in
            workQueue.async {
                continuation.resume(with: Result { try body(backend) })
            }
        }
    }

    /// Replace the whole collection with a .colpkg backup (as AnkiDroid's
    /// "import collection" does). The collection is closed and reopened.
    public func importCollectionPackage(_ file: URL) throws {
        try close()
        do {
            try backend.importCollectionPackage(
                colPath: paths.collection.path,
                backupPath: file.path,
                mediaFolder: paths.mediaFolder.path,
                mediaDb: paths.mediaDB.path
            )
        } catch {
            try open()
            throw error
        }
        try open()
    }

    /// Export everything to a .colpkg. rslib consumes (closes) the open
    /// collection while exporting, as pylib's close_for_full_sync does, so it
    /// is reopened afterwards whether or not the export succeeded.
    public func exportCollectionPackage(to url: URL, includeMedia: Bool = true) throws {
        lock.lock()
        defer { lock.unlock() }
        guard _isOpen else { throw BackendError(kind: .invalidInput, message: "collection is not open") }
        var exportError: Error?
        do {
            try backend.exportCollectionPackage(outPath: url.path, includeMedia: includeMedia, legacy: false)
        } catch {
            exportError = error
        }
        _isOpen = false
        try reopenLocked()
        if let exportError { throw exportError }
    }

    private func reopenLocked() throws {
        try backend.openCollection(
            collectionPath: paths.collection.path,
            mediaFolderPath: paths.mediaFolder.path,
            mediaDbPath: paths.mediaDB.path
        )
        _isOpen = true
    }

    /// Writes a periodic backup if one is due, as desktop does on close.
    @discardableResult
    public func backupIfDue(force: Bool = false) throws -> Bool {
        try FileManager.default.createDirectory(at: paths.backups, withIntermediateDirectories: true)
        return try backend.createBackup(backupFolder: paths.backups.path, force: force, waitForCompletion: true)
    }
}
