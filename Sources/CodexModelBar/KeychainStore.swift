import Foundation
import Security
import CodexModelBarCore

/// Secure macOS Keychain storage for optional provider API keys and proxy bearer tokens.
/// Never stores credentials in UserDefaults, plist files, or logs.
enum KeychainStore {
    private static let service = "com.ethansk.codex-model-bar.credentials"

    enum Account: String, CaseIterable {
        case geminiAPIKey = "gemini_api_key"
        case openAIAPIKey = "openai_api_key"
        case anthropicAPIKey = "anthropic_api_key"
        case openRouterAPIKey = "openrouter_api_key"
        case deepSeekAPIKey = "deepseek_api_key"
        case customOpenAIAPIKey = "custom_openai_api_key"
        case proxyBearerToken = "proxy_bearer_token"
    }

    static func account(for provider: AdvisorProvider) -> Account? {
        switch provider {
        case .gemini: return .geminiAPIKey
        case .openai: return .openAIAPIKey
        case .anthropic: return .anthropicAPIKey
        case .openrouter: return .openRouterAPIKey
        case .deepseek: return .deepSeekAPIKey
        case .customOpenAI: return .customOpenAIAPIKey
        case .ollama: return nil
        }
    }

    static func readProviderKey(_ provider: AdvisorProvider) -> String? {
        guard let account = account(for: provider) else { return nil }
        if let direct = read(account) {
            return direct
        }
        if provider == .customOpenAI {
            return read(.proxyBearerToken)
        }
        return nil
    }

    static func read(_ account: Account) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    static func write(_ value: String?, for account: Account) -> Bool {
        let cleaned = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cleaned.isEmpty {
            return delete(account)
        }
        let data = Data(cleaned.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    @discardableResult
    static func delete(_ account: Account) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
