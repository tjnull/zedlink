import Foundation
import Security
import Combine

actor CredentialVault {
    static let shared = CredentialVault()
    private let service = "dev.zedlink.gateway"

    private func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func gatewayAccount(_ gatewayID: String) -> String {
        "gateway:\(gatewayID.lowercased())"
    }

    /// Credentials follow the gateway identity, rather than a route or profile UUID.
    /// The UUID fallback migrates credentials written by ZedLink 1.x in place.
    func read(_ profile: ConnectionProfile) -> String? {
        let account = gatewayAccount(profile.gatewayID)
        if let token = read(account: account) { return token }
        guard let legacy = read(account: profile.id.uuidString) else { return nil }
        do {
            try write(legacy, for: profile)
            delete(account: profile.id.uuidString)
        } catch { /* Keep the legacy entry if migration cannot be committed. */ }
        return legacy
    }

    func write(_ token: String, for profile: ConnectionProfile) throws {
        let account = gatewayAccount(profile.gatewayID)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
            throw GatewayFailure.native("Could not save the device credential in Keychain.")
        }
    }

    private func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    func delete(_ profile: ConnectionProfile) {
        delete(account: gatewayAccount(profile.gatewayID))
        delete(account: profile.id.uuidString)
    }
}

@MainActor final class ProfileStore: ObservableObject {
    @Published private(set) var profiles: [ConnectionProfile] = []
    private let key = "zedlink.profiles.v1"
    @Published private var monitors = UserDefaults.standard.stringArray(forKey: "zedlink.monitors.v1") ?? []

    var monitoredRoutes: [ConnectionProfile] {
        profiles.filter { monitors.contains($0.id.uuidString) }
    }

    func monitor(_ profile: ConnectionProfile, enabled: Bool) {
        let others = monitoredRoutes.filter {
            $0.id != profile.id && (!enabled || $0.gatewayID.caseInsensitiveCompare(profile.gatewayID) != .orderedSame)
        }
        monitors = (others + (enabled ? [profile] : [])).map { $0.id.uuidString }
        UserDefaults.standard.set(monitors, forKey: "zedlink.monitors.v1")
    }
    @Published private(set) var alertReports: [UUID: String] = [:]
    @Published private(set) var syncingAlerts = false
    private var refreshRequested = false

    /// Other gateways are contacted only via the route explicitly selected for monitoring.
    func syncMonitoredAlerts(excluding current: String?) async {
        if syncingAlerts { refreshRequested = true; return }
        syncingAlerts = true
        defer { syncingAlerts = false }
        let alerts = ApprovalNotifications.shared
        repeat {
            refreshRequested = false
            for route in monitoredRoutes where route.gatewayID.caseInsensitiveCompare(current ?? "") != .orderedSame {
                guard !Task.isCancelled else { return }
                guard monitoredRoutes.contains(route), let token = await CredentialVault.shared.read(route) else {
                    alertReports[route.id] = "Pair this device"
                    continue
                }
                let gateway = GatewayClient(profile: route, token: token)
                do {
                    let status = try await gateway.apnsStatus()
                    guard monitoredRoutes.contains(route), !Task.isCancelled else { return }
                    if !alerts.enabled || !alerts.permitted {
                        if status.enabled { try await gateway.unregisterAPNs() }
                        alertReports[route.id] = "Off"
                        continue
                    }
                    guard status.supported, (status.topic ?? "dev.zedlink.app") == Bundle.main.bundleIdentifier else {
                        alertReports[route.id] = "Configure Apple Push on this gateway"
                        continue
                    }
                    guard let remote = alerts.remoteToken else {
                        alertReports[route.id] = "Waiting for Apple registration"
                        continue
                    }
                    #if ZEDLINK_APNS_development
                    let environment = "sandbox"
                    #else
                    let environment = "production"
                    #endif
                    try await gateway.registerAPNs(token: remote, environment: environment)
                    let updated = try await gateway.apnsStatus()
                    alertReports[route.id] = updated.enabled && updated.test != "expired" ?
                        "Registered · delivery unverified" : "Registration unconfirmed"
                } catch {
                    alertReports[route.id] = alerts.enabled ? "Unavailable · retry on this route" : "Removal unconfirmed · reconnect to retry"
                }
            }
        } while refreshRequested
    }

    private let lastProfileKey = "zedlink.last-profile.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let profiles = try? JSONDecoder().decode([ConnectionProfile].self, from: data) {
            self.profiles = profiles
        }
    }

    @discardableResult
    func save(_ profile: ConnectionProfile) -> ConnectionProfile {
        let saved = Self.profileForSave(profile, among: profiles)
        if let old = profiles.first(where: { $0.id == saved.id }), old != saved { monitor(old, enabled: false) }
        profiles.removeAll { $0.id == saved.id }
        profiles.append(saved)
        persist()
        return saved
    }

    static func profileForSave(_ profile: ConnectionProfile, among profiles: [ConnectionProfile]) -> ConnectionProfile {
        guard let existing = profiles.first(where: {
            $0.id == profile.id ||
                ($0.gatewayID.caseInsensitiveCompare(profile.gatewayID) == .orderedSame &&
                 normalizedEndpoint($0.endpoint) == normalizedEndpoint(profile.endpoint))
        }) else { return profile }
        var saved = profile
        saved.id = existing.id
        return saved
    }

    private static func normalizedEndpoint(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }

    var preferredProfile: ConnectionProfile? {
        if let value = UserDefaults.standard.string(forKey: lastProfileKey),
           let id = UUID(uuidString: value),
           let profile = profiles.first(where: { $0.id == id }) { return profile }
        return profiles.first
    }

    func markUsed(_ profile: ConnectionProfile) {
        UserDefaults.standard.set(profile.id.uuidString, forKey: lastProfileKey)
    }

    func remove(_ profile: ConnectionProfile) async {
        monitor(profile, enabled: false)
        profiles.removeAll { $0.id == profile.id }
        if UserDefaults.standard.string(forKey: lastProfileKey) == profile.id.uuidString {
            UserDefaults.standard.removeObject(forKey: lastProfileKey)
        }
        persist()
        let stillUsesCredential = profiles.contains {
            $0.gatewayID.caseInsensitiveCompare(profile.gatewayID) == .orderedSame
        }
        Self.forgetSessionData(profile, lastRoute: !stillUsesCredential)
        if !stillUsesCredential {
            await CredentialVault.shared.delete(profile)
            await ConversationCache.shared.remove(gatewayID: profile.gatewayID)
            ComposerLibrary.shared.forgetGateway(profile.gatewayID)
        }
    }

    static func forgetSessionData(_ profile: ConnectionProfile, lastRoute: Bool,
                                  defaults: UserDefaults = .standard) {
        let id = profile.id.uuidString
        defaults.removeObject(forKey: "zedlink.target.\(id)")
        let selection = "zedlink.selected.\(profile.gatewayID.lowercased())."
        for key in defaults.dictionaryRepresentation().keys {
            if key.hasPrefix("zedlink.draft.\(id).") || key.hasPrefix("zedlink.pending.\(id).") ||
                (lastRoute && key.hasPrefix(selection)) {
                defaults.removeObject(forKey: key)
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
