import LocalAuthentication
import SwiftUI
import UIKit

/// Protects foreground access. Notification previews and Live Activities have independent settings.
@MainActor final class DeviceLock: ObservableObject {
    private static let key = "zedlink.requireOwner"
    private static let approveKey = "zedlink.authenticateApprovals"
    @Published private(set) var verifyGrants = UserDefaults.standard.bool(forKey: DeviceLock.approveKey)
    @Published private(set) var enabled: Bool
    @Published private(set) var locked: Bool
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    private var context: LAContext?
    private var covers: [UIView] = []

    init() {
        let configured = UserDefaults.standard.bool(forKey: Self.key)
        enabled = configured
        locked = configured
    }

    func phaseChanged(_ phase: ScenePhase) {
        if phase == .active {
            covers.forEach { $0.removeFromSuperview() }
            covers.removeAll()
            return
        }
        if phase == .background {
            context?.invalidate()
            context = nil
            busy = false
            if enabled {
                locked = true
                ApprovalNotifications.shared.handler = nil
            }
        }
        // A SwiftUI overlay on the TabView would leave sheets visible in the app switcher.
        guard enabled, covers.isEmpty else { return }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where !window.isHidden && window.windowLevel == .normal {
                window.endEditing(true)
                let cover = UIView(frame: window.bounds)
                cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cover.backgroundColor = .systemBackground
                window.addSubview(cover)
                covers.append(cover)
            }
        }
    }

    func changeGrantVerification(_ enabled: Bool) {
        guard !busy else { return }
        let attempt = LAContext()
        context = attempt
        busy = true
        message = ""
        Task {
            let allowed = try? await attempt.evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: "Change verification for agent approvals")
            guard context === attempt else { return }
            context = nil
            busy = false
            guard allowed == true else { message = "Verification unchanged."; return }
            UserDefaults.standard.set(enabled, forKey: Self.approveKey)
            verifyGrants = enabled
        }
    }

    static var requiresGrantVerification: Bool { UserDefaults.standard.bool(forKey: approveKey) }

    static func verifyGrant() async -> Bool {
        let attempt = LAContext()
        let allowed = try? await attempt.evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: "Confirm this agent permission in Zed")
        return allowed == true && !Task.isCancelled
    }

    func authenticate(setting: Bool? = nil) {
        guard !busy else { return }
        let attempt = LAContext()
        guard attempt.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            message = "Set up a device passcode to use app lock."
            return
        }
        message = ""
        busy = true
        context = attempt
        Task {
            let reason = setting == nil ? "Unlock ZedLink" : "Change ZedLink app lock"
            let verified = try? await attempt.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard context === attempt else { return }
            context = nil
            busy = false
            guard verified == true else { message = "Authentication cancelled or unavailable."; return }
            if let setting {
                UserDefaults.standard.set(setting, forKey: Self.key)
                enabled = setting
            }
            locked = false
        }
    }
}

struct LockedScreen: View {
    @ObservedObject var lock: DeviceLock
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(ZLTheme.focus)
            Text("ZedLink is locked").font(.title2.bold())
            Button("Unlock") { lock.authenticate() }.buttonStyle(.borderedProminent).disabled(lock.busy)
            if !lock.message.isEmpty { Text(lock.message).font(.footnote).foregroundStyle(.secondary) }
        }.padding().multilineTextAlignment(.center)
    }
}
