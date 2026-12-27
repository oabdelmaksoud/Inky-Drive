import Foundation
import Security

/// The Muse pairing is a credential: it is kept in this phone's keychain only and is never logged.
struct MuseCredentials {
    var service = "com.skymuse.muse-link.v1"
    private let account = "pairing"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// A server named in the code is used only if it is one of Muse's own: see `MuseServerHosts`.
    static func decode(_ text: String) -> MusePairingRecord? {
        guard text.utf8.count <= 16_384,
              let record = try? JSONDecoder().decode(MusePairingRecord.self, from: Data(text.utf8)),
              !record.node_id.isEmpty, !record.access_token.isEmpty, !record.refresh_token.isEmpty else { return nil }
        return record
    }

    func load() -> MusePairingRecord? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(MusePairingRecord.self, from: data)
    }

    /// Readable after the first unlock, because Muse can replace the tokens while the phone is locked.
    /// Updates in place, so a failed save never loses the pairing that is already there.
    func save(_ record: MusePairingRecord) -> Bool {
        guard let data = try? JSONEncoder().encode(record) else { return false }
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard updated == errSecItemNotFound else { return updated == errSecSuccess }
        return SecItemAdd(query.merging(values) { first, _ in first } as CFDictionary, nil) == errSecSuccess
    }

    func delete() { SecItemDelete(query as CFDictionary) }
}
