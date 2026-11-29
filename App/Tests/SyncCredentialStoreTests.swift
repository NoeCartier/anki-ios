// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import Foundation
import XCTest
#if !os(Linux)
@testable import AnkiIOS
#endif

final class SyncCredentialStoreTests: XCTestCase {
    private final class TestKeychain: @unchecked Sendable {
        enum Failure: Error { case deletion }

        private let lock = NSLock()
        private var value: String? = "existing-login"
        private var events: [String] = []
        private var deletionFails = false
        let beforeDeletion: @Sendable () -> Void

        init(beforeDeletion: @escaping @Sendable () -> Void = {}) {
            self.beforeDeletion = beforeDeletion
        }

        func failDeletion(_ fail: Bool) {
            lock.withLock { deletionFails = fail }
        }

        var log: [String] { lock.withLock { events } }

        func read() -> String? {
            lock.withLock {
                events.append("read")
                return value
            }
        }

        func write(_ credential: String) {
            lock.withLock {
                events.append("write")
                value = credential
            }
        }

        func delete() throws {
            beforeDeletion()
            try lock.withLock {
                events.append("delete")
                if deletionFails { throw Failure.deletion }
                value = nil
            }
        }
    }

    private struct Sandbox {
        let root: URL
        var marker: URL { root.appendingPathComponent("Application Support/AnkiWeb/installation") }
        var collection: URL { root.appendingPathComponent("Application Support/AnkiCollection/collection.anki2") }

        func makeStore(_ keychain: TestKeychain) -> SyncCredentialStore<String> {
            SyncCredentialStore(
                markerURL: marker,
                legacyCollectionURL: collection,
                read: { keychain.read() },
                write: { keychain.write($0) },
                delete: { try keychain.delete() }
            )
        }

        func createCollection() throws {
            try FileManager.default.createDirectory(
                at: collection.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("local decks and history".utf8).write(to: collection)
        }
    }

    private func fixture() throws -> Sandbox {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return Sandbox(root: root)
    }

    func testFreshInstallClearsStaleCredentialsBeforeRestore() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        let store = sandbox.makeStore(keychain)

        try store.prepareInstallation()
        XCTAssertNil(try store.restore())
        XCTAssertEqual(keychain.log, ["delete", "read"])

        // Another deletion removes the sandbox while Keychain outlives it.
        try store.save("new-login")
        let reinstalled = try fixture()
        XCTAssertNil(try reinstalled.makeStore(keychain).restore())
        XCTAssertEqual(Array(keychain.log.suffix(2)), ["delete", "read"])
    }

    func testRestartRestoresCredentials() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        try sandbox.makeStore(keychain).save("new-login")

