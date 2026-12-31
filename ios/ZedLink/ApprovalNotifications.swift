import Foundation
import UserNotifications
import Combine
import CryptoKit
import UIKit

final class ZedLinkAPNsDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in ApprovalNotifications.shared.receivedRemoteToken(token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in ApprovalNotifications.shared.remoteRegistrationFailed(error.localizedDescription) }
    }
}

@MainActor final class ApprovalNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = ApprovalNotifications(defaults: .standard)
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
    }

    var handler: (([String: String], String) async -> Void)? {
        didSet { Task { await drainResponses() } }
    }
    private let responses = NotificationResponseQueue()
    private var drainingResponses = false
    private func drainResponses() async {
        guard !drainingResponses, handler != nil else { return }
        drainingResponses = true
        defer { drainingResponses = false }
        while let handler, let response = responses.claim() { await handler(response.data, response.action) }
    }
    private var currentIDs: Set<String> = []
    private var turnIDs: Set<String> = []
    private let turnReceipts = TurnNotificationReceipts()
    private var scope = ""
    @Published private(set) var status = "Checking permission…"
    @Published private(set) var lastError = ""
    @Published private(set) var permitted = false
    @Published private(set) var blocked = false
    @Published private(set) var nativePushStatus = "Connect to a gateway to check Apple Push."
    @Published private(set) var backgroundReady = false
    @Published private(set) var pushHistory: [PushObservation] = []

    struct PushObservation: Identifiable, Equatable {
        let id: String
        let gateway: String
        let date: Date
        let title: String
    }

    func observeTest(gateway: String, date: Date, title: String, receipt: String = UUID().uuidString) {
        guard !gateway.isEmpty else { return }
        let key = gateway.lowercased()
        let id = key + ":" + receipt
        guard !pushHistory.contains(where: { $0.id == id }) else { return }
        let entry = PushObservation(id: id, gateway: key, date: date, title: title)
        pushHistory = Array(([entry] + pushHistory).sorted { $0.date > $1.date }.prefix(40))
    }

    // Only an actual remote notification response can set this. Foreground
    // presentation and Notification Center scans are observations, not taps.
    private var pendingTap: (gateway: UUID, receipt: UUID, expires: Date)?

    func recordTestTap(_ data: [String: String], now: Date = Date()) {
        guard enabled, data["type"] == "push_test",
              let gateway = UUID(uuidString: data["gateway"] ?? ""),
              let receipt = UUID(uuidString: data["test_receipt"] ?? "") else { return }
        pendingTap = (gateway, receipt, now.addingTimeInterval(300))
    }

    func testTap(for gateway: String, now: Date = Date()) -> UUID? {
        guard enabled, let tap = pendingTap, tap.expires > now,
              UUID(uuidString: gateway) == tap.gateway else { return nil }
        return tap.receipt
    }

    func finishTestTap(_ receipt: UUID) {
        if pendingTap?.receipt == receipt { pendingTap = nil }
    }

    private func observeDeliveredTest(_ notification: UNNotification, foreground: Bool = false) {
        let request = notification.request
        guard request.trigger is UNPushNotificationTrigger,
              request.content.userInfo["type"] as? String == "push_test",
              let gateway = request.content.userInfo["gateway"] as? String else { return }
        observeTest(gateway: gateway, date: notification.date,
                    title: foreground ? "Received in foreground" : "Received on device",
                    receipt: request.identifier)
    }
    @Published private(set) var needsProvider = false
    @Published private(set) var presentationIssue = ""
    var summary: String {
        guard enabled, permitted else { return status }
        if needsProvider { return "Gateway needs Apple Push setup" }
        if !presentationIssue.isEmpty { return presentationIssue }
        if lastPushTest == "failed" || lastPushTest == "expired" { return "Background test failed" }
        return backgroundReady ? "Apple Push registered" : "In-app only · Set up background alerts"
    }
    @Published private(set) var lockScreenAllowed = false
    @Published private(set) var lastPushTest: String?
    private var registrationTimeout: Task<Void, Never>?
    private(set) var remoteToken: String?
    var onRemoteToken: (() -> Void)?
    var enabled: Bool { defaults.bool(forKey: "zedlink.approvalNotifications") }

    func requestRemoteRegistration() {
        guard enabled, permitted else { return }
        guard registrationTimeout == nil else { return }
        remoteToken = nil
        setNativePushStatus("Waiting for iPhone registration…")
        registrationTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            guard let self else { return }
            self.registrationTimeout = nil
            guard self.enabled, self.permitted, self.remoteToken == nil else { return }
            self.setNativePushStatus("No response from Apple yet. Check your internet connection and retry registration.")
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func receivedRemoteToken(_ token: String) {
        guard enabled, !token.isEmpty else { return }
        registrationTimeout?.cancel()
        registrationTimeout = nil
        remoteToken = token
        setNativePushStatus("Registering with gateway…")
        onRemoteToken?()
    }

    func remoteRegistrationFailed(_ message: String) {
        registrationTimeout?.cancel()
        registrationTimeout = nil
        guard enabled else { return }
        remoteToken = nil
        setNativePushStatus("iPhone push registration failed. Check the signed app’s Push Notifications capability. \(message)")
    }

    func setNativePushStatus(_ message: String, ready: Bool = false, needsProvider: Bool = false, test: String? = nil) {
        lastPushTest = test
        nativePushStatus = message
        backgroundReady = ready
        self.needsProvider = needsProvider
    }

    func receiveInbox(_ events: [AgentNotice], gateway: String, announce: Bool, remotePush: Bool,
                      silenced: Set<String>, unread: Int) {
        if enabled && permitted {
            UNUserNotificationCenter.current().setBadgeCount(unread) { _ in }
        }
        // An inbox refresh can win the race with APNs. Leave the receipt for willPresent.
        guard !remotePush else { return }
        for event in events.reversed() {
            guard turnReceipts.claimNotice(gateway: gateway, id: event.id),
                  announce, enabled, permitted, !silenced.contains(event.id) else { continue }
            let age = Date().timeIntervalSince(event.created)
            guard age >= -60 && age < 120 else { continue }
            let content = UNMutableNotificationContent()
            content.title = "ZedLink · \(event.kind.title)"
            content.body = "Open the session in ZedLink to review."
            content.sound = .default
            content.categoryIdentifier = "ZEDLINK_REVIEW"
            content.userInfo = event.routingData(gateway: gateway)
            configurePresentation(content, gateway: gateway, target: event.target, thread: event.thread)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: event.id, content: content, trigger: nil)) { error in
                guard let error else { return }
                Task { @MainActor in self.lastError = error.localizedDescription }
            }
        }
    }

    func refreshStatus() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        for notification in await center.deliveredNotifications() {
            observeDeliveredTest(notification)
        }
        permitted = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        blocked = settings.authorizationStatus == .denied
        lockScreenAllowed = permitted && settings.lockScreenSetting == .enabled
        if !permitted { backgroundReady = false }
        if settings.authorizationStatus == .provisional {
            presentationIssue = "iOS delivers these alerts quietly. Enable immediate alerts in notification settings."
        } else if permitted && settings.alertSetting != .enabled && settings.lockScreenSetting != .enabled {
            presentationIssue = "Banners and Lock Screen alerts are off. Enable them in iPhone Settings."
        } else if permitted && settings.lockScreenSetting != .enabled {
            presentationIssue = "Lock Screen alerts are off in iPhone Settings."
        } else {
            presentationIssue = ""
        }
        switch settings.authorizationStatus {
        case .denied: status = "Blocked in iPhone Settings"
        case .notDetermined: status = "Permission not requested"
        case .authorized, .provisional, .ephemeral:
            status = enabled ? "Permission granted" : "Permission granted · Alerts off"
        @unknown default: status = "Permission status unavailable"
        }
    }

    func enable() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        lastError = ""
        do {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .denied {
                throw GatewayFailure.native("Notifications are blocked. Open iPhone notification settings and allow alerts for ZedLink.")
            }
            let allowed = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            defaults.set(allowed, forKey: "zedlink.approvalNotifications")
            configure()
            await refreshStatus()
            return allowed
        } catch {
            lastError = error.localizedDescription
            await refreshStatus()
            throw error
        }
    }

    func sendTest() async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard enabled, settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral else {
            throw GatewayFailure.native("Enable local Agent alerts and allow notifications in iPhone Settings first.")
        }
        let content = UNMutableNotificationContent()
        content.title = "ZedLink"
        content.body = "Test notification. No Agent approval is requested."
        content.sound = .default
        content.threadIdentifier = "zedlink-tests"
        try await center.add(UNNotificationRequest(identifier: "zedlink-test", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)))
    }

    func sendAppleWatchTest() async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard enabled, settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral else {
            throw GatewayFailure.native("Enable local Agent alerts and allow notifications in iPhone Settings first.")
        }
        let content = UNMutableNotificationContent()
        content.title = "ZedLink · Apple Watch test"
        content.body = "Mirrored Agent alerts are ready. This test contains no conversation or approval details."
        content.sound = .default
        content.threadIdentifier = "zedlink-tests"
        try await center.add(UNNotificationRequest(identifier: "zedlink-watch-test", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 10, repeats: false)))
    }

    func disable() {
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
        defaults.set(false, forKey: "zedlink.approvalNotifications")
        registrationTimeout?.cancel()
        registrationTimeout = nil
        UIApplication.shared.unregisterForRemoteNotifications()
        remoteToken = nil
        setNativePushStatus("Removal pending gateway reconnect…")
        status = blocked ? "Blocked in iPhone Settings" : "Local Agent alerts disabled"
        pendingTap = nil
        responses.clear()
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let reminders = requests.map(\.identifier).filter { $0.hasPrefix("zedlink-reminder-") }
            center.removePendingNotificationRequests(withIdentifiers: reminders)
        }
        clear()
    }

    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let review = UNNotificationAction(identifier: "review", title: "Review request", options: [.foreground, .authenticationRequired])
        let deny = UNNotificationAction(identifier: "deny", title: "Deny once", options: [.foreground, .authenticationRequired, .destructive])
        let approve = UNNotificationAction(identifier: "approve", title: "Approve once", options: [.foreground, .authenticationRequired])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "ZEDLINK_REVIEW", actions: [review], intentIdentifiers: []),
            // Keep the default action harmless on watch gestures; approval is never first.
            UNNotificationCategory(identifier: "ZEDLINK_PERMISSION", actions: [review, deny, approve], intentIdentifiers: [])
        ])
    }

    func clear(removeTurnAlerts: Bool = true) {
        let ids = Array(currentIDs.union(removeTurnAlerts ? turnIDs : Set<String>())) + ["zedlink-test", "zedlink-watch-test"]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        currentIDs = []
        if removeTurnAlerts { turnIDs = [] }
        scope = ""
    }

    func notifyTurnEvents(gateway: String, target: String, instance: String, epoch: String,
                          thread: String, events: [[String: Any]]) {
        guard enabled, permitted else { return }
        let eventScope = [gateway, target, instance, epoch, thread].joined(separator: ":")
        if eventScope != scope { clear(removeTurnAlerts: false); scope = eventScope }
        let center = UNUserNotificationCenter.current()
        for event in events where event["kind"] as? String == "turn.stopped" {
            guard let sequence = event["sequence"] as? Int,
                  let reason = event["stop_reason"] as? String,
                  turnReceipts.claim(scope: eventScope, sequence: sequence, reason: reason) else { continue }
            let content = UNMutableNotificationContent()
            switch reason {
            case "completed":
                content.title = "ZedLink · Session completed"
                content.body = "The Zed Agent finished its turn. Open the session to review the result."
            case "cancelled":
                content.title = "ZedLink · Session stopped"
                content.body = "The Zed Agent turn was cancelled. Open the session to review its current state."
            default:
                content.title = "ZedLink · Session stopped"
                content.body = "The Agent reached its turn request limit. Open the session to review its current state."
            }
            content.sound = .default
            configurePresentation(content, gateway: gateway, target: target, thread: thread)
            content.categoryIdentifier = "ZEDLINK_REVIEW"
            content.userInfo = ["gateway": gateway, "target": target, "instance": instance, "epoch": epoch,
                "thread": thread, "type": "turn_status", "created": String(Date().timeIntervalSince1970)]
            let id = "zedlink:\(eventScope):turn:\(sequence)"
            turnIDs.insert(id)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                guard let error else { return }
                Task { @MainActor in self.lastError = error.localizedDescription; self.turnIDs.remove(id) }
            }
        }
    }

    func notifyInputs(gateway: String, target: String, instance: String, epoch: String,
                      thread: String, inputIDs: [String]) {
        guard enabled, permitted else { return }
        let inputScope = [gateway, target, instance, epoch, thread].joined(separator: ":")
        if inputScope != scope { clear(removeTurnAlerts: false); scope = inputScope }
        let center = UNUserNotificationCenter.current()
        for inputID in inputIDs where turnReceipts.claim(scope: inputScope, inputID: inputID) {
            let content = UNMutableNotificationContent()
            content.title = "ZedLink · Input needed"
            content.body = "The Zed Agent is waiting for your response. Open the session to review the request."
            content.sound = .default
            configurePresentation(content, gateway: gateway, target: target, thread: thread)
            content.categoryIdentifier = "ZEDLINK_REVIEW"
            content.userInfo = ["gateway": gateway, "target": target, "instance": instance, "epoch": epoch,
                "thread": thread, "type": "input_needed", "created": String(Date().timeIntervalSince1970)]
            let id = "zedlink:\(inputScope):input:\(inputID)"
            turnIDs.insert(id)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                guard let error else { return }
                Task { @MainActor in self.lastError = error.localizedDescription; self.turnIDs.remove(id) }
            }
        }
    }

    func update(gateway: String, target: String, instance: String, epoch: String, thread: String,
                approvals: [NativeApproval], allowActions: Bool, activity: NativeAgentActivity,
                turnID: Int?, agentError: NativeAgentError? = nil) {
        guard enabled else { clear(); return }
        let nextScope = [gateway, target, instance, epoch, thread].joined(separator: ":")
        if nextScope != scope { clear(removeTurnAlerts: false); scope = nextScope }
        let center = UNUserNotificationCenter.current()
        var nextIDs: Set<String> = []
        for approval in approvals {
            guard let turn = approval.turnID else { continue }
            let id = "zedlink:\(nextScope):\(approval.subagentID ?? ""):\(turn):\(approval.id)"
            nextIDs.insert(id)
            guard !currentIDs.contains(id) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "ZedLink · Approval needed"
            content.body = "A Zed Agent is waiting. Review the request before allowing it."
            content.sound = .default
            configurePresentation(content, gateway: gateway, target: target, thread: thread)
            var data = ["gateway": gateway, "target": target, "instance": instance, "epoch": epoch,
                        "thread": thread, "turn": String(turn), "approval": approval.id, "child": approval.subagentID ?? "", "created": String(Date().timeIntervalSince1970)]
            let allow = approval.decisions.first { $0.optionKind == "allow_once" && $0.choiceIndex == nil && $0.selectedPatternIndices.isEmpty && $0.action == nil }
            let deny = approval.decisions.first { $0.optionKind == "reject_once" && $0.choiceIndex == nil && $0.selectedPatternIndices.isEmpty && $0.action == nil }
            if allowActions, approval.authorizationKind == "permission_grant", !approval.detailsTruncated, let allow, let deny {
                content.categoryIdentifier = "ZEDLINK_PERMISSION"
                data["approve"] = allow.optionID; data["deny"] = deny.optionID
            } else { content.categoryIdentifier = "ZEDLINK_REVIEW" }
            content.userInfo = data
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                guard let error else { return }
                let message = error.localizedDescription
                Task { @MainActor in
                    self.lastError = message
                    self.currentIDs.remove(id)
                }
            }
        }
        if activity.isCompacting {
            let id = "zedlink:\(nextScope):compaction:\(turnID ?? 0)"
            nextIDs.insert(id)
            if !currentIDs.contains(id) {
                let content = UNMutableNotificationContent()
                content.title = "ZedLink · Compacting context"
                content.body = "Zed is summarizing earlier conversation history before continuing."
                content.sound = .default
                configurePresentation(content, gateway: gateway, target: target, thread: thread)
                content.categoryIdentifier = "ZEDLINK_REVIEW"
                content.userInfo = ["gateway": gateway, "target": target, "instance": instance, "epoch": epoch,
                    "thread": thread, "type": "compaction", "created": String(Date().timeIntervalSince1970)]
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                    guard let error else { return }
                    let message = error.localizedDescription
                    Task { @MainActor in self.lastError = message; self.currentIDs.remove(id) }
                }
            }
        }
        if let error = agentError, !error.retrying {
            let digest = SHA256.hash(data: Data([error.kind, error.title, error.message].joined(separator: "\n").utf8))
                .map { String(format: "%02x", $0) }.joined()
            let id = "zedlink:\(nextScope):error:\(digest)"
            nextIDs.insert(id)
            if !currentIDs.contains(id) {
                let content = UNMutableNotificationContent()
                switch error.kind {
                case "refusal":
                    content.title = "ZedLink · Request refused"
                    content.body = "The model refused this request. Open the session to review it."
                case "max_output_tokens":
                    content.title = "ZedLink · Output limit reached"
                    content.body = "The model stopped at its output limit. Open the session to review its response."
                case "prompt_too_large":
                    content.title = "ZedLink · Context limit reached"
                    content.body = "The request was too large for the model. Open the session to review it."
                case "authentication_required", "authentication_failed", "no_credentials":
                    content.title = "ZedLink · Model sign-in needed"
                    content.body = "Desktop Zed needs model credentials before this session can continue."
                case "permission_denied":
                    content.title = "ZedLink · Request denied"
                    content.body = "The model provider denied the request. Open the session to review it."
                default:
                    content.title = "ZedLink · Agent request failed"
                    content.body = "Open the session to review the error reported by desktop Zed."
                }
                content.sound = .default
                configurePresentation(content, gateway: gateway, target: target, thread: thread)
                content.categoryIdentifier = "ZEDLINK_REVIEW"
                content.userInfo = ["gateway": gateway, "target": target, "instance": instance, "epoch": epoch,
                    "thread": thread, "type": "agent_error", "created": String(Date().timeIntervalSince1970)]
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
                    guard let error else { return }
                    let message = error.localizedDescription
                    Task { @MainActor in self.lastError = message; self.currentIDs.remove(id) }
                }
            }
        }
        let removed = Array(currentIDs.subtracting(nextIDs))
        center.removePendingNotificationRequests(withIdentifiers: removed)
        center.removeDeliveredNotifications(withIdentifiers: removed)
        currentIDs = nextIDs
    }

    private func configurePresentation(_ content: UNMutableNotificationContent, gateway: String,
                                       target: String, thread: String) {
        // Apple decides whether an iPhone notification appears on the phone or its paired
        // watch. Group related Agent alerts without placing transcript or tool data in them.
        content.threadIdentifier = "zedlink:\(gateway):\(target):\(thread)"
        content.targetContentIdentifier = thread
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.content.userInfo["type"] as? String == "push_test" {
            Task { @MainActor in
                self.observeDeliveredTest(notification, foreground: true)
                completionHandler(self.enabled ? [.banner, .list, .sound] : [])
            }
            return
        }
        // Only one banner when the foreground inbox and APNs deliver the same event.
        let data = notification.request.content.userInfo
        if notification.request.trigger is UNPushNotificationTrigger,
           let gateway = data["gateway"] as? String, let event = data["event"] as? String {
            Task { @MainActor in
                let announce = self.enabled && self.turnReceipts.claimNotice(gateway: gateway, id: event)
                completionHandler(announce ? [.banner, .list, .sound] : [])
            }
        } else {
            completionHandler([.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                           withCompletionHandler completionHandler: @escaping () -> Void) {
        let data = response.notification.request.content.userInfo.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
        }
        let routing = data.filter { $0.key != "test_receipt" }
        Task { @MainActor in
            self.observeDeliveredTest(response.notification)
            if response.actionIdentifier != UNNotificationDismissActionIdentifier {
                if response.notification.request.trigger is UNPushNotificationTrigger {
                    self.recordTestTap(data)
                }
                let id = routing["event"].map { (routing["gateway"] ?? "") + ":" + $0 } ?? response.notification.request.identifier
                self.responses.enqueue(id: id, data: routing, action: self.enabled ? response.actionIdentifier : "review")
            }
            // Acknowledge OS delivery promptly; network readiness is handled by the app.
            completionHandler()
            await self.drainResponses()
        }
    }
}
