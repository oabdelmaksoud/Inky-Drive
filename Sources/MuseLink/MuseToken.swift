import Foundation
import Security

/// The owner's Muse SDK token. It is a credential: it is kept in this phone's keychain only and is never logged.
/// It is kept apart from the pairing, so that pairing again doesn't need a new one.
public struct MuseToken {
    var service = "com.skymuse.sdk-token.v1"

    public init() {}
    init(service: String) { self.service = service }

    /// The token in a text that was copied from Muse's page, if there is exactly one.
    public static func find(in text: String) -> String? {
        guard text.utf8.count <= 4_096 else { return nil }
        let found = Set(text.matches(of: #/mgst_[A-Za-z0-9_\-]{7,91}(?![A-Za-z0-9_\-])/#).map { String($0.output) })
        return found.count == 1 ? found.first : nil
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "token"]
    }

    public func load() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return Self.find(in: String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    public func save(_ token: String) -> Bool {
        let values: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard updated == errSecItemNotFound else { return updated == errSecSuccess }
        return SecItemAdd(query.merging(values) { first, _ in first } as CFDictionary, nil) == errSecSuccess
    }

    public func delete() { SecItemDelete(query as CFDictionary) }
}
