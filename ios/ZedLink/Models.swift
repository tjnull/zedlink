import Foundation

enum RouteKind: String, CaseIterable, Codable, Identifiable {
    case tailscale = "Tailscale"
    case netBird = "NetBird"
    case wireGuard = "WireGuard"
    case zeroTier = "ZeroTier"
    case twingate = "Twingate"
    case headscale = "Headscale"
    case sshRelay = "SSH relay"
    case sshLocal = "SSH local forward"
    case otherVPN = "Other VPN"
    case local = "Local HTTPS"
    case custom = "Custom HTTPS"

    var id: String { rawValue }

    var guidance: String {
        switch self {
        case .tailscale: "Connect your existing Tailscale app, then enter the workstation's verified HTTPS hostname."
        case .netBird: "Connect both devices in NetBird. Check peer DNS and allow the gateway TCP port in your access policy."
        case .wireGuard: "Activate your WireGuard tunnel. Check that AllowedIPs includes the workstation and DNS resolves the HTTPS hostname."
        case .zeroTier: "Join the same private ZeroTier network as the workstation. Confirm both devices are authorized and the gateway port is allowed."
        case .twingate: "Connect Twingate and use the resource hostname. Check that your account can access the gateway port through the Connector."
        case .headscale: "Connect your Tailscale client to the same Headscale server. Check private DNS and certificate trust."
        case .sshRelay: "Use the VPS HTTPS name. The VPS can read traffic. Check that the relay forwards WebSockets and verifies the gateway certificate."
        case .sshLocal: "Requires an external SSH forward reachable from this phone. The certificate name must resolve to loopback on this device."
        case .otherVPN: "Connect a VPN that routes to the workstation, then enter its HTTPS address."
        case .local: "Join the same trusted local network and use a certificate valid for the entered hostname."
        case .custom: "Use a trusted HTTPS proxy with WebSocket support. If Cloudflare Access requires sign-in, open ZedLink in Safari."
        }
    }
}

struct ConnectionProfile: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var route: RouteKind
    var endpoint: String
    var gatewayID: String
}

struct ZedTarget: Identifiable, Equatable {
    let id: String
    let label: String
    let available: Bool
    var instanceID: String? = nil
    var epoch: String? = nil
    var sessions: [NativeThread]? = nil
    var lastSync: Date?
    var stale = false

    var desktopName: String?
    var desktopOS: String?
    var remoteWorkspace = false

    var desktopDescription: String? {
        guard hasLiveIdentity, desktopName != nil || desktopOS != nil else { return nil }
        return [desktopName, desktopOS, remoteWorkspace ? "Remote project" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var hasLiveIdentity: Bool {
        available && !stale && instanceID?.isEmpty == false && epoch?.isEmpty == false
    }

    func displayName(in targets: [Self]) -> String {
        targets.contains { $0.label == label && $0.id != id } ? "\(label) · \(id.suffix(6))" : label
    }

    func matches(_ other: Self, thread: String) -> Bool {
        hasLiveIdentity && other.hasLiveIdentity && id == other.id &&
            instanceID == other.instanceID && epoch == other.epoch &&
            sessions?.contains { $0.id == thread } == true
    }

    func retainingSummary(from old: Self?) -> Self {
        guard available, sessions == nil, let old, old.id == id, old.sessions != nil,
              instanceID != nil, instanceID == old.instanceID, epoch == old.epoch else { return self }
        var copy = self
        copy.sessions = old.sessions
        copy.lastSync = old.lastSync
        copy.stale = true
        return copy
    }

    static func parse(_ row: [String: Any]) -> ZedTarget? {
        guard let id = row["target_id"] as? String, let label = row["label"] as? String else { return nil }
        var target = ZedTarget(id: id, label: label, available: row["available"] as? Bool == true)
        if target.available, let instance = row["instance_id"] as? String, let epoch = row["epoch"] as? String {
            target.instanceID = instance
            if let name = row["desktop_name"] as? String, !name.isEmpty, name.count <= 64,
               !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                target.desktopName = name
            }
            if let system = row["desktop_os"] as? String {
                target.desktopOS = ["linux": "Linux", "windows": "Windows", "macos": "macOS",
                                    "freebsd": "FreeBSD"][system]
            }
            target.remoteWorkspace = row["remote_workspace"] as? Bool == true
            target.epoch = epoch
            if let rows = row["threads"] as? [[String: Any]] {
                target.sessions = NativeThread.parse(rows)
                target.lastSync = Date()
            }
        }
        return target
    }
}

struct AgentOption: Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String
}

