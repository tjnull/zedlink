import CryptoKit
import Foundation
import Security
import UIKit

/// Local-only data. The scope binds each sealed value to its own record.
final class LocalVault: @unchecked Sendable {
    static let shared = LocalVault()
    private let lock = NSLock()
    private var cached: SymmetricKey?
    private var observer: NSObjectProtocol?

    init(testKey: SymmetricKey? = nil) {
        cached = testKey
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.cached = nil
            self.lock.unlock()
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func key() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.zedlink.local",
            kSecAttrAccount as String: "storage-v1"
        ]
        var read = query
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        let key: SymmetricKey
        if status == errSecItemNotFound {
            key = SymmetricKey(size: .bits256)
            var add = query
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
        } else {
            guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
                throw CocoaError(.fileReadNoPermission)
            }
            key = SymmetricKey(data: data)
        }
        cached = key
        return key
    }

    func seal(_ data: Data, scope: String) throws -> Data {
        guard let sealed = try AES.GCM.seal(data, using: key(), authenticating: Data(scope.utf8)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        return sealed
    }

    func open(_ data: Data, scope: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(), authenticating: Data(scope.utf8))
    }

    func draft(_ name: String, defaults: UserDefaults = .standard) throws -> String {
        if let stored = defaults.data(forKey: name) {
            return String(decoding: try open(stored, scope: name), as: UTF8.self)
        }
        guard let legacy = defaults.string(forKey: name) else { return "" }
        try saveDraft(legacy, name: name, defaults: defaults)
        return legacy
    }

    func saveDraft(_ text: String, name: String, defaults: UserDefaults = .standard) throws {
        if text.isEmpty { defaults.removeObject(forKey: name) }
        else { defaults.set(try seal(Data(text.utf8), scope: name), forKey: name) }
    }
}