        XCTAssertEqual(try sandbox.makeStore(keychain).restore(), "new-login")
        XCTAssertEqual(keychain.log, ["delete", "write", "read"])
    }

    func testUpdateKeepsMarkerAndCredentials() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        try sandbox.makeStore(keychain).save("new-login")
        let markerBeforeUpdate = try Data(contentsOf: sandbox.marker)

        // A different app build uses the same data container and marker.
        let updated = sandbox.makeStore(keychain)
        try updated.prepareInstallation()
        XCTAssertEqual(try updated.restore(), "new-login")
        XCTAssertEqual(try Data(contentsOf: sandbox.marker), markerBeforeUpdate)
        XCTAssertEqual(keychain.log.filter { $0 == "delete" }.count, 1)
    }

    func testOffloadAndRestoreKeepCredentialsWhenCachesAreGone() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        try sandbox.makeStore(keychain).save("new-login")
        try sandbox.createCollection()
        let caches = sandbox.root.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: caches)

        XCTAssertEqual(try sandbox.makeStore(keychain).restore(), "new-login")
        XCTAssertEqual(keychain.log.filter { $0 == "delete" }.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.collection.path))
    }

    func testLogoutRemovesCredentialsAcrossRestart() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        let store = sandbox.makeStore(keychain)
        try store.save("new-login")
        try store.clear()

        XCTAssertNil(try sandbox.makeStore(keychain).restore())
        XCTAssertEqual(keychain.log, ["delete", "write", "delete", "read"])
    }

    func testFailedDeletionNeverLoadsStaleCredentialsEvenAfterCollectionCreation() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        keychain.failDeletion(true)

        try sandbox.makeStore(keychain).prepareInstallation()
        XCTAssertThrowsError(try sandbox.makeStore(keychain).restore())
        try sandbox.createCollection()
        XCTAssertThrowsError(try sandbox.makeStore(keychain).restore())
        XCTAssertThrowsError(try sandbox.makeStore(keychain).save("replacement"))
        XCTAssertEqual(keychain.log, ["delete", "delete", "delete"])

        keychain.failDeletion(false)
        XCTAssertNil(try sandbox.makeStore(keychain).restore())
        XCTAssertEqual(Array(keychain.log.suffix(2)), ["delete", "read"])
    }

    func testFailedLogoutDoesNotRestoreAccountOnNextLaunch() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        let store = sandbox.makeStore(keychain)
        try store.save("new-login")
        keychain.failDeletion(true)

        XCTAssertThrowsError(try store.clear())
        XCTAssertThrowsError(try sandbox.makeStore(keychain).restore())
        XCTAssertFalse(keychain.log.contains("read"))

        keychain.failDeletion(false)
        XCTAssertNil(try sandbox.makeStore(keychain).restore())
    }

    func testLogoutStillDeletesCredentialsIfMarkerCannotBeWritten() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        let store = sandbox.makeStore(keychain)
        try store.save("new-login")

        // A directory at the marker path prevents its atomic replacement.
        try FileManager.default.removeItem(at: sandbox.marker)
        try FileManager.default.createDirectory(at: sandbox.marker, withIntermediateDirectories: false)

        try store.clear()
        XCTAssertNil(keychain.read())
        XCTAssertEqual(keychain.log, ["delete", "write", "delete", "read"])
    }

    func testConcurrentInitializationAndRestoreWaitForDeletion() throws {
        let sandbox = try fixture()
        let deletionStarted = DispatchSemaphore(value: 0)
        let allowDeletion = DispatchSemaphore(value: 0)
        let keychain = TestKeychain {
            deletionStarted.signal()
            _ = allowDeletion.wait(timeout: .now() + 5)
        }
        let store = sandbox.makeStore(keychain)
        let initialization = expectation(description: "initialized")
        let restoration = expectation(description: "restored")
        let restoreStarted = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            do { try store.prepareForAuthentication() }
            catch { XCTFail("Initialization failed: \(error)") }
            initialization.fulfill()
        }
        XCTAssertEqual(deletionStarted.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            restoreStarted.signal()
            do {
                let credential = try store.restore()
                XCTAssertNil(credential)
            } catch {
                XCTFail("Restoration failed: \(error)")
            }
            restoration.fulfill()
        }
        XCTAssertEqual(restoreStarted.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(keychain.log.isEmpty)
        allowDeletion.signal()
        wait(for: [initialization, restoration], timeout: 5)
        XCTAssertEqual(keychain.log, ["delete", "read"])
    }

    func testLegacyUpgradeRestoresAccountWithoutTouchingCollection() throws {
        let sandbox = try fixture()
        let keychain = TestKeychain()
        try sandbox.createCollection()
        let original = try Data(contentsOf: sandbox.collection)

        let migrated = sandbox.makeStore(keychain)
        try migrated.prepareInstallation()
        XCTAssertEqual(try migrated.restore(), "existing-login")
        XCTAssertEqual(try sandbox.makeStore(keychain).restore(), "existing-login")
        XCTAssertEqual(keychain.log, ["read", "read"])
        XCTAssertEqual(try Data(contentsOf: sandbox.collection), original)
    }
}