struct NativeAgentActivity: Equatable {
    let phase: String
    let label: String
    let detail: String?

    static let ready = NativeAgentActivity(phase: "idle", label: "Ready", detail: nil)

    init(phase: String, label: String, detail: String?) {
        self.phase = phase
        self.label = label
        self.detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? detail : nil
    }

    init(_ value: Any?, status: String, currentTurnID: Int?) {
        let row = value as? [String: Any]
        let fallbackWorking = currentTurnID != nil || status == "Generating"
        phase = row?["phase"] as? String ?? (fallbackWorking ? "responding" : "idle")
        label = row?["label"] as? String ?? (fallbackWorking ? "Agent is responding" : "Ready")
        let rawDetail = row?["detail"] as? String
        detail = rawDetail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? rawDetail : nil
    }

    var isWorking: Bool { phase != "idle" }
    var isCompacting: Bool { phase == "compacting" }
    var isWaitingForApproval: Bool { phase == "waiting_for_approval" }
    var displayText: String { detail.map { "\(label) · \($0)" } ?? label }
}

struct NativeThread: Identifiable, Equatable {
    let id: String
    let title: String
    let status: String
    let currentTurnID: Int?
    var agentName = "Zed Agent"
    var isExternalACP = false
    var retrying = false
    var failed = false
    var approvalCount: Int? = nil
    var inputCount: Int? = nil
    var activity = NativeAgentActivity.ready
    var lastSequence: Int? = nil
    var lastActivity: Date? = nil
    var runningObservedMS: Int? = nil
    var desktopSelected = false

    static func parse(_ rows: [[String: Any]]) -> [NativeThread] {
        return rows.compactMap { row -> NativeThread? in
            guard let id = row["thread_id"] as? String else { return nil }
            var thread = NativeThread(id: id, title: row["title"] as? String ?? "Untitled Agent thread",
                                status: row["status"] as? String ?? "Unknown",
                                currentTurnID: row["current_turn_id"] as? Int)
            thread.activity = NativeAgentActivity(row["activity"], status: thread.status, currentTurnID: thread.currentTurnID)
            let agent = row["agent"] as? [String: Any]
            thread.agentName = agent?["name"] as? String ?? "Zed Agent"
            thread.isExternalACP = agent?["kind"] as? String == "external_acp"
            thread.approvalCount = row["approval_count"] as? Int
            thread.inputCount = row["input_count"] as? Int
            thread.lastSequence = row["last_sequence"] as? Int
            thread.desktopSelected = row["desktop_selected"] as? Bool == true
            thread.runningObservedMS = row["running_observed_ms"] as? Int
            if let ms = row["last_activity_ms"] as? Double { thread.lastActivity = Date(timeIntervalSince1970: ms / 1000) }
            thread.retrying = row["retry_status"] is [String: Any] || row["retrying"] as? Bool == true
            thread.failed = row["had_error"] as? Bool == true || row["agent_error"] is [String: Any]
            return thread
        }
    }
}

struct NativeCommand: Identifiable, Equatable {
    let name: String
    let description: String
    let category: String
    let requiresArgument: Bool
    var inputHint: String? = nil
    var execution = "prompt"
    var confirmation: String? = nil
    var warning: String? = nil

    var id: String { name }
}

struct NativeApproval: Identifiable, Equatable {
    let id: String
    let turnID: Int?
    let toolName: String
    let display: String
    let rawInput: String?
    let detailsTruncated: Bool
    let canApproveOnce: Bool
    let canDenyOnce: Bool
    let subagentID: String?
    let authorizationKind: String
    let decisions: [NativeApprovalDecision]
    var viewIdentity: String { "\(subagentID ?? "root"):\(turnID ?? -1):\(id)" }
}

