import ActivityKit
import Combine
import Foundation

/// One user-selected turn. Only the time following and generic phase reach the widget.
@MainActor final class LockScreenProgress: ObservableObject {
    static let shared = LockScreenProgress()
    typealias ProgressActivity = Activity<AgentActivityAttributes>

    @Published private(set) var following = false
    @Published private(set) var starting = false
    @Published private(set) var status = ""
    @Published var problem: String?
    private var current: ProgressActivity?
    private var scope: [String: String] = [:]
    private var turn: Int?
    private var client: GatewayClient?
    private var tokenTask: Task<Void, Never>?
    private var stateTask: Task<Void, Never>?
    private var lastUpdate = Date.distantPast
    private var lastPhase = ""

    static func phase(_ snapshot: ThreadSnapshot, activity: NativeAgentActivity, input: Bool) -> String {
        if !snapshot.isBusy { return snapshot.agentError == nil ? "finished" : "failed" }
        if !snapshot.pendingApprovals.isEmpty || activity.isWaitingForApproval { return "approval" }
        if input { return "input" }
        if activity.isCompacting { return "compacting" }
        return ["running_tool", "preparing_tool", "paused_tool"].contains(activity.phase) ? "tool" : "working"
    }

    private func content(_ phase: String, final: Bool = false) -> ActivityContent<AgentActivityAttributes.ContentState> {
        ActivityContent(state: .init(phase: phase), staleDate: final ? nil : Date().addingTimeInterval(180))
    }

    func start(client: GatewayClient, scope: [String: String], turn: Int, phase: String) async {
        guard !following, !starting else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true,
              ActivityAuthorizationInfo().areActivitiesEnabled else {
            problem = "Use a build with the ZedLink Activity extension and allow Live Activities in iPhone Settings."
            return
        }
        starting = true
        defer { starting = false }
        for old in ProgressActivity.activities { await old.end(nil, dismissalPolicy: .immediate) }
        guard !Task.isCancelled else { return }
        let remote = ApprovalNotifications.shared.backgroundReady && ApprovalNotifications.shared.enabled
        do {
            let activity = try ProgressActivity.request(attributes: .init(started: Date()),
                content: content(phase), pushType: remote ? .token : nil)
            self.scope = scope
            self.turn = turn
            self.client = client
            current = activity
            following = true
            lastPhase = phase
            lastUpdate = Date()
            status = remote ? "Connecting Lock Screen updates…" : "Foreground updates only · Set up Apple Push"
            stateTask = Task {
                for await state in activity.activityStateUpdates {
                    guard self.current?.id == activity.id, !Task.isCancelled else { return }
                    if state == .ended || state == .dismissed {
                        await self.stop()
                        return
                    }
                }
            }
            guard remote else {
                problem = "Your Lock Screen will show the last known status. Enable Apple Push in Notifications for background progress."
                return
            }
            tokenTask = Task {
                for await data in activity.pushTokenUpdates {
                    guard self.current?.id == activity.id, !Task.isCancelled else { return }
                    let token = data.map { String(format: "%02x", $0) }.joined()
                    do {
                        try await client.followActivity(token: token, scope: scope, turn: turn)
                        guard self.current?.id == activity.id else { return }
                        self.status = "Lock Screen updates registered"
                    } catch {
                        guard self.current?.id == activity.id else { return }
                        self.status = "Foreground updates only"
                        self.problem = "Background progress could not register. Check Apple Push and the gateway version."
                    }
                }
            }
        } catch {
            problem = "Could not start a Live Activity. Check iPhone Settings and app signing."
        }
    }

    func receive(profile: ConnectionProfile, target: String, snapshot: ThreadSnapshot, activity: NativeAgentActivity, input: Bool) {
        guard let current, client?.profile.gatewayID == profile.gatewayID, scope["target"] == target,
              scope["instance"] == snapshot.instanceID, scope["epoch"] == snapshot.epoch,
              scope["thread"] == snapshot.threadID else { return }
        let changed = snapshot.currentTurnID != nil && turn != snapshot.currentTurnID
        let phase = changed ? "stopped" : Self.phase(snapshot, activity: activity, input: input)
        if changed || !snapshot.isBusy {
            Task {
                guard current.id == self.current?.id else { return }
                await self.stop(final: phase)
            }
        } else if phase != lastPhase || Date().timeIntervalSince(lastUpdate) > 90 {
            lastPhase = phase
            lastUpdate = Date()
            let next = content(phase)
            Task { await current.update(next) }
        }
    }

    func stop(final: String? = nil) async {
        guard let current else { return }
        let remote = tokenTask == nil ? nil : client
        self.current = nil
        client = nil
        turn = nil
        scope = [:]
        tokenTask?.cancel()
        tokenTask = nil
        stateTask?.cancel()
        stateTask = nil
        status = ""
        starting = true
        following = false
        await current.end(final.map { content($0, final: true) },
                          dismissalPolicy: final == nil ? .immediate : .after(Date().addingTimeInterval(120)))
        if let remote { try? await Task { try await remote.stopActivity() }.value }
        starting = false
    }
}
