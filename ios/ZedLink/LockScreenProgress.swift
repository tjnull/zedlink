import ActivityKit
import Combine
import Foundation

/// Only anonymous slot numbers, start times and generic phases leave the app.
@MainActor final class LockScreenProgress: ObservableObject {
    static let shared = LockScreenProgress()
    typealias ProgressActivity = Activity<AgentActivityAttributes>

    struct Follow: Identifiable {
        let id: UUID
        let slot: Int
        let client: GatewayClient
        let scope: [String: String]
        let turn: Int
        let activity: ProgressActivity
        let subscription: UUID?
        let remote: Bool
        var phase: String
        var status: String
        var updated = Date()
        var tokenTask: Task<Void, Never>?
        var stateTask: Task<Void, Never>?
    }

    @Published private(set) var follows: [Follow] = []
    @Published private(set) var starting = false
    @Published var problem: String?
    private var generation = UUID()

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

    func matching(_ session: SessionManager) -> Follow? {
        guard let snapshot = session.snapshot, let target = session.targetID, let profile = session.profile else { return nil }
        return matching(profile, target, snapshot)
    }

    private func matching(_ profile: ConnectionProfile, _ target: String, _ snapshot: ThreadSnapshot) -> Follow? {
        follows.first {
            $0.client.profile.gatewayID == profile.gatewayID && $0.scope["target"] == target &&
            $0.scope["instance"] == snapshot.instanceID && $0.scope["epoch"] == snapshot.epoch &&
            $0.scope["thread"] == snapshot.threadID
        }
    }

    func start(client: GatewayClient, scope: [String: String], turn: Int, phase: String) async {
        guard !starting, !follows.contains(where: { $0.client.profile.gatewayID == client.profile.gatewayID && $0.scope == scope }) else { return }
        guard let slot = (1...4).first(where: { number in !follows.contains { $0.slot == number } }) else {
            problem = "Stop one of the four followed agents first."
            return
        }
        guard Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true,
              ActivityAuthorizationInfo().areActivitiesEnabled else {
            problem = "Allow Live Activities in iPhone Settings and use a build with the Activity extension."
            return
        }
        starting = true
        defer { starting = false }
        let current = generation
        let remote = ApprovalNotifications.shared.backgroundReady && ApprovalNotifications.shared.enabled
        let id = UUID()
        do {
            let multiple = remote ? try await client.supportsMultipleActivities() : false
            guard current == generation, !Task.isCancelled else { return }
            if remote && follows.contains(where: { $0.remote && $0.client.profile.gatewayID == client.profile.gatewayID && (!multiple || $0.subscription == nil) }) {
                problem = "Update the gateway for multiple Lock Screen agents."
                return
            }
            // After a relaunch the gateway can still have all four slots reserved.
            // Only clear this pairing when no active remote follow depends on it.
            if multiple && !follows.contains(where: { $0.remote && $0.client.profile.gatewayID == client.profile.gatewayID }) {
                try await client.stopActivity(subscription: nil)
                guard current == generation, !Task.isCancelled else { return }
            }
            // End only orphaned activities left by a previous app process.
            for old in ProgressActivity.activities where !follows.contains(where: { $0.activity.id == old.id }) {
                await old.end(nil, dismissalPolicy: .immediate)
            }
            guard current == generation, !Task.isCancelled else { return }
            let activity = try ProgressActivity.request(attributes: .init(started: Date(), slot: slot),
                content: content(phase), pushType: remote ? .token : nil)
            let subscription = multiple ? id : nil
            var follow = Follow(id: id, slot: slot, client: client, scope: scope, turn: turn,
                activity: activity, subscription: subscription, remote: remote, phase: phase,
                status: remote ? "Connecting…" : "Foreground only")
            follow.stateTask = Task {
                for await state in activity.activityStateUpdates {
                    guard !Task.isCancelled else { return }
                    if state == .ended || state == .dismissed {
                        await self.stop(id: id)
                        return
                    }
                }
            }
            if remote {
                follow.tokenTask = Task {
                    for await data in activity.pushTokenUpdates {
                        guard !Task.isCancelled else { return }
                        let token = data.map { String(format: "%02x", $0) }.joined()
                        do {
                            try await client.followActivity(token: token, scope: scope, turn: turn, subscription: subscription)
                            guard let index = self.follows.firstIndex(where: { $0.id == id }) else {
                                if subscription != nil { try? await client.stopActivity(subscription: subscription) }
                                return
                            }
                            self.follows[index].status = "Push registered"
                        } catch {
                            guard let index = self.follows.firstIndex(where: { $0.id == id }) else { return }
                            self.follows[index].status = "Foreground only"
                            self.problem = "Agent \(slot) could not register for background progress. Check Apple Push."
                        }
                    }
                }
            }
            follows.append(follow)
        } catch {
            problem = "Could not start tracking. Check the gateway and Live Activity settings."
        }
    }

