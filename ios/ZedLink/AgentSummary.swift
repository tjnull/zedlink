import Foundation
import Security

// Shared with the widget. Never write conversations, titles, tokens or routes here.
struct AgentSummary: Codable, Equatable {
    static let kind = "dev.zedlink.agent-summary"
    static let lifetime: TimeInterval = 90
    let sampled: Date
    let running: Int
    let attention: Int
    var expiry: Date { sampled.addingTimeInterval(Self.lifetime) }
    func current(at date: Date) -> Bool {
        sampled <= date && date < expiry && running >= 0 && attention >= 0
    }
    // Always specify the counts-only group. Never fall back to an unscoped Keychain query.
    static func query(group: String?) -> [String: Any]? {
        guard let group, group.hasSuffix("." + kind),
              group.utf8.count == 11 + kind.utf8.count,
              group.utf8.prefix(10).allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return nil }
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccessGroup as String: group,
                kSecAttrService as String: kind,
                kSecAttrAccount as String: "counts"]
    }

    private static var item: [String: Any]? {
        query(group: Bundle.main.object(forInfoDictionaryKey: "ZedLinkSummaryAccessGroup") as? String)
    }

    static func read(now: Date = Date()) -> Self? {
        guard var request = item else { return nil }
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return decode(data, now: now)
    }

    static func decode(_ data: Data, now: Date) -> Self? {
        guard let value = try? JSONDecoder().decode(Self.self, from: data), value.current(at: now) else { return nil }
        return value
    }

    static func store(_ summary: Self?) -> Bool {
        guard let request = item else { return false }
        guard let summary, summary.current(at: Date()), let data = try? JSONEncoder().encode(summary) else {
            let status = SecItemDelete(request as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let fields: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(request as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(request.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        if status != errSecSuccess { SecItemDelete(request as CFDictionary) }
        return status == errSecSuccess
    }
}
