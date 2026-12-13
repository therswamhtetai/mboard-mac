import Foundation
import Security

public protocol APIKeyStoring: Sendable {
    func loadOpenRouterKey() -> String?
    func loadOpenRouterKeyResult() -> Result<String?, KeychainError>
    func saveOpenRouterKey(_ key: String) throws
    func deleteOpenRouterKey() throws
}

public extension APIKeyStoring {
    func loadOpenRouterKeyResult() -> Result<String?, KeychainError> {
        .success(loadOpenRouterKey())
    }
}

public enum KeychainError: LocalizedError, Equatable, Sendable {
    case unhandledStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unhandledStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error: \(message) (\(status))"
            }
            return "Keychain error (\(status))"
        }
    }
}

/// Uses the macOS file-based login Keychain (compatible with unsandboxed local/ad-hoc builds).
public final class KeychainStore: APIKeyStoring, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(service: String = "com.mboard.mac", account: String = "openrouter_api_key") {
        self.service = service
        self.account = account
    }

    public func loadOpenRouterKey() -> String? {
        try? loadOpenRouterKeyResult().get()
    }

    public func loadOpenRouterKeyResult() -> Result<String?, KeychainError> {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return .success(nil)
        }
        guard status == errSecSuccess else {
            return .failure(.unhandledStatus(status))
        }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            return .failure(.unhandledStatus(errSecDecode))
        }
        return .success(key)
    }

    public func saveOpenRouterKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteOpenRouterKey()
            return
        }
        let data = Data(trimmed.utf8)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.unhandledStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unhandledStatus(addStatus)
        }
    }

    public func deleteOpenRouterKey() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandledStatus(status)
        }
    }
}
