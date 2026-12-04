import Foundation
import Security

/// Securely stores and retrieves the Windows domain password in the macOS Keychain.
public enum KeychainStore {
    private static let service = "com.eirprint.domain"

    public static func savePassword(_ password: String, account: String) throws {
        guard !account.isEmpty else { return }
        let passwordData = Data(password.utf8)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecSuccess {
            let attributes: [String: Any] = [kSecValueData as String: passwordData]
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainError.unhandledError(status: updateStatus)
            }
        } else if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = passwordData
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unhandledError(status: addStatus)
            }
        } else {
            throw KeychainError.unhandledError(status: status)
        }
    }

    public static func loadPassword(account: String) -> String? {
        guard !account.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            return nil
        }
        return password
    }

    public static func deletePassword(account: String) {
        guard !account.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Saves a `0600` user-only credential file so the `root` CUPS backend can authenticate SMB/IPP jobs
    /// when macOS Keychain is locked to the user's login session.
    public static func saveBackendSecret(_ password: String, forAccount account: String) {
        guard !account.isEmpty, !password.isEmpty else { return }
        let payload = ["account": account, "secret": password]
        guard let data = try? JSONEncoder().encode(payload) else { return }

        let systemCredURL = ProfileStore.systemDirectory.appendingPathComponent(".cred")
        if FileManager.default.isWritableFile(atPath: systemCredURL.path) ||
           FileManager.default.isWritableFile(atPath: ProfileStore.systemDirectory.path) {
            try? data.write(to: systemCredURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: systemCredURL.path)
        }

        let dir = ProfileStore.userDirectory
        let userCredURL = dir.appendingPathComponent(".cred")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: userCredURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: userCredURL.path)
    }

    /// Loads the `0600` credential file when running as `root` inside CUPS.
    public static func loadBackendSecret(forAccount account: String, macUser: String) -> String? {
        guard !account.isEmpty else { return nil }
        var candidates = [ProfileStore.systemDirectory.appendingPathComponent(".cred")]
        if !macUser.isEmpty {
            candidates.append(URL(fileURLWithPath: "/Users/\(macUser)/Library/Application Support/EirPrint/.cred"))
        }
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let dict = try? JSONDecoder().decode([String: String].self, from: data),
               dict["account"] == account,
               let secret = dict["secret"] {
                return secret
            }
        }
        return nil
    }
}

public enum KeychainError: LocalizedError {
    case unhandledError(status: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unhandledError(let status):
            return SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error (\(status))"
        }
    }
}
