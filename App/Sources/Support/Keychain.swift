// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import Foundation
import Security

/// Stores the AnkiWeb sync key (hkey) in the Keychain, never in UserDefaults.
enum Keychain {
    #if os(macOS)
    private static let service = "ankimac.sync"
    #else
    private static let service = "ankiios.sync"
    #endif
    private static let account = "credentials"

    static func credentialStore(for paths: CollectionPaths) -> SyncCredentialStore<SyncCredentials> {
        let markerURL = paths.folder.deletingLastPathComponent()
            .appendingPathComponent("AnkiWeb", isDirectory: true)
            .appendingPathComponent("installation")
        return SyncCredentialStore(
            markerURL: markerURL,
            legacyCollectionURL: paths.collection,
            read: { try loadCredentials() },
            write: { try save($0) },
            delete: { try clear() }
        )
    }

    private static func itemQuery(synchronizable: Any = false) -> [String: Any] {
        let local: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(macOS)
        // The native app uses the Mac login keychain and its own service.
        // Leave iOS-only Data Protection attributes on the mobile path.
        return local
        #else
        return local.merging([kSecAttrSynchronizable as String: synchronizable]) { _, new in new }
        #endif
    }

    private static func save(_ creds: SyncCredentials) throws {
        let data = try JSONEncoder().encode(creds)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updated = SecItemUpdate(itemQuery() as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw StorageError() }

        var item = itemQuery()
        #if os(iOS)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        item[kSecValueData as String] = data
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw StorageError() }
    }

    private static func loadCredentials() throws -> SyncCredentials? {
        var query = itemQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw StorageError() }
        return try JSONDecoder().decode(SyncCredentials.self, from: data)
    }

    private static func clear() throws {
        #if os(macOS)
        let query = itemQuery()
        #else
        // Also remove any synchronizable variant of this exact service/account.
        let query = itemQuery(synchronizable: kSecAttrSynchronizableAny)
        #endif
        let deleted = SecItemDelete(query as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw StorageError() }
    }

    private struct StorageError: LocalizedError {
        var errorDescription: String? { "The sync account could not be updated in the Keychain." }
    }
}