struct NativeApprovalDecision: Identifiable, Equatable {
    let optionID: String
    let label: String
    let optionKind: String
    let choiceIndex: Int?
    let selectedPatternIndices: [Int]
    let action: String?

    var id: String {
        "\(optionID):\(choiceIndex.map(String.init) ?? "flat"):\(selectedPatternIndices.map(String.init).joined(separator: ","))"
    }

    var isRejecting: Bool { optionKind.hasPrefix("reject") }
    var displayLabel: String {
        guard let action else { return label }
        return "\(action == "allow" ? "Allow" : "Deny") · \(label)"
    }
}

struct NativeElicitationField: Identifiable, Equatable {
    let id: String
    let title: String
    let type: String
    let required: Bool
    let choices: [String]
    var defaultValue: String? = nil
    var minimum: Double? = nil
    var maximum: Double? = nil
    var minLength: Int? = nil
    var maxLength: Int? = nil
}

struct NativeElicitation: Identifiable, Equatable {
    let id: String
    let message: String
    let url: String?
    let fields: [NativeElicitationField]
}

struct NativeEntryMeta: Equatable {
    let kind: String
    let callID: String?
    let elicitationID: String?

    var imageIDs: [String] = []
    var toolFailed = false
    var outputAvailable = false

    static func page(_ raw: Any?, count: Int) -> [NativeEntryMeta?] {
        guard let rows = raw as? [[String: Any]], rows.count == count else {
            return Array(repeating: nil, count: count)
        }
        return rows.map { row in
            NativeEntryMeta(kind: row["kind"] as? String ?? "other",
                            callID: row["call_id"] as? String,
                            elicitationID: row["elicitation_id"] as? String,
                            imageIDs: (row["image_ids"] as? [String] ?? []).filter { UInt64($0) != nil },
                            toolFailed: row["kind"] as? String == "tool" && row["status"] as? String == "failed",
                            outputAvailable: row["output_available"] as? Bool == true)
        }
    }
}

struct NativeQueueEntry: Identifiable, Equatable {
    let id: Int
    let queueEntryID: Int?
    let originalRequestID: String?
    let preview: String
    let steer: Bool

    func canRunNext(in queue: [Self]) -> Bool {
        guard let index = queue.firstIndex(of: self), index > 0 else { return false }
        return queue[...index].allSatisfy { !$0.steer && $0.originalRequestID != nil && $0.queueEntryID != nil }
            && queue.allSatisfy { $0.queueEntryID != nil }
    }

