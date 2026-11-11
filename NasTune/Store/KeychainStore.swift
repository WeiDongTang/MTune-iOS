import Foundation
import Security

// MARK: - Keychain（密钥/密码绝不落地到配置文件或代码仓库）
/// 音源 API Key、NAS 密码、用户导入的音源脚本都只经这里读写。
protocol KeychainReading: AnyObject {
    func readString(service: String, account: String) -> String?
}

final class KeychainStore: KeychainReading {

    static let shared = KeychainStore()
    private init() {}

    private static let nasService = "cn.nastune.synology"
    private static let accountKey = "nt.nas.account"

    // MARK: 读
    func readString(service: String, account: String) -> String? {
        var query = matchQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// NAS 密码统一入口：account 与设置页保存的账号保持一致
    func readNASPassword() -> String? {
        let account = UserDefaults.standard.string(forKey: Self.accountKey) ?? ""
        guard !account.isEmpty else { return nil }
        return readString(service: Self.nasService, account: account)
    }

    // MARK: 写
    @discardableResult
    func save(_ value: String, service: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8), !account.isEmpty else { return false }
        let query = matchQuery(service: service, account: account)
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func saveNASPassword(_ password: String, account: String) -> Bool {
        UserDefaults.standard.set(account, forKey: Self.accountKey)
        return save(password, service: Self.nasService, account: account)
    }

    func delete(service: String, account: String) {
        SecItemDelete(matchQuery(service: service, account: account) as CFDictionary)
    }

    // MARK: 内部
    /// 只含主键的匹配字典：SecItemDelete / SecItemAdd 不能带 kSecReturnData、kSecMatchLimit
    private func matchQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