    func receive(profile: ConnectionProfile, target: String, snapshot: ThreadSnapshot, activity: NativeAgentActivity, input: Bool) {
        guard let follow = matching(profile, target, snapshot) else { return }
        let changed = snapshot.currentTurnID != nil && follow.turn != snapshot.currentTurnID
        update(follow, phase: changed ? "stopped" : Self.phase(snapshot, activity: activity, input: input),
               ended: changed || !snapshot.isBusy)
    }

    func update(_ follow: Follow, phase: String, ended: Bool) {
        guard let index = follows.firstIndex(where: { $0.id == follow.id }) else { return }
        if ended {
            Task { await self.stop(id: follow.id, final: phase) }
        } else if phase != follows[index].phase || Date().timeIntervalSince(follows[index].updated) > 90 {
            follows[index].phase = phase
            follows[index].updated = Date()
            let next = content(phase)
            Task { await follow.activity.update(next) }
        }
    }

    // The selected thread also receives detailed native events. Keep other followed
    // turns current without transferring their transcripts when the phone is awake.
    func refreshFollowed() async {
        for follow in follows {
            guard !Task.isCancelled else { return }
            guard let list = try? await follow.client.rpc("thread.list"),
                  !Task.isCancelled, let instance = list["instance_id"] as? String,
                  let epoch = list["epoch"] as? String,
                  let rows = list["threads"] as? [[String: Any]] else { continue }
            guard instance == follow.scope["instance"], epoch == follow.scope["epoch"],
                  let row = rows.first(where: { $0["thread_id"] as? String == follow.scope["thread"] }) else {
                update(follow, phase: "unavailable", ended: true)
                continue
            }
            let state = Self.progress(row, turn: follow.turn)
            update(follow, phase: state.phase, ended: state.ended)
        }
    }

    static func progress(_ row: [String: Any], turn: Int) -> (phase: String, ended: Bool) {
        let current = row["current_turn_id"] as? Int
        if let current, current != turn { return ("stopped", true) }
        if row["status"] as? String == "Idle" { return (row["had_error"] as? Bool == true ? "failed" : "finished", true) }
        guard current == turn else { return ("unavailable", true) }
        if (row["approval_count"] as? Int ?? 0) > 0 { return ("approval", false) }
        if (row["input_count"] as? Int ?? 0) > 0 { return ("input", false) }
        switch (row["activity"] as? [String: Any])?["phase"] as? String {
        case "running_tool", "preparing_tool", "paused_tool": return ("tool", false)
        case "compacting": return ("compacting", false)
        default: return ("working", false)
        }
    }

    func stop(id: UUID, final: String? = nil) async {
        guard let index = follows.firstIndex(where: { $0.id == id }) else { return }
        let item = follows.remove(at: index)
        item.tokenTask?.cancel()
        item.stateTask?.cancel()
        await item.activity.end(final.map { content($0, final: true) },
            dismissalPolicy: final == nil ? .immediate : .after(Date().addingTimeInterval(120)))
        if item.remote { try? await Task { try await item.client.stopActivity(subscription: item.subscription) }.value }
    }

    func stop() async {
        generation = UUID()
        for item in follows { await stop(id: item.id) }
    }
}
