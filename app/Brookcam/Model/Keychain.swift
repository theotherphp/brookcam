import Foundation
import Security

/// Passwords and keys, kept in the login Keychain instead of brookcam.env.
/// Items belong to Brookcam's signature, so other apps can't read them
/// without the user's say-so, and a signed update keeps access.
nonisolated enum Keychain {
    private static let service = "com.brookcam.Brookcam"

    enum Item: String {
        case cameraPassword = "camera-password"
        case youtubeRefreshToken = "youtube-refresh-token"
        case streamKey = "youtube-stream-key"
        case pushoverToken = "pushover-app-token"
        case pushoverUser = "pushover-user-key"

        var label: String {
            switch self {
            case .cameraPassword: "Brookcam camera password"
            case .youtubeRefreshToken: "Brookcam YouTube sign-in"
            case .streamKey: "Brookcam YouTube stream key"
            case .pushoverToken: "Brookcam Pushover app token"
            case .pushoverUser: "Brookcam Pushover user key"
            }
        }
    }

    static func read(_ item: Item) -> String {
        var query = base(item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Saves the value, or removes the item when the value is empty.
    @discardableResult
    static func write(_ value: String, for item: Item) -> Bool {
        let query = base(item)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = item.label
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ item: Item) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
        ]
    }
}