    init?(_ row: [String: Any]) {
        guard let index = row["index"] as? Int, index >= 0 else { return nil }
        queueEntryID = (row["queue_entry_id"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        id = queueEntryID ?? index
        originalRequestID = (row["original_request_id"] as? String).flatMap {
            !$0.isEmpty && $0.utf8.count <= 80 ? $0 : nil
        }
        let text = (row["preview"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        preview = text.isEmpty ? "Attachment" : text
        steer = row["steer"] as? Bool ?? false
    }
}

struct DesktopWorkspace: Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String

    var environment: String {
        switch kind {
        case "ssh": "SSH"
        case "ssh-container": "Container · SSH"
        case "ssh-vm": "Virtual machine · SSH"
        case "ssh-wsl": "WSL · SSH"
        case "container": "Dev Container"
        case "local": "Local"
        default: "Desktop"
        }
    }

    static func projects(_ response: [String: Any]) -> [DesktopWorkspace] {
        guard response["read_only"] as? Bool == false,
              let rows = response["desktop_projects"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["id"] as? String, UUID(uuidString: id) != nil,
                  let name = row["name"] as? String, let kind = row["kind"] as? String else { return nil }
            return DesktopWorkspace(id: id, name: name, kind: kind)
        }
    }
}

struct NativeEditReview: Equatable {
    var undoToken: String? = nil
    let threadID: String
    let instanceID: String
    let epoch: String
    let sequence: Int

    func matches(_ snapshot: ThreadSnapshot?) -> Bool {
        guard let snapshot else { return false }
        return snapshot.threadID == threadID && snapshot.instanceID == instanceID &&
            snapshot.epoch == epoch && snapshot.lastSequence == sequence
    }

    let changedFiles: Int
    let linesAdded: Int
    let linesRemoved: Int
}

struct ModelSelector: Identifiable, Equatable {
    enum Category: String { case model, effort = "thought_level" }
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String
        var group: String?
        var detail: String?

        func matches(_ query: String) -> Bool {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || [name, group, detail, id].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(text) }
        }
    }

    let id: String
    let category: Category
    let name: String
    let current: String?
    let choices: [Choice]
    let editable: Bool
    let revision: String?
    var selectedName: String? { choices.first { $0.id == current }?.name ?? current }

    static func parse(_ row: [String: Any], revision: String?) -> Self? {
        guard let id = row["id"] as? String, !id.isEmpty,
              let category = Category(rawValue: row["category"] as? String ?? ""),
              let name = row["name"] as? String, let entries = row["choices"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        var choices: [Choice] = []
        for entry in entries {
            guard let key = entry["id"] as? String, !key.isEmpty, seen.insert(key).inserted,
                  let label = entry["name"] as? String else { return nil }
            choices.append(Choice(id: key, name: label, group: entry["group"] as? String,
                                  detail: entry["description"] as? String))
        }
        return Self(id: id, category: category, name: name, current: row["current"] as? String,
                    choices: choices, editable: row["editable"] as? Bool == true && !choices.isEmpty && revision?.isEmpty == false,
                    revision: revision)
    }
}

struct NativeAgentProfile: Identifiable, Equatable { let id: String; let name: String }

struct NativeThreadSettings: Equatable {
    let external: Bool
    let selectors: [ModelSelector]
    var modelName: String? { selectors.first { $0.category == .model }?.selectedName }
    var effortName: String? {
        guard thinkingEnabled != false else { return nil }
        return selectors.first { $0.category == .effort }?.selectedName
    }
    let usedTokens: Int?
    let maxTokens: Int?
    let inputTokens: Int?
    let outputTokens: Int?
    let remainingTokens: Int?
    var profileID: String? = nil
    var profiles: [NativeAgentProfile] = []
    var thinkingEnabled: Bool? = nil
    var thinkingSupported = false
    var thinkingCanDisable = false
}

extension NativeThreadSettings {
    static func parse(_ result: [String: Any]) -> Self {
        let external = result["configuration_owner"] as? String == "external_agent"
        let revision = result["selector_revision"] as? String
        let rows = result["selectors"] as? [[String: Any]] ?? []
        var selectors = rows.compactMap { ModelSelector.parse($0, revision: revision) }
        if !external {
            let selected = result["model"] as? [String: Any]
            let models = (result["models"] as? [[String: Any]] ?? []).compactMap { row -> ModelSelector.Choice? in
                guard let id = row["id"] as? String, let provider = row["provider_id"] as? String else { return nil }
                return ModelSelector.Choice(id: "\(provider)\n\(id)", name: row["name"] as? String ?? id, group: provider)
            }
            let current = (selected?["id"] as? String).map { "\(selected?["provider_id"] as? String ?? "")\n\($0)" }
            selectors.insert(ModelSelector(id: "native-model", category: .model, name: "Model", current: current,
                                           choices: models, editable: !models.isEmpty, revision: nil), at: 0)
        }
        let usage = result["context_usage"] as? [String: Any]
        let profiles = (result["profiles"] as? [[String: Any]] ?? []).compactMap { row -> NativeAgentProfile? in
            guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
            return NativeAgentProfile(id: id, name: name)
        }
        return Self(external: external, selectors: selectors, usedTokens: usage?["used_tokens"] as? Int,
                    maxTokens: usage?["max_tokens"] as? Int, inputTokens: usage?["input_tokens"] as? Int,
                    outputTokens: usage?["output_tokens"] as? Int, remainingTokens: usage?["remaining_tokens"] as? Int,
                    profileID: result["profile_id"] as? String, profiles: profiles,
                    thinkingEnabled: result["thinking_enabled"] as? Bool,
                    thinkingSupported: result["thinking_supported"] as? Bool ?? false,
                    thinkingCanDisable: result["thinking_can_disable"] as? Bool ?? false)
    }
}

struct NativeRewindPoint: Identifiable, Equatable {
    let id: String
    let entryIndex: Int
    let entriesRemoved: Int
}

struct NativeSubagent: Identifiable, Equatable {
    let id: String
    let title: String
    let status: String
    let currentTurnID: Int?
    let entries: [String]
    var entryStartIndex = 0
    var totalEntries = 0
    var entriesTruncated = false
    var isActive: Bool { currentTurnID != nil || ["pending", "running", "inprogress", "in progress", "waiting", "generating"].contains(status.lowercased()) }
}
struct NativeProjectFile: Identifiable, Equatable { let id: String; let kind: String; let size: Int? }
struct NativeChange: Identifiable, Equatable { let id: String; let status: String; let staging: String }
struct NativeTerminal: Identifiable, Equatable {
    let id: String
    let title: String
    let workingDirectory: String?
    let taskLabel: String?
    let taskState: String?
}
struct NativeTerminalRun: Equatable {
    let text: String
    let foreground: String
    let background: String
    let bold: Bool
    let italic: Bool
    let underline: Bool
    let dim: Bool
}
struct NativeTerminalSnapshot: Equatable {
    let terminal: NativeTerminal
    let content: String
    let truncated: Bool
    var styledRuns: [NativeTerminalRun] = []
}
struct NativeConfiguredTask: Identifiable, Equatable {
    let id: String
    let label: String
    let source: String
}
struct NativeDebugScenario: Identifiable, Equatable {
    let id: String
    let label: String
    let adapter: String
    let source: String
}
struct NativeDebuggerThread: Identifiable, Equatable {
    let id: Int
    let name: String
    let status: String
}
struct NativeDebuggerSession: Identifiable, Equatable {
    let id: String
    let label: String
    let adapter: String
    let terminated: Bool
    let canRestart: Bool
    let canStepBack: Bool
    let threads: [NativeDebuggerThread]
}

/// Authoritative native failure, separate from gateway connectivity and send delivery.
struct NativeAgentError: Equatable {
    let kind: String
    let title: String
    let message: String
    let retrying: Bool

    init?(snapshot: [String: Any]) {
        if let error = snapshot["agent_error"] as? [String: Any],
           let title = error["title"] as? String, let message = error["message"] as? String {
            kind = error["kind"] as? String ?? "agent_error"
            self.title = title; self.message = message
            retrying = error["retrying"] as? Bool ?? false
        } else if snapshot["had_error"] as? Bool == true {
            kind = "agent_error"; title = "Agent request failed"
            message = "The last native Zed Agent turn failed. Open desktop Zed for additional details."
            retrying = false
        } else { return nil }
    }
}

struct ThreadSnapshot: Equatable {
    let threadID: String
    let title: String
    let status: String
    let currentTurnID: Int?
    let instanceID: String
    let epoch: String
    let lastSequence: Int
    let entries: [String]
    let entryStartIndex: Int
    let totalEntries: Int
    let hasOlderEntries: Bool
    let activityEntries: [String]
    let truncated: Bool
    let activityTruncated: Bool
    let pendingApprovals: [NativeApproval]
    let rewindPoints: [NativeRewindPoint]
    let subagents: [NativeSubagent]
    var agentError: NativeAgentError? = nil
    var entryMeta: [NativeEntryMeta?] = []

    var isBusy: Bool { status == "Generating" || currentTurnID != nil }
}

struct PendingSend: Codable {
    var localConfirmed: Bool? = nil
    let id: String
    let instanceID: String
    let epoch: String
    let threadID: String
    // A draft remains in memory only. A relaunched app reconciles by ID without resending.
    var text: String?
    var contextPaths: [String] = []
    var attachments: [PromptAttachment] = []

    func confirmedImmediateDelivery(_ result: [String: Any]) -> Bool {
        guard !id.isEmpty, let nativeID = result["native_request_id"] as? String,
              nativeID.hasSuffix(":" + id), let outcome = result["outcome"] as? String else { return false }
        if outcome == "queued" { return (result["queue_entry_id"] as? Int ?? -1) >= 0 }
        return ["removed", "local_completed", "desktop_review_required"].contains(outcome)
    }

    func confirmedDelivery(_ status: [String: Any]) -> String? {
        guard status["known"] as? Bool == true, status["thread_id"] as? String == threadID,
              let nativeID = status["native_request_id"] as? String, nativeID.hasSuffix(":" + id),
              let outcome = status["outcome"] as? String else { return nil }
        switch outcome {
        case "removed": return "Removed from the desktop queue."
        case "local_completed": return "Desktop action completed."
        case "desktop_review_required": return "Complete the feedback form in desktop Zed."
        case "queued" where (status["queue_entry_id"] as? Int ?? -1) >= 0:
            return "Desktop Zed recorded this follow-up."
        default:
            if status["submission_completed"] as? Bool == true { return "Desktop Zed finished this request." }
            if status["desktop_turn_active"] as? Bool == true { return "Desktop Zed dispatched this turn." }
            return status["submission_accepted"] as? Bool == true ? "Desktop Zed accepted your message." : nil
        }
    }

    static let maximumPromptBytes = 3000
    static func promptBytes(_ text: String) -> Int {
        text.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
    }

    func attachmentIssue(imageOnly: Bool, supportsImages: Bool?) -> String? {
        guard !attachments.isEmpty || !contextPaths.isEmpty else { return nil }
        if !attachments.isEmpty && supportsImages == false {
            return "Choose a model that supports images or remove the photos."
        }
        let prompt = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty && (!imageOnly || !contextPaths.isEmpty || attachments.isEmpty) {
            return "Add a message to send these attachments with this version of Zed."
        }
        if prompt.utf8.count > Self.maximumPromptBytes { return "Shorten your message to 3,000 UTF-8 bytes or less." }
        // Leave room in the 2 MiB RPC for identifiers, the device prefix and framing.
        guard let encoded = try? JSONSerialization.data(withJSONObject: submissionParams, options: .withoutEscapingSlashes),
              encoded.count <= 2 * 1024 * 1024 - 4096 else {
            return "These attachments are too large together. Remove a photo and send it separately."
        }
        return nil
    }

    var submissionParams: [String: Any] {
        var params: [String: Any] = ["instance_id": instanceID, "epoch": epoch, "thread_id": threadID, "text": text ?? ""]
        if localConfirmed == true { params["local_confirmed"] = true }
        if !contextPaths.isEmpty { params["context_paths"] = contextPaths }
        if !attachments.isEmpty { params["uploads"] = attachments.map(\.payload) }
        return params
    }

    enum CodingKeys: String, CodingKey { case id, instanceID, epoch, threadID }
}

enum LinkState: Equatable {
    case offline
    case connecting
    case live
    case reconnecting
    case stale

    var label: String {
        switch self {
        case .offline: "Offline"
        case .connecting: "Connecting"
        case .live: "Live"
        case .reconnecting: "Reconnecting"
        case .stale: "Stale"
        }
    }

    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .connecting: "arrow.triangle.2.circlepath"
        case .live: "circle.fill"
        case .reconnecting: "arrow.clockwise"
        case .stale: "exclamationmark.triangle"
        }
    }
}

struct PromptAttachment: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let mimeType: String
    let data: Data
    var payload: [String: Any] { ["name": name, "mime_type": mimeType, "data": data.base64EncodedString()] }
}

struct ProjectSearchMatch: Identifiable {
    let path: String
    let line: Int
    let column: Int
    let preview: String
    var id: String { "\(path):\(line):\(column)" }
}

enum WorkspacePage: String { case files, changes, terminal, debug, activity }
