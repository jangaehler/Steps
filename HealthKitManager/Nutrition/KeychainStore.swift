import Foundation
import Security

struct Credentials: Codable, Equatable {
    var clientID, subject, email, idToken, accessToken, refreshToken: String
    var expiresAt: Date
}

protocol CredentialStore {
    func load() -> Credentials?
    func save(_ credentials: Credentials) throws
    func clear()
}

struct KeychainStore: CredentialStore {
    var service = "ChatGPT"

    private var query: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "session"] }

    func load() -> Credentials? {
        var result: CFTypeRef?
        guard SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    func save(_ credentials: Credentials) throws {
        let values: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(credentials),
                                       kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw NutritionError.service(Int(status)) }
    }

    func clear() { SecItemDelete(query as CFDictionary) }
}
