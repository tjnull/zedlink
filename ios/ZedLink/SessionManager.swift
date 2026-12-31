import Foundation
import Combine
import Network

@MainActor final class SessionManager: ObservableObject {
    let agentPlan = AgentPlan()
    @Published private(set) var profile: ConnectionProfile?
    @Published private(set) var readOnly = false
    @Published private(set) var desktopProjects: [DesktopWorkspace] = []
    @Published private(set) var desktopMessage = ""
    @Published private(set) var targets: [ZedTarget] = []
    @Published private(set) var targetID: String?
    var desktopDescription: String? {
        guard state == .live else { return nil }
        return targets.first { $0.id == targetID && $0.instanceID == instanceID && $0.epoch == epoch }?.desktopDescription
    }
    @Published private(set) var state: LinkState = .offline
    @Published private(set) var threads: [NativeThread] = []
    @Published private(set) var snapshot: ThreadSnapshot?
    @Published private(set) var lastSnapshotAt: Date?
    @Published private(set) var cachedConversations: [CachedConversation] = []
    @Published private(set) var instanceID: String?
    @Published private(set) var epoch: String?
    @Published private(set) var capabilities: Set<String> = []
    @Published private(set) var commands: [NativeCommand] = []
    @Published private(set) var createAgents: [AgentOption] = []
    @Published private(set) var elicitations: [NativeElicitation] = []
    @Published private(set) var queuedMessages: [NativeQueueEntry] = []
    private var queueRead = UUID()
    private var queueChange: UUID?
    // Gateway previews are truncated. Only restore exact text sent by this device in this connection.
    private var queuedDrafts: [PendingSend] = []

    func editableMessage(_ entry: NativeQueueEntry) -> String? {
        guard !readOnly, state == .live, capabilities.contains("thread.queue.remove"),
              !entry.steer, entry.queueEntryID != nil, let original = entry.originalRequestID,
              queuedMessages.contains(entry), pending == nil, !sending, draft.isEmpty,
              !unreadableDraft, attachments.isEmpty, contextPaths.isEmpty else { return nil }
        return queuedDrafts.first {
            $0.id == original && $0.instanceID == instanceID && $0.epoch == epoch && $0.threadID == selectedThreadID
        }?.text
    }

    private func rememberQueued(_ sent: PendingSend) {
        guard sent.attachments.isEmpty, sent.contextPaths.isEmpty, let text = sent.text,
              !text.isEmpty, text.utf8.count <= 65536 else { return }
        queuedDrafts = Array(([sent] + queuedDrafts.filter { $0.id != sent.id }).prefix(16))
    }
    @Published private(set) var changingQueue = false
    @Published private(set) var editReview: NativeEditReview?
    @Published private(set) var threadSettings: NativeThreadSettings?
    @Published private(set) var projectFiles: [NativeProjectFile] = []
    @Published private(set) var changes: [NativeChange] = []
    @Published private(set) var changesRevision: String?
    @Published private(set) var changesBranch = ""
    @Published private(set) var previewRevision: String?
    @Published private(set) var terminals: [NativeTerminal] = []
    @Published private(set) var terminalSnapshot: NativeTerminalSnapshot?
    @Published private(set) var creatingTerminal = false
    @Published private(set) var configuredTasks: [NativeConfiguredTask] = []
    @Published private(set) var debuggerCatalog: [NativeDebugScenario] = []
    @Published private(set) var debuggerUpdatedAt: Date?
    @Published private(set) var debuggerSessions: [NativeDebuggerSession] = []
    @Published private(set) var projectFolderEntries: [NativeProjectFile]?
    @Published private(set) var projectFolderTruncated = false
    private var directoryRequest = UUID()
    @Published private(set) var projectFilesTruncated = false
    @Published private(set) var previewReadable = false
    @Published private(set) var previewLoading = false
    @Published private(set) var previewTruncated = false
    private var previewRequest = UUID()
    @Published private(set) var previewTitle = ""
    @Published private(set) var previewContent = ""
    @Published var contextPaths: Set<String> = []
    @Published var attachments: [PromptAttachment] = []
    // Only in memory. A reused thread ID in another project or epoch cannot inherit a photo.
    private struct DraftFiles {
        var images: [PromptAttachment]
        var paths: Set<String>
    }
    private struct DraftScope: Hashable {
        let profile: UUID
        let target: String
        let instance: String
        let epoch: String
        let thread: String
    }
    private var storedFiles: [DraftScope: DraftFiles] = [:]

    private func fileScope(_ thread: String, in workspace: ZedTarget? = nil) -> DraftScope? {
        guard let profile else { return nil }
        if let workspace {
            guard let instance = workspace.instanceID, let epoch = workspace.epoch else { return nil }
            return DraftScope(profile: profile.id, target: workspace.id, instance: instance, epoch: epoch, thread: thread)
        }
        guard let targetID, let instanceID, let epoch else { return nil }
        return DraftScope(profile: profile.id, target: targetID, instance: instanceID, epoch: epoch, thread: thread)
    }

    func hasDraftFiles(_ thread: String, in workspace: ZedTarget? = nil) -> Bool {
        guard let scope = fileScope(thread, in: workspace) else { return false }
        if scope == fileScope(thread), selectedThreadID == thread {
            return !attachments.isEmpty || !contextPaths.isEmpty
        }
        return storedFiles[scope] != nil
    }

    private func saveDraftFiles() {
        guard let id = selectedThreadID, let scope = fileScope(id),
              !attachments.isEmpty || !contextPaths.isEmpty else { return }
        storedFiles[scope] = DraftFiles(images: attachments, paths: contextPaths)
    }

    private func restoreDraftFiles() {
        guard let id = selectedThreadID, let scope = fileScope(id),
              let files = storedFiles.removeValue(forKey: scope) else { return }
        attachments = files.images
        contextPaths = files.paths
    }

    private func discardRetiredDraftFiles() {
        guard let targetID, let instanceID, let epoch else { return }
        storedFiles = storedFiles.filter { scope, _ in
            scope.target != targetID || (scope.instance == instanceID && scope.epoch == epoch)
        }
    }

    @Published private(set) var supportsImages: Bool?
    @Published private(set) var liveActivity = NativeAgentActivity.ready
    @Published private(set) var diffContent = ""
    @Published private(set) var diffLoading = false
    @Published private(set) var diffTruncated = false
    @Published private(set) var workspaceLoading = false
    @Published private(set) var resolvingApprovals: Set<String> = []
    @Published private(set) var resolvingElicitations: Set<String> = []
    @Published var showConnections = false
    @Published private(set) var demoPreview = false
    private var summaryCache: [String: (Date, NativeThread)] = [:]
    func isRespondingToElicitation(_ id: String) -> Bool { resolvingElicitations.contains((operationScope + [id]).joined(separator: "\n")) }
    private var diffRequest = UUID()
    private var workspaceRequest = UUID()
    private var searchRequest = UUID()
    var operationScope: [String] { [generation.uuidString, profile?.id.uuidString ?? "", targetID ?? "", instanceID ?? "", epoch ?? "", selectedThreadID ?? ""] }
    func watchSnapshot() async -> WatchReport {
        let scope = operationScope
        guard let client, state == .live, !demoPreview,
              let result = try? await client.rpc("thread.list"),
              !Task.isCancelled, scope == operationScope, state == .live,
              result["instance_id"] as? String == instanceID, result["epoch"] as? String == epoch,
              let rows = result["threads"] as? [[String: Any]] else { return .unavailable }
        let phases = NativeThread.parse(rows).map { SessionActivity($0) }
        let agents = LockScreenProgress.shared.follows.filter {
            $0.client.profile.gatewayID == client.profile.gatewayID && $0.scope["target"] == targetID &&
                $0.scope["instance"] == instanceID && $0.scope["epoch"] == epoch
        }.map { item in
            WatchReport.Agent(id: item.slot, phase: AgentActivityAttributes.ContentState(phase: item.phase).title,
                              updated: item.updated)
        }
        return WatchReport(sampled: Date(), connected: true, running: phases.filter(\.running).count,
                           attention: phases.filter(\.attention).count, agents: agents)
    }

    func followOnLockScreen() async {
        guard !demoPreview, state == .live, let client, let targetID, let snapshot,
              snapshot.threadID == selectedThreadID, let turn = snapshot.currentTurnID else { return }
        let scope = ["target": targetID, "instance": snapshot.instanceID, "epoch": snapshot.epoch, "thread": snapshot.threadID]
        await LockScreenProgress.shared.start(client: client, scope: scope, turn: turn,
            phase: LockScreenProgress.phase(snapshot, activity: liveActivity, input: !elicitations.isEmpty))
    }

    func clearIssue() { issue = ""; notificationNeedsWorkspace = false }
    func reportIssue(_ message: String) { issue = message }
    @Published var attachmentError: String?
    var needsCaption: Bool {
        (!attachments.isEmpty || !contextPaths.isEmpty) &&
            (!capabilities.contains("thread.attachments.image_only") || !contextPaths.isEmpty)
    }

    func attachImage(_ data: Data, replacing id: UUID?, scope: [String]) -> String? {
        guard operationScope == scope, state == .live, !readOnly, selectedThreadID != nil else {
            return "The conversation changed. Reopen it and choose the image again."
        }
        guard capabilities.contains("thread.attachments"), supportsImages != false else {
            return "Image uploads are unavailable for this session. Check Agent settings."
        }
        guard !data.isEmpty, data.count <= 1024 * 1024 else { return "Choose a smaller photo." }
        let inactiveBytes = storedFiles.values.reduce(0) { total, files in
            total + files.images.reduce(0) { $0 + $1.data.count }
        }
        let currentBytes = attachments.filter { $0.id != id }.reduce(0) { $0 + $1.data.count }
        guard inactiveBytes + currentBytes + data.count <= 16 * 1024 * 1024 else {
            return "Finish another photo draft or remove an image first."
        }
        if let id {
            guard let index = attachments.firstIndex(where: { $0.id == id }) else {
                return "This attachment is no longer in the draft."
            }
            attachments[index] = PromptAttachment(name: attachments[index].name, mimeType: "image/jpeg", data: data)
        } else {
            guard attachments.count + contextPaths.count < 8 else { return "Remove an attachment first. The limit is eight." }
            attachments.append(PromptAttachment(name: "image-\(UUID().uuidString).jpg", mimeType: "image/jpeg", data: data))
        }
        attachmentError = nil
        return nil
    }
    @Published private(set) var creatingThread = false
    @Published private(set) var selectedThreadID: String? {
        willSet {
            if newValue != selectedThreadID {
                saveDraftFiles()
                benchmarkRun = nil
                benchmarkIssue = ""
            }
        }
        didSet {
            guard oldValue != selectedThreadID else { return }
            inputResolutions.removeAll()
            if selectedThreadID != nil, !sending, !demoPreview, let profile, targetID != nil {
                restorePending(for: profile)
            }
            attachments = []
            contextPaths = []
            restoreDraftFiles()
            restoringDraft = true
            defer { restoringDraft = false }
            draftSaveIssue = nil
            unreadableDraft = false
            guard !demoPreview, let profile, let id = selectedThreadID else { draft = ""; return }
            let name = draftKey(profileID: profile.id, targetID: targetID, threadID: id)
            do { draft = try LocalVault.shared.draft(name) }
            catch {
                unreadableDraft = true
                draft = ""
                draftSaveIssue = "Saved draft unavailable. Reopen this session after unlocking. New edits won't be saved."
            }
        }
    }
    @Published var notificationThreadID: String?
    @Published private(set) var noticeInbox: [AgentNotice] = []
    @Published private(set) var noticeInboxIssue = ""
    @Published private(set) var overviewIssue = ""
    @Published private(set) var readNotices = Set<String>()
    @Published private(set) var supportsSnooze = false
    @Published private(set) var alertPreferences: AlertPreferences?
    @Published private(set) var updatingAlerts = false
    @Published private(set) var pushFailures = 0
    var unreadNotices: [AgentNotice] { noticeInbox.filter { !readNotices.contains($0.id) } }
    private var noticeInboxSupported: Bool?
    private var noticeInboxRequest: UUID?
    private var inboxLoadedGateway: String?
    @Published private(set) var delivery = ""
    @Published private(set) var issue = ""
    @Published private(set) var controlsIssue = ""
    @Published private(set) var notificationNeedsWorkspace = false
    @Published private(set) var benchmarkRun: BenchmarkRun?
    @Published private(set) var hardwareSample: HardwareSample?
    @Published private(set) var hardwareStatus = "Checking desktop counters…"

    func sampleHardware() async {
        guard !demoPreview, state == .live, let client else { return }
        let scope = operationScope
        while !Task.isCancelled, scope == operationScope, foregroundActive, state == .live {
            let runID = benchmarkRun?.id
            let previous = hardwareSample?.timestamp
            do {
                let result = try await client.rpc("machine.metrics")
                guard !Task.isCancelled, scope == operationScope else { return }
                guard let sample = HardwareSample.parse(result) else {
                    hardwareSample = nil
                    hardwareStatus = "Counters are off or unavailable. Enable benchmark metrics with configure-host on the gateway."
                    return
                }
                hardwareSample = sample
                if let runID, benchmarkRun?.id == runID, sample.timestamp != previous {
                    benchmarkRun?.hardware.ingest(sample)
                }
            } catch {
                guard !Task.isCancelled, scope == operationScope else { return }
                hardwareSample = nil
                hardwareStatus = "Unable to read counters. Check gateway version, access and connection."
                return
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
    @Published private(set) var benchmarkResults: [BenchmarkSample] = []
    @Published private(set) var benchmarkIssue = ""
    private var preparingBenchmark = false
    @Published private(set) var pending: PendingSend?
    @Published private(set) var otherReceipts: [PendingSend] = []
    // Only retain the retry payload while still paired on this connection.
    private var pausedSends: [String: PendingSend] = [:]
    @Published private(set) var sending = false
    private var statusCheck: UUID?
    // A new pairing creates a different device namespace for the same request ID.
    private var retryCredential: String?
    private var retryableRequestID: String?
    var canRetryPending: Bool {
        guard let pending, retryableRequestID == pending.id else { return false }
        return canSubmitPending
    }

    private var canSubmitPending: Bool {
        guard let pending, let retryCredential, retryCredential == client?.token else { return false }
        return !sending && !readOnly && state == .live && capabilities.contains("thread.send") &&
            pending.text != nil && pending.threadID == selectedThreadID && snapshot?.threadID == pending.threadID &&
            snapshot?.instanceID == instanceID && snapshot?.epoch == epoch &&
            pending.instanceID == instanceID && pending.epoch == epoch
    }
    private var restoringDraft = false
    private var unreadableDraft = false
    @Published private(set) var draftSaveIssue: String?
    @Published var draft = "" {
        didSet {
            guard !restoringDraft, !unreadableDraft, !demoPreview, let profile, let selectedThreadID else { return }
            let key = draftKey(profileID: profile.id, targetID: targetID, threadID: selectedThreadID)
            do {
                try LocalVault.shared.saveDraft(draft, name: key)
                if draftSaveIssue != nil { draftSaveIssue = nil }
            } catch { draftSaveIssue = "Couldn’t save this draft. Keep this session open." }
        }
    }

    private var client: GatewayClient?
    private var pushSync: UUID?
    private var lastTokenRecovery = Date.distantPast
    private var pushSyncRequested = false
    private var pushRetry: Task<Void, Never>?
    func renderMermaid(_ source: String) async -> Data? {
        guard state == .live, let client, source.utf8.count <= 8 * 1024 else { return nil }
        let scope = operationScope
        guard let result = try? await client.rpc("diagram.render", params: ["source": source]),
              scope == operationScope,
              result["mime_type"] as? String == "image/png",
              let encoded = result["png_base64"] as? String,
              encoded.count <= 960_000,
              let data = Data(base64Encoded: encoded), data.count <= 700 * 1024,
              data.count >= 24 else { return nil }
        let header = Array(data.prefix(24))
        guard header.prefix(8).elementsEqual([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) else { return nil }
        let width = (UInt32(header[16]) << 24) | (UInt32(header[17]) << 16) | (UInt32(header[18]) << 8) | UInt32(header[19])
        let height = (UInt32(header[20]) << 24) | (UInt32(header[21]) << 16) | (UInt32(header[22]) << 8) | UInt32(header[23])
        guard (1...1200).contains(width), (1...800).contains(height) else { return nil }
        return data
    }
    private var overviewTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var cacheTask: Task<Void, Never>?
    @Published private(set) var eventStreamLive = false
    private var lastFastSnapshot = Date.distantPast
    private var lastAuxiliaryRefresh = Date.distantPast
    private var generation = UUID()
    private var resumeTrace: ResumeTrace?
    private var pathMonitor: NWPathMonitor?
    private var pathRetryTask: Task<Void, Never>?
    private var pathMonitorGeneration = UUID()
    private var foregroundActive = true
    private var sawInitialPath = false
    private var refreshingLive = false
    private var overviewRequest = UUID()
    private let threadExposureIssue = "The selected thread is no longer exposed in desktop Zed."

    private func isCancelledRequest(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    var draftBytes: Int { PendingSend.promptBytes(draft) }
    var canSend: Bool { draftBytes <= PendingSend.maximumPromptBytes && !sending && !updatingModel && !readOnly && state == .live && capabilities.contains("thread.send") && selectedThreadID != nil && snapshot?.threadID == selectedThreadID && pending == nil }
    func savedTargetID(for profile: ConnectionProfile) -> String? {
        UserDefaults.standard.string(forKey: targetKey(profile))
    }
    var visibleThreads: [NativeThread] {
        guard profile != nil else { return [] }
        let exposed = Set(threads.map(\.id))
        return threads + cachedConversations.filter { !exposed.contains($0.threadID) }
            .map { NativeThread(id: $0.threadID, title: $0.title, status: "Saved copy", currentTurnID: nil) }
    }
    func cachedConversation(_ id: String) -> CachedConversation? {
        cachedConversations.first { $0.threadID == id }
    }
    func markConversationVisible() { resumeTrace?.mark("Conversation visible") }
    var canCancel: Bool {
        !readOnly && state == .live && capabilities.contains("thread.cancel") && snapshot?.threadID == selectedThreadID
            && snapshot?.currentTurnID != nil
    }

    func disconnect() {
        Task { await LockScreenProgress.shared.stop() }
        resetConnection()
        retryCredential = nil
        storedFiles.removeAll()
        pausedSends.removeAll()
    }

    private func resetConnection(retainTerminalDrafts: Bool = false) {
        pushRetry?.cancel(); pushRetry = nil
        pushSync = nil; pushSyncRequested = false
        ApprovalNotifications.shared.setNativePushStatus("Connect to a gateway to check Apple Push.")
        selectedThreadID = nil
        pathRetryTask?.cancel(); pathRetryTask = nil
        refreshingLive = false
        summaryCache = [:]
        attachmentError = nil
        attachments = []; diffContent = ""; diffLoading = false; workspaceLoading = false; supportsImages = nil
        diffRequest = UUID(); workspaceRequest = UUID(); searchRequest = UUID()
        requestedTerminalID = nil
        requestedTerminalSize = nil
        if !retainTerminalDrafts { terminalDrafts.removeAll() }
        terminalHistory.removeAll()
        hardwareSample = nil
        hardwareStatus = "Checking desktop counters…"
        queuedDrafts.removeAll()
        streamOwner = nil
        terminalStreaming = false
        generation = UUID()
        sending = false
        retryableRequestID = nil
        statusCheck = nil
        resumeTrace?.finish(); resumeTrace = nil
        overviewTask?.cancel(); overviewTask = nil
        pollTask?.cancel()
        eventTask?.cancel()
        cacheTask?.cancel()
        pollTask = nil
        eventTask = nil
        cacheTask = nil
        eventStreamLive = false
        benchmarkRun = nil
        clearBenchmarks()
        lastFastSnapshot = .distantPast
        lastAuxiliaryRefresh = .distantPast
        lastCommandsRefresh = .distantPast
        liveActivity = .ready
        client = nil
        profile = nil
        targets = []
        desktopProjects = []
        desktopMessage = ""
        readOnly = false
        targetID = nil
        state = .offline
        threads = []
        snapshot = nil
        lastSnapshotAt = nil
        cachedConversations = []
        instanceID = nil
        epoch = nil
        capabilities = []
        commands = []
        createAgents = []
        elicitations = []
        queuedMessages = []
        editReview = nil
        changingQueue = false
        queueChange = nil
        threadSettings = nil
        ApprovalNotifications.shared.clear()
        overviewIssue = ""
        readNotices = []
        supportsSnooze = false
        alertPreferences = nil
        updatingAlerts = false
        pushFailures = 0
        noticeInbox = []
        noticeInboxIssue = ""
        noticeInboxSupported = nil
        noticeInboxRequest = nil
        previewRequest = UUID(); previewReadable = false; previewLoading = false; previewTruncated = false; projectFilesTruncated = false
        projectFolderEntries = nil; directoryRequest = UUID()
        projectFiles = []; changes = []; changesRevision = nil; terminals = []; terminalSnapshot = nil; configuredTasks = []; debuggerCatalog = []; debuggerSessions = []; debuggerUpdatedAt = nil; previewTitle = ""; previewContent = ""; contextPaths = []
        creatingThread = false
        pending = nil
        otherReceipts = []
        pausedSends.removeAll()
        delivery = ""
        issue = ""
        controlsIssue = ""
        notificationNeedsWorkspace = false
    }

    func connect(_ nextProfile: ConnectionProfile, target requestedTargetID: String? = nil,
                 routeRetryAttempt: Int = 0, openingThread: String? = nil) async {
        guard !demoPreview else { return }
        let sameGateway = profile?.gatewayID.caseInsensitiveCompare(nextProfile.gatewayID) == .orderedSame
        let sameProfile = profile?.id == nextProfile.id && sameGateway
        let sameTarget = requestedTargetID == nil || requestedTargetID == targetID
        let previousThread = sameProfile && sameTarget ? selectedThreadID : nil
        let previousSnapshot = sameProfile && (requestedTargetID == nil || requestedTargetID == targetID) ? snapshot : nil
        let previousSnapshotAt = previousSnapshot == nil ? nil : lastSnapshotAt
        let previousThreads = sameProfile && (requestedTargetID == nil || requestedTargetID == targetID) ? threads : []
        let previousTargets = sameProfile ? targets : []
        let previousActivity = liveActivity
        let previousInstance = instanceID
        let previousEpoch = epoch
        let previousPending = sameProfile && sameTarget ? pending : nil
        if previousPending == nil { retryCredential = nil }
        let previousTarget = sameGateway ? targetID : nil
        if sameProfile { resetConnection(retainTerminalDrafts: sameTarget) } else { disconnect() }
        draft = ""
        let current = generation
        targets = previousTargets.map { target in
            var cached = target
            cached.stale = true
            return cached
        }
        profile = nextProfile
        state = .connecting
        resumeTrace = ResumeTrace()
        let savedTarget = UserDefaults.standard.string(forKey: targetKey(nextProfile))
        let initialTarget = requestedTargetID ?? previousTarget ?? savedTarget
        if let initialTarget {
            targetID = initialTarget
            if initialTarget == previousTarget {
                pending = previousPending
                selectedThreadID = previousThread
                snapshot = previousSnapshot
                lastSnapshotAt = previousSnapshotAt
                threads = previousThreads
                liveActivity = previousActivity
            }
            cachedConversations = await ConversationCache.shared.list(gatewayID: nextProfile.gatewayID, targetID: initialTarget)
            guard current == generation else { return }
            resumeTrace?.mark("Saved conversation ready")
        }
        do {
            guard let token = await CredentialVault.shared.read(nextProfile) else {
                throw GatewayFailure.native("Pair this device first.")
            }
            guard current == generation else { return }
            let discoveryClient = GatewayClient(profile: nextProfile, token: token)
            // Push registration belongs to the paired gateway even if every Zed window is offline.
            Task { [weak self] in
                guard let self, self.generation == current else { return }
                await self.syncAPNs()
            }
            // Workspace discovery must outlive a failed resume of the selected Zed window.
            defer {
                if current == generation && foregroundActive {
                    startWorkspaceOverview(current, discovery: discoveryClient)
                }
            }
            if let initialTarget {
                let rememberedThread = openingThread ?? previousThread ?? UserDefaults.standard.string(forKey: selectedThreadKey(nextProfile, targetID: initialTarget))
                var params: [String: Any] = ["compact_tools": true]
                if let rememberedThread { params["thread_id"] = rememberedThread }
                if sameProfile, sameTarget, let previousInstance, let previousEpoch {
                    params["instance_id"] = previousInstance
                    params["epoch"] = previousEpoch
                }
                let persistedPending = DeliveryReceipts.matching(DeliveryReceipts.load(nextProfile, initialTarget), thread: rememberedThread)
                if let pendingID = persistedPending?.id { params["pending_request_id"] = pendingID }
                do {
                    let resumed = try await GatewayClient(profile: nextProfile, token: token, targetID: initialTarget)
                        .rpc("session.resume", params: params)
                    guard current == generation else { return }
                    try await applyResume(resumed, profile: nextProfile, token: token, targetID: initialTarget,
                                          rememberedThread: rememberedThread, previousPending: previousPending,
                                          previousTarget: previousTarget, statusID: persistedPending?.id, current: current)
                    return
                } catch GatewayFailure.native("UNSUPPORTED_CAPABILITY"), GatewayFailure.native("UNKNOWN_TARGET"),
                        GatewayFailure.native("INSTANCE_UNAVAILABLE") {
                    // Discover other workspaces even if the saved workspace is offline.
                }
            }
            try await discoveryClient.verifyIdentity()
            guard current == generation else { return }
            resumeTrace?.mark("Gateway identity verified")
            let registry = try await discoveryClient.rpc("instance.list", params: ["include_sessions": true])
            guard current == generation else { return }
            guard let rows = registry["targets"] as? [[String: Any]], !rows.isEmpty else {
                throw GatewayFailure.native("This gateway has no configured Zed targets.")
            }
            desktopProjects = DesktopWorkspace.projects(registry)
            targets = rows.compactMap(ZedTarget.parse)
            readOnly = registry["read_only"] as? Bool == true
            let preferredTarget = requestedTargetID ?? previousTarget ?? savedTarget
                ?? registry["default_target_id"] as? String
            let selectedTarget: ZedTarget
            if let preferredTarget {
                guard let configured = targets.first(where: { $0.id == preferredTarget }) else {
                    throw GatewayFailure.native("The saved workspace is no longer configured. Choose a workspace in Connections.")
                }
                guard configured.available else {
                    throw GatewayFailure.native("\(configured.label) is offline. Choose another project or reopen that window in Zed.")
                }
                selectedTarget = configured
            } else {
                guard let configured = targets.first(where: { $0.available }) ?? targets.first else {
                    throw GatewayFailure.native("This gateway has no configured Zed targets.")
                }
                selectedTarget = configured
            }
            targetID = selectedTarget.id
            if selectedTarget.id != initialTarget {
                selectedThreadID = nil
                snapshot = nil
                lastSnapshotAt = nil
                threads = []
                cachedConversations = await ConversationCache.shared.list(gatewayID: nextProfile.gatewayID, targetID: selectedTarget.id)
                guard current == generation else { return }
            }
            let nextClient = GatewayClient(profile: nextProfile, token: token, targetID: selectedTarget.id)
            let info = try await nextClient.rpc("instance.info")
            guard current == generation,
                  let instance = info["instance_id"] as? String,
                  let nextEpoch = info["epoch"] as? String else { return }
            UserDefaults.standard.set(selectedTarget.id, forKey: targetKey(nextProfile))
            client = nextClient
            instanceID = instance
            epoch = nextEpoch
            discardRetiredDraftFiles()
            resumeTrace?.mark("Native instance verified")
            if previousInstance != instance || previousEpoch != nextEpoch { snapshot = nil; lastSnapshotAt = nil }
            capabilities = Set(info["capabilities"] as? [String] ?? [])
            restorePending(for: nextProfile)
            if let previousPending, selectedTarget.id == previousTarget {
                pending = previousPending
                persistPending(for: nextProfile)
                delivery = "Delivery unknown. Reconcile before retrying; the request was not resent."
            }
            let rememberedThread = openingThread ?? previousThread ?? UserDefaults.standard.string(forKey: selectedThreadKey(nextProfile, targetID: selectedTarget.id))
            selectedThreadID = rememberedThread
            try await loadThreads(includeSummaries: false)
            guard current == generation else { return }
            resumeTrace?.mark("Thread list ready")
            if let rememberedThread, threads.contains(where: { $0.id == rememberedThread }) {
                selectedThreadID = rememberedThread
                restoreDraftFiles()
                try await loadSnapshot(rememberedThread, refreshAuxiliary: false)
                resumeTrace?.mark("Native snapshot ready")
            }
            guard current == generation else { return }
            state = .live
            pathRetryTask?.cancel(); pathRetryTask = nil
            resumeTrace?.mark("Live ready")
            resumeTrace?.finish(); resumeTrace = nil
            lastAuxiliaryRefresh = Date()
            issue = ""
            pollTask = Task { [weak self] in
                guard let self else { return }
                await self.pollLoop(current)
            }
            startEventStream(current)
            if let rememberedThread { Task { [weak self] in await self?.refreshAuxiliaryAfterResume(rememberedThread, current: current) } }
        } catch {
            guard current == generation else { return }
            if isCancelledRequest(error) {
                state = .reconnecting
                issue = ""
                pathRetryTask?.cancel()
                pathRetryTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, !Task.isCancelled, current == self.generation else { return }
                    self.pathRetryTask = nil
                    await self.refresh()
                }
                return
            }
            let transientRouteFailure = (error as? GatewayFailure)?.isTransientRouteFailure == true
            state = transientRouteFailure && foregroundActive ? .reconnecting : .offline
            issue = error.localizedDescription
            resumeTrace?.finish(); resumeTrace = nil
            if transientRouteFailure && foregroundActive {
                let delaySeconds = min(60, 5 << min(routeRetryAttempt, 4))
                pathRetryTask?.cancel()
                pathRetryTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Int64(delaySeconds)))
                    guard let self, !Task.isCancelled, self.foregroundActive,
                          current == self.generation else { return }
                    self.pathRetryTask = nil
                    await self.connect(nextProfile, target: requestedTargetID,
                                       routeRetryAttempt: min(routeRetryAttempt + 1, 4))
                }
            }
        }
    }

    private func applyResume(_ result: [String: Any], profile: ConnectionProfile, token: String, targetID resumedTarget: String,
                             rememberedThread: String?, previousPending: PendingSend?, previousTarget: String?, statusID: String?,
                             current: UUID) async throws {
        guard let instance = result["instance_id"] as? String,
              let nextEpoch = result["epoch"] as? String,
              let target = result["target"] as? [String: Any],
              target["target_id"] as? String == resumedTarget,
              let label = target["label"] as? String,
              let rows = result["threads"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
        targetID = resumedTarget
        let active = ZedTarget(id: resumedTarget, label: label, available: true, instanceID: instance,
                               epoch: nextEpoch, sessions: NativeThread.parse(rows), lastSync: Date())
        if let index = targets.firstIndex(where: { $0.id == resumedTarget }) {
            targets[index] = active
        } else { targets.append(active) }
        UserDefaults.standard.set(resumedTarget, forKey: targetKey(profile))
        client = GatewayClient(profile: profile, token: token, targetID: resumedTarget)
        guard current == generation else { return }
        if snapshot?.instanceID != instance || snapshot?.epoch != nextEpoch { snapshot = nil; lastSnapshotAt = nil }
        instanceID = instance
        epoch = nextEpoch
        discardRetiredDraftFiles()
        readOnly = result["read_only"] as? Bool == true
        capabilities = Set(result["capabilities"] as? [String] ?? [])
        resumeTrace?.mark("Gateway and native instance verified")
        restorePending(for: profile)
        if let previousPending, resumedTarget == previousTarget {
            pending = previousPending
            persistPending(for: profile)
            delivery = "Delivery unknown. Reconcile before retrying; the request was not resent."
        }
        selectedThreadID = rememberedThread
        try await loadThreads(prefetched: ["instance_id": instance, "epoch": nextEpoch, "threads": rows], includeSummaries: false)
        guard current == generation else { return }
        resumeTrace?.mark("Thread list ready")
        if let rememberedThread, threads.contains(where: { $0.id == rememberedThread }) {
            restoreDraftFiles()
            try await loadSnapshot(rememberedThread, refreshAuxiliary: false,
                                   prefetched: result["snapshot"] as? [String: Any])
            resumeTrace?.mark("Native snapshot ready")
        }
        guard current == generation else { return }
        state = .live
        if let statusID, pending?.id == statusID, selectedThreadID == rememberedThread, pending?.threadID == rememberedThread,
           let status = result["pending_status"] as? [String: Any] { applyDeliveryStatus(status) }
        issue = ""
        resumeTrace?.mark("Live ready")
        resumeTrace?.finish(); resumeTrace = nil
        lastAuxiliaryRefresh = Date()
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.pollLoop(current)
        }
        startEventStream(current)
        if let rememberedThread { Task { [weak self] in await self?.refreshAuxiliaryAfterResume(rememberedThread, current: current) } }
    }

    func syncAPNs(attempt: Int = 0) async {
        guard !demoPreview, let profile else { return }
        if pushSync != nil { pushSyncRequested = true; return }
        let current = generation
        let sync = UUID()
        pushSync = sync
        pushRetry?.cancel(); pushRetry = nil
        defer {
            if pushSync == sync {
                pushSync = nil
                if pushSyncRequested {
                    pushSyncRequested = false
                    Task { [weak self] in await self?.syncAPNs() }
                }
            }
        }
        let notifications = ApprovalNotifications.shared
        await notifications.refreshStatus()
        guard current == generation else { return }
        guard let credential = await CredentialVault.shared.read(profile) else {
            if current == generation { notifications.setNativePushStatus("Pair this iPhone to enable background alerts.") }
            return
        }
        guard current == generation else { return }
        let gateway = GatewayClient(profile: profile, token: credential)
        do {
            let status = try await gateway.apnsStatus()
            guard current == generation else { return }
            if !notifications.enabled || !notifications.permitted {
                if status.enabled { try await gateway.unregisterAPNs() }
                if current == generation {
                    notifications.setNativePushStatus(notifications.enabled ? "Allow iPhone notifications first." : "Disabled")
                }
                return
            }
            guard status.supported else {
                notifications.setNativePushStatus("Apple Push is missing on this gateway.", needsProvider: true)
                return
            }
            guard (status.topic ?? "dev.zedlink.app") == Bundle.main.bundleIdentifier else {
                notifications.setNativePushStatus("The signed app’s bundle ID differs from the gateway’s APNs topic. Run configure-apns with this app’s bundle ID.", needsProvider: true)
                return
            }
            guard let token = notifications.remoteToken else {
                notifications.requestRemoteRegistration()
                return
            }
            #if ZEDLINK_APNS_development
            let environment = "sandbox"
            #else
            let environment = "production"
            #endif
            try await gateway.registerAPNs(token: token, environment: environment)
            guard current == generation, notifications.enabled, notifications.permitted else { return }
            if let receipt = notifications.testTap(for: profile.gatewayID) {
                do {
                    try await gateway.acknowledgeTestTap(receipt)
                    notifications.finishTestTap(receipt)
                    notifications.observeTest(gateway: profile.gatewayID, date: Date(), title: "Gateway confirmed test tap")
                } catch GatewayFailure.native("STALE_TEST") {
                    notifications.finishTestTap(receipt)
                }
                guard current == generation else { return }
            }
            let registered = try await gateway.apnsStatus()
            guard current == generation, notifications.enabled, notifications.permitted,
                  token == notifications.remoteToken else { return }
            guard registered.supported, registered.enabled else { throw GatewayFailure.invalidResponse }
            let message: String
            switch registered.test {
            case "scheduled": message = "Test scheduled. Lock the iPhone now."
            case "accepted" where registered.opened: message = "Apple accepted the test and the gateway confirmed your tap."
            case "accepted": message = "Apple accepted the last test. If it didn’t appear, check Lock Screen alerts, Focus and Apple Watch."
            case "failed": message = "The last test failed. Check the APNs key, signing environment and gateway network."
            case "expired": message = "Apple rejected this device token. Check the signed build and register again."
            default: message = "Registered for \(environment). Test delivery with the phone locked."
            }
            if let test = registered.test, test != notifications.lastPushTest,
               let label = ["accepted": "Apple accepted test", "failed": "Gateway reported failure",
                            "expired": "Device token rejected"][test] {
                notifications.observeTest(gateway: profile.gatewayID, date: Date(), title: label)
            }
            notifications.setNativePushStatus(message, ready: registered.test != "expired", test: registered.test)
        } catch {
            guard current == generation else { return }
            notifications.setNativePushStatus("Background registration unavailable. \(error.localizedDescription)")
            if attempt < 3 && foregroundActive && !isCancelledRequest(error) {
                pushRetry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(5 << attempt))
                    guard let self, !Task.isCancelled, self.foregroundActive, current == self.generation else { return }
                    self.pushRetry = nil
                    await self.syncAPNs(attempt: attempt + 1)
                }
            }
        }
    }

    func testAPNs() async throws -> Bool {
        let current = generation
        guard let profile, let credential = await CredentialVault.shared.read(profile),
              current == generation, ApprovalNotifications.shared.enabled, ApprovalNotifications.shared.permitted,
              ApprovalNotifications.shared.backgroundReady || ApprovalNotifications.shared.lastPushTest == "expired" else {
            throw GatewayFailure.native("Register this iPhone first.")
        }
        let delayed = try await GatewayClient(profile: profile, token: credential).testAPNs()
        ApprovalNotifications.shared.observeTest(gateway: profile.gatewayID, date: Date(),
            title: delayed ? "Test scheduled by gateway" : "Test accepted by Apple")
        return delayed
    }

    private func refreshAuxiliaryAfterResume(_ id: String, current: UUID) async {
        guard current == generation, selectedThreadID == id else { return }
        do {
            try await loadAuxiliaryState(id)
            if current == generation && selectedThreadID == id { lastAuxiliaryRefresh = Date(); controlsIssue = "" }
        } catch {
            if current == generation && selectedThreadID == id && !isCancelledRequest(error) {
                controlsIssue = error.localizedDescription
            }
        }
    }

    func refreshSessionControls() async {
        guard state == .live, let id = selectedThreadID else { return }
        let scope = operationScope
        do {
            try await loadAuxiliaryState(id)
            guard scope == operationScope else { return }
            lastAuxiliaryRefresh = Date()
            controlsIssue = ""
        } catch {
            if scope == operationScope && !isCancelledRequest(error) { controlsIssue = error.localizedDescription }
        }
    }

    private func startWorkspaceOverview(_ current: UUID, discovery: GatewayClient) {
        overviewTask?.cancel()
        overviewTask = Task { [weak self] in
            while !Task.isCancelled, let self, self.foregroundActive, self.generation == current {
                await self.refreshTargets(current: current, discovery: discovery)
                guard current == self.generation else { return }
                await self.refreshNoticeInbox()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    func openDesktop(_ item: DesktopWorkspace) async {
        guard let profile, !readOnly, desktopProjects.contains(item) else { return }
        let current = generation
        desktopMessage = "Requesting workspace…"
        do {
            guard let token = await CredentialVault.shared.read(profile) else { throw GatewayFailure.invalidResponse }
            let gateway = GatewayClient(profile: profile, token: token)
            try await gateway.verifyIdentity()
            guard generation == current, desktopProjects.contains(item), !readOnly else { return }
            let response = try await gateway.rpc("desktop.open", params: ["id": item.id])
            guard current == generation else { return }
            desktopMessage = response["outcome"] as? String == "requested"
                ? "Open requested. Complete any sign-in or trust prompt in Zed."
                : "Open unconfirmed. Check Zed before retrying."
        } catch {
            if generation == current { desktopMessage = "Unable to confirm opening. Check the desktop host." }
        }
    }

    func toolOutput(_ call: String, scope: [String]) async throws -> String {
        guard operationScope == scope, let client, let selectedThreadID, let instanceID, let epoch,
              capabilities.contains("thread.tool_output") else { throw GatewayFailure.invalidResponse }
        let response = try await client.rpc("thread.tool_output", params: [
            "instance_id": instanceID, "epoch": epoch, "thread_id": selectedThreadID, "call_id": call])
        guard operationScope == scope, response["call_id"] as? String == call,
              let text = response["text"] as? String else { throw GatewayFailure.invalidResponse }
        return text + (response["truncated"] as? Bool == true ? "\n… More output in Zed" : "")
    }

    private func refreshTargets(current: UUID, discovery: GatewayClient? = nil) async {
        guard current == generation, let source = discovery ?? client else { return }
        let request = UUID()
        overviewRequest = request
        do {
            let result = try await source.rpc("instance.list", params: ["include_sessions": true])
            guard current == generation, overviewRequest == request else { return }
            guard let rows = result["targets"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
            desktopProjects = DesktopWorkspace.projects(result)
            // Renew registration even when the last selected Zed window is closed.
            if let providers = result["push_providers"] as? [String: Bool], providers["apple"] == true,
               let registered = result["push_registered"] as? [String: Bool], registered["apple"] == false,
               ApprovalNotifications.shared.enabled, ApprovalNotifications.shared.permitted,
               pushSync == nil, Date().timeIntervalSince(lastTokenRecovery) >= 60 {
                lastTokenRecovery = Date()
                Task { [weak self] in await self?.syncAPNs() }
            }
            let previous = targets
            targets = rows.compactMap(ZedTarget.parse).map { target in
                target.retainingSummary(from: previous.first { $0.id == target.id })
            }
            overviewIssue = targets.contains(where: { $0.stale }) ? "Some session lists are out of date. Pull to refresh." : ""
            readOnly = result["read_only"] as? Bool == true
            if let target = targets.first(where: { $0.id == targetID && $0.instanceID == instanceID && $0.epoch == epoch }),
               !target.stale, let summaries = target.sessions, selectedThreadID != nil {
                threads = summaries
            }
        } catch {
            guard current == generation, overviewRequest == request else { return }
            overviewIssue = "Workspace refresh failed. Pull to refresh other projects."
            targets = targets.map { target in
                var cached = target
                cached.stale = true
                return cached
            }
        }
    }

    func refreshNoticeInbox() async {
        guard state == .live, !demoPreview, let profile, let client,
              noticeInboxSupported != false, noticeInboxRequest == nil, !updatingAlerts else { return }
        let request = UUID()
        noticeInboxRequest = request
        let current = generation
        defer { if noticeInboxRequest == request { noticeInboxRequest = nil } }
        do {
            let result = try await client.rpc("notifications.inbox")
            guard current == generation, noticeInboxRequest == request else { return }
            guard let gateway = result["gateway_id"] as? String,
                  gateway.caseInsensitiveCompare(profile.gatewayID) == .orderedSame,
                  let events = result["events"] as? [[String: Any]],
                  let pushEnabled = result["push_enabled"] as? Bool else { throw GatewayFailure.invalidResponse }
            let notifications = ApprovalNotifications.shared
            // A gateway can lose a registration while this screen stays open.
            if !pushEnabled, notifications.backgroundReady, notifications.enabled, notifications.permitted,
               pushSync == nil, Date().timeIntervalSince(lastTokenRecovery) >= 60 {
                lastTokenRecovery = Date()
                notifications.requestRemoteRegistration()
            }
            let rows = events.compactMap(AgentNotice.init)
            supportsSnooze = result["supports_snooze"] as? Bool == true
            readNotices = Set(result["read"] as? [String] ?? [])
            pushFailures = result["push_failures"] as? Int ?? 0
            if let prefs = result["preferences"] as? [String: Any] {
                alertPreferences = try JSONDecoder().decode(AlertPreferences.self, from: JSONSerialization.data(withJSONObject: prefs))
            } else {
                alertPreferences = nil
            }
            noticeInbox = rows
            noticeInboxIssue = alertPreferences == nil ? "Update the gateway for read status and alert preferences." : ""
            noticeInboxSupported = true
            let announce = inboxLoadedGateway == gateway
            inboxLoadedGateway = gateway
            let silenced = Set(result["silenced"] as? [String] ?? [])
            ApprovalNotifications.shared.receiveInbox(rows, gateway: gateway, announce: announce, remotePush: pushEnabled && notifications.backgroundReady,
                                                      silenced: silenced, unread: unreadNotices.count)
        } catch GatewayFailure.native("UNSUPPORTED_CAPABILITY") {
            guard current == generation, noticeInboxRequest == request else { return }
            noticeInboxSupported = false
            noticeInboxIssue = "Update the gateway to see recent alerts here."
        } catch {
            guard current == generation, noticeInboxRequest == request, !isCancelledRequest(error) else { return }
            noticeInboxIssue = "Could not refresh recent alerts. Pull to retry."
        }
    }

    func updateAlerts(read: [String] = [], preferences: AlertPreferences? = nil) async {
        guard let client, state == .live, alertPreferences != nil, !updatingAlerts else { return }
        let current = generation
        updatingAlerts = true
        noticeInboxRequest = nil
        do {
            var params: [String: Any] = ["read": read]
            if let preferences {
                params["preferences"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences))
            }
            _ = try await client.rpc("notifications.update", params: params)
            guard current == generation else { return }
            updatingAlerts = false
            await refreshNoticeInbox()
        } catch {
            guard current == generation else { return }
            updatingAlerts = false
            noticeInboxIssue = "Could not save alert settings. Refresh and try again."
        }
    }

    func reviewNotice(_ notice: AgentNotice) async -> Bool {
        guard let gateway = profile?.gatewayID else { return false }
        guard await openNotificationThread(notice.routingData(gateway: gateway)) else { return false }
        if !readNotices.contains(notice.id) { await updateAlerts(read: [notice.id]) }
        return targetID == notice.target && instanceID == notice.instance && epoch == notice.epoch &&
            selectedThreadID == notice.thread && state == .live && profile?.gatewayID == gateway
    }

    func openCurrentAttention(_ threadID: String) async -> Bool {
        guard let profile, let targetID, let instanceID, let epoch else { return false }
        return await openNotificationThread([
            "gateway": profile.gatewayID, "target": targetID, "instance": instanceID,
            "epoch": epoch, "thread": threadID
        ])
    }

    func openMachine(_ row: MachineSession, navigate: Bool = true) async -> Bool {
        guard state != .connecting, !demoPreview, canLeaveWorkspace else { return false }
        guard attachments.isEmpty, contextPaths.isEmpty, !sending else {
            issue = "Finish sending or remove attachments and context before switching machines."
            return false
        }
        let current = generation
        let verified = await MachineReport.load(row.profile)
        guard current == generation, !Task.isCancelled, canLeaveWorkspace else { return false }
        guard verified.targets.contains(where: { $0.matches(row.target, thread: row.thread.id) }),
              attachments.isEmpty, contextPaths.isEmpty, !sending else {
            issue = "The machine or session changed. Refresh and choose it again."
            return false
        }
        await connect(row.profile, target: row.target.id, openingThread: row.thread.id)
        guard profile?.id == row.profile.id, targetID == row.target.id, state == .live,
              instanceID == row.target.instanceID, epoch == row.target.epoch,
              threads.contains(where: { $0.id == row.thread.id }) else {
            if issue.isEmpty { issue = "The selected machine or session is no longer available." }
            return false
        }
        let connected = generation
        if snapshot?.threadID != row.thread.id || selectedThreadID != row.thread.id { await select(row.thread.id) }
        guard generation == connected, selectedThreadID == row.thread.id, snapshot?.threadID == row.thread.id,
              snapshot?.epoch == epoch, snapshot?.instanceID == instanceID else { return false }
        if navigate { notificationThreadID = row.thread.id }
        return true
    }

    func openMachineAlert(_ data: [String: String], routes: [ConnectionProfile]) async {
        guard let gateway = data["gateway"], let id = data["thread"], let instance = data["instance"],
              let eventEpoch = data["epoch"], let target = data["target"],
              let route = routes.first(where: { $0.gatewayID.caseInsensitiveCompare(gateway) == .orderedSame }) else {
            issue = "Select this machine in Connections to review the alert."
            notificationNeedsWorkspace = true
            return
        }
        let expected = ZedTarget(id: target, label: target, available: true, instanceID: instance, epoch: eventEpoch)
        let thread = NativeThread(id: id, title: "", status: "", currentTurnID: nil)
        if await openMachine(MachineSession(profile: route, target: expected, thread: thread)),
           let event = data["event"] { await updateAlerts(read: [event]) }
    }

    func openShared(_ thread: NativeThread, in target: ZedTarget) async -> Bool {
        guard let profile, state != .connecting, targets.contains(where: { $0.matches(target, thread: thread.id) }) else {
            issue = "The project changed. Refresh the session list and try again."
            return false
        }
        guard canLeaveWorkspace else { return false }
        await connect(profile, target: target.id, openingThread: thread.id)
        guard self.profile?.id == profile.id, state == .live, targetID == target.id else { return false }
        guard instanceID == target.instanceID, epoch == target.epoch, threads.contains(where: { $0.id == thread.id }) else {
            issue = "The workspace changed. Refresh and choose a shared session again."
            return false
        }
        if snapshot?.threadID != thread.id || selectedThreadID != thread.id { await select(thread.id) }
        return self.profile?.id == profile.id && targetID == target.id && instanceID == target.instanceID &&
            epoch == target.epoch && selectedThreadID == thread.id && snapshot?.threadID == thread.id
    }

    func refresh() async {
        guard !demoPreview else { return }
        guard foregroundActive else { return }
        guard state != .connecting else { return }
        guard let profile else { return }
        if state == .live, client != nil {
            guard !refreshingLive else { return }
            refreshingLive = true
            defer { refreshingLive = false }
            let current = generation
            async let refreshedTargets: Void = refreshTargets(current: current)
            async let refreshedInbox: Void = refreshNoticeInbox()
            do {
                try await loadThreads(includeSummaries: false)
                guard current == generation else { return }
                if let id = selectedThreadID, threads.contains(where: { $0.id == id }) {
                    try await loadSnapshot(id, refreshAuxiliary: false)
                }
                guard current == generation else { return }
                if issue != threadExposureIssue { issue = "" }
            } catch {
                // The poll loop keeps the authenticated route under observation.
                // A canceled foreground refresh is not evidence that Zed went offline.
            }
            await refreshedTargets
            await refreshedInbox
            return
        }
        await connect(profile)
    }

    func enterForeground() {
        foregroundActive = true
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        let monitorGeneration = UUID()
        pathMonitorGeneration = monitorGeneration
        sawInitialPath = false
        monitor.pathUpdateHandler = { [weak self] path in
            let reachable = path.status == .satisfied
            Task { @MainActor in
                guard self?.pathMonitorGeneration == monitorGeneration else { return }
                self?.networkPathChanged(reachable: reachable)
            }
        }
        pathMonitor = monitor
        monitor.start(queue: DispatchQueue(label: "dev.zedlink.network-path"))
    }

    func enterBackground() {
        guard !demoPreview else { return }
        foregroundActive = false
        pushRetry?.cancel(); pushRetry = nil
        pushSync = nil; pushSyncRequested = false
        targets = targets.map { target in
            var cached = target
            cached.stale = true
            return cached
        }
        resumeTrace?.finish(); resumeTrace = nil
        pathRetryTask?.cancel(); pathRetryTask = nil
        pathMonitorGeneration = UUID()
        pathMonitor?.cancel(); pathMonitor = nil
        generation = UUID()
        sending = false
        retryableRequestID = nil
        statusCheck = nil
        overviewTask?.cancel(); overviewTask = nil
        pollTask?.cancel(); pollTask = nil
        eventTask?.cancel(); eventTask = nil
        eventStreamLive = false
        if state == .live || state == .connecting || state == .reconnecting { state = .stale }
    }

    private func networkPathChanged(reachable: Bool) {
        guard foregroundActive, profile != nil, !demoPreview else { return }
        let initial = !sawInitialPath
        sawInitialPath = true
        if !reachable {
            pathRetryTask?.cancel(); pathRetryTask = nil
            // NWPath is a reachability hint, not proof that the paired gateway is down.
            // Existing authenticated polling decides whether to change the visible state.
            return
        }
        if initial { return }
        pathRetryTask?.cancel()
        let wasConnecting = state == .connecting
        pathRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            if wasConnecting {
                for _ in 0..<24 where self.state == .connecting {
                    try? await Task.sleep(for: .milliseconds(250))
                    if Task.isCancelled { return }
                }
                if self.state == .live { return }
            }
            self.pathRetryTask = nil
            await self.refresh()
        }
    }

    private var canLeaveWorkspace: Bool {
        if sending || creatingThread || changingQueue {
            issue = "Wait for the current request to return before switching projects."
            return false
        }
        return true
    }

    func selectTarget(_ id: String) async {
        guard let profile, state != .connecting, targets.contains(where: { $0.id == id && $0.available }),
              id == targetID || canLeaveWorkspace else { return }
        await connect(profile, target: id)
    }

    #if DEBUG
    func loadDemoPreview() {
        disconnect(); demoPreview = true
        profile = ConnectionProfile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Demo workstation", route: .local, endpoint: "https://demo.invalid", gatewayID: "demo")
        targetID = "demo-workspace"
        instanceID = "demo-notes"
        epoch = "demo-epoch"
        let sharedReview = NativeThread(id: "demo-review", title: "Review API changes", status: "Generating",
                                        currentTurnID: 1, agentName: "Hermes Agent", isExternalACP: true, inputCount: 1)
        targets = [
            ZedTarget(id: "demo-workspace", label: "Orbit Notes", available: true, instanceID: "demo-notes", epoch: "demo-epoch"),
            ZedTarget(id: "demo-api", label: "Orbit API", available: true, instanceID: "demo-instance", epoch: "demo-epoch", sessions: [sharedReview])
        ]
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--zedlink-check-passed") || args.contains("--zedlink-check-failed") {
            targets[0].desktopName = "Studio"
            targets[0].desktopOS = "Linux"
            targets.insert(ZedTarget(id: "demo-offline", label: "Offline project", available: false), at: 0)
        }
        capabilities = ["thread.create", "thread.attachments", "thread.attachments.image_only", "thread.cancel"]
        if ProcessInfo.processInfo.arguments.contains("--zedlink-terminal-demo") {
            capabilities.insert("terminal.input")
            let sample = NativeTerminal(id: "sample", title: "Orbit Notes", workingDirectory: nil, taskLabel: nil, taskState: nil)
            terminals = [sample]
            terminalSnapshot = NativeTerminalSnapshot(terminal: sample,
                content: "$ git status --short\n M Sources/Notes.swift\n\n$ swift test\nBuild complete!\n12 tests passed in 0.41s\n\n$ ", truncated: false)
        }
        noticeInbox = [AgentNotice([
            "id": String(repeating: "a", count: 64), "target": "demo-api", "instance": "demo-instance",
            "epoch": "demo-epoch", "thread": sharedReview.id, "kind": "input", "created": Date().timeIntervalSince1970
        ])].compactMap { $0 }
        state = .live
        threads = [
            NativeThread(id: "demo-review", title: "Review deployment changes", status: "Generating", currentTurnID: 1, agentName: "Claude Code", isExternalACP: true, approvalCount: 2, inputCount: 0),
            NativeThread(id: "demo-nav", title: "Improve project navigation", status: "Generating", currentTurnID: 2, agentName: "Zed Agent", approvalCount: 0, inputCount: 0),
            NativeThread(id: "demo-retry", title: "Check the integration tests", status: "Generating", currentTurnID: 3, agentName: "Codex", isExternalACP: true, retrying: true, approvalCount: 0, inputCount: 0),
            NativeThread(id: "demo-docs", title: "Update the project documentation", status: "Idle", currentTurnID: nil, agentName: "Codex", isExternalACP: true, approvalCount: 0, inputCount: 0, desktopSelected: true),
            NativeThread(id: "demo-failed", title: "Investigate a failed test run", status: "Idle", currentTurnID: nil, agentName: "Zed Agent", failed: true, approvalCount: 0, inputCount: 0),
        ]
        if args.contains("--zedlink-benchmark-demo") {
            threads.append(NativeThread(id: "demo-benchmark", title: "Local test project", status: "Idle", currentTurnID: nil))
        }
    }
    #endif

    func loadCreateOptions() async {
        #if DEBUG
        if demoPreview {
            createAgents = [AgentOption(id: "Zed Agent", name: "Zed Agent", kind: "zed"),
                            AgentOption(id: "sample", name: "Codex", kind: "external_acp")]
            return
        }
        #endif
        guard capabilities.contains("thread.create.options"), let client, let instanceID, let epoch else {
            createAgents = [AgentOption(id: "Zed Agent", name: "Zed Agent", kind: "zed")]
            return
        }
        let current = generation
        do {
            let result = try await client.rpc("thread.create.options", params: [
                "instance_id": instanceID,
                "epoch": epoch,
            ])
            guard current == generation else { return }
            try checkIdentity(result)
            createAgents = (result["agents"] as? [[String: Any]] ?? []).compactMap { row in
                guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                return AgentOption(id: id, name: name, kind: row["kind"] as? String ?? "external_acp")
            }
        } catch { if current == generation { issue = error.localizedDescription } }
    }

    func createThread(title: String, agentID: String) async -> Bool {
        guard capabilities.contains("thread.create"), let client, let instanceID, let epoch,
              state == .live, !readOnly, !creatingThread, createAgents.contains(where: { $0.id == agentID }) else { return false }
        let current = generation
        creatingThread = true
        defer { if generation == current { creatingThread = false } }
        let requestID = UUID().uuidString
        do {
            for _ in 0..<40 {
                let result = try await client.rpc("thread.create", params: [
                    "instance_id": instanceID,
                    "epoch": epoch,
                    "title": title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? NSNull() : title.trimmingCharacters(in: .whitespacesAndNewlines),
                    "agent_id": agentID,
                ], requestID: requestID)
                guard generation == current else { return false }
                if result["outcome"] as? String == "ready", let id = result["thread_id"] as? String {
                    try await loadThreads()
                    guard generation == current, threads.contains(where: { $0.id == id }) else { return false }
                    await select(id)
                    return generation == current && selectedThreadID == id
                }
                guard result["outcome"] as? String == "creating" else {
                    throw GatewayFailure.invalidResponse
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            throw GatewayFailure.native("Zed is still creating the session. Refresh to check its status.")
        } catch {
            if generation == current { issue = error.localizedDescription }
            return false
        }
    }

    private func loadThreads(prefetched: [String: Any]? = nil, includeSummaries: Bool = true) async throws {
        guard let client else { return }
        let scope = operationScope
        let result: [String: Any]
        if let prefetched { result = prefetched }
        else { result = try await client.rpc("thread.list") }
        guard scope == operationScope else { return }
        try checkIdentity(result)
        guard let rows = result["threads"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
        var loaded = NativeThread.parse(rows)
        if selectedThreadID == nil && includeSummaries {
            // Read-only counts, cached for five seconds; no new adapter operation.
            for index in loaded.indices {
                guard scope == operationScope else { return }
                var thread = loaded[index]
                if thread.approvalCount != nil && thread.inputCount != nil { continue }
                if let cached = summaryCache[thread.id], Date().timeIntervalSince(cached.0) < 5,
                   cached.1.currentTurnID == thread.currentTurnID, cached.1.status == thread.status {
                    thread.approvalCount = cached.1.approvalCount; thread.inputCount = cached.1.inputCount
                } else {
                    let params: [String: Any] = ["thread_id": thread.id, "instance_id": instanceID ?? "", "epoch": epoch ?? ""]
                    if capabilities.contains("thread.approvals") {
                        let result = try await client.rpc("thread.approvals", params: params)
                        guard scope == operationScope else { return }
                        thread.approvalCount = (result["approvals"] as? [[String: Any]])?.count
                    }
                    if capabilities.contains("thread.elicitations") {
                        let result = try await client.rpc("thread.elicitations", params: params)
                        thread.inputCount = (result["elicitations"] as? [[String: Any]])?.filter { $0["status"] as? String == "pending" }.count
                    }
                    guard scope == operationScope else { return }
                    summaryCache[thread.id] = (Date(), thread)
                }
                loaded[index] = thread
            }
        }
        guard scope == operationScope else { return }
        threads = loaded
        let exposed = Set(loaded.map(\.id))
        storedFiles = storedFiles.filter { scope, _ in
            scope.target != targetID || scope.profile != profile?.id || exposed.contains(scope.thread)
        }
        if let selectedThreadID, !exposed.contains(selectedThreadID) {
            clearUnexposedSelection()
            snapshot = nil
            lastSnapshotAt = nil
            controlsIssue = ""
            liveActivity = .ready
            commands = []
            lastCommandsRefresh = .distantPast
            issue = threadExposureIssue
        }
    }

    func select(_ id: String) async {
        localExposureStopped = false
        guard threads.contains(where: { $0.id == id }) else { return }
        if selectedThreadID != id {
            childHistory.removeAll()
            selectedThreadID = id
            if !demoPreview, let profile, let targetID {
                UserDefaults.standard.set(id, forKey: selectedThreadKey(profile, targetID: targetID))
            }
            attachmentError = nil
            supportsImages = nil; threadSettings = nil
            elicitations = []; queuedMessages = []; editReview = nil
            diffContent = ""; diffLoading = false; diffRequest = UUID()
            previewRequest = UUID(); previewReadable = false; previewLoading = false; previewContent = ""; previewTitle = ""
            projectFolderEntries = nil; directoryRequest = UUID()
            projectFiles = []; projectFilesTruncated = false
            snapshot = nil
            lastSnapshotAt = nil
            controlsIssue = ""
            liveActivity = threads.first(where: { $0.id == id })?.activity ?? .ready
            commands = []
            lastCommandsRefresh = .distantPast
        }
        #if DEBUG
        if demoPreview, let thread = threads.first(where: { $0.id == id }) {
            if ProcessInfo.processInfo.arguments.contains("--zedlink-benchmark-demo") {
                if thread.isExternalACP {
                    threadSettings = .parse(["configuration_owner": "external_agent"])
                } else {
                    threadSettings = try? await benchmarkCatalog(threadID: id)
                }
            }
            let messages = [
                "## User\n\nCan you check the setup guide?",
                "## Assistant\n\nThe guide covers installation and pairing. A screenshot of **Connections** would help readers find the QR scanner."
            ]
            snapshot = ThreadSnapshot(threadID: id, title: thread.title, status: thread.status, currentTurnID: thread.currentTurnID,
                                      instanceID: "demo-notes", epoch: "demo-epoch", lastSequence: 0,
                                      entries: messages, entryStartIndex: 0, totalEntries: messages.count,
                                      hasOlderEntries: false, activityEntries: [], truncated: false,
                                      activityTruncated: false, pendingApprovals: [], rewindPoints: [], subagents: [])
            return
        }
        #endif
        let scope = operationScope
        do {
            try await loadSnapshot(id, refreshAuxiliary: false)
            guard scope == operationScope else { return }
            issue = ""
            startEventStream(generation)
            let current = generation
            Task { [weak self] in await self?.refreshAuxiliaryAfterResume(id, current: current) }
        }
        catch {
            guard scope == operationScope else { return }
            if !isCancelledRequest(error) { issue = "Conversation could not refresh: \(error.localizedDescription)" }
        }
    }

    private func startEventStream(_ current: UUID) {
        eventTask?.cancel()
        eventStreamLive = false
        guard let client, let threadID = selectedThreadID else { return }
        eventTask = Task { [weak self] in
            guard let self else { return }
            var delay = 1
            while !Task.isCancelled && current == generation && selectedThreadID == threadID {
                do {
                    let stream = try client.eventStream(threadID: threadID, afterSequence: snapshot?.lastSequence ?? 0)
                    for try await result in stream {
                        guard current == generation, selectedThreadID == threadID else { return }
                        try checkIdentity(result)
                        guard result["thread_id"] as? String == threadID else { throw GatewayFailure.invalidResponse }
                        if !eventStreamLive { eventStreamLive = true; ResumeTrace.streamReady() }
                        delay = 1
                        let events = result["events"] as? [[String: Any]] ?? []
                        notifyTurnEvents(events, threadID: threadID)
                        applyEventActivity(events)
                        if events.contains(where: { $0["kind"] as? String == "entry.removed" }) { snapshot = nil }
                        let heartbeatDue = snapshot?.isBusy == true && Date().timeIntervalSince(lastFastSnapshot) >= 1
                        if !events.isEmpty || snapshot == nil || heartbeatDue {
                            try await loadSnapshot(threadID, refreshAuxiliary: false)
                        }
                        if !events.isEmpty && Date().timeIntervalSince(lastAuxiliaryRefresh) >= 2 {
                            do {
                                try await loadAuxiliaryState(threadID)
                                lastAuxiliaryRefresh = Date()
                                controlsIssue = ""
                            } catch is CancellationError { return }
                            catch { controlsIssue = error.localizedDescription }
                        }
                    }
                    eventStreamLive = false
                    if Task.isCancelled || current != generation || selectedThreadID != threadID { return }
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(10, delay * 2)
                } catch {
                    eventStreamLive = false
                    if Task.isCancelled || current != generation || selectedThreadID != threadID { return }
                    if case GatewayFailure.native("RESYNC_REQUIRED") = error {
                        snapshot = nil
                        do { try await loadSnapshot(threadID) }
                        catch { if current == generation { issue = error.localizedDescription; state = .stale } }
                    }
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(10, delay * 2)
                }
            }
        }
    }

    func renameSelectedThread(to proposedTitle: String) async -> Bool {
        let title = proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard capabilities.contains("thread.rename"), !title.isEmpty,
              let client, let instanceID, let epoch, let threadID = selectedThreadID else { return false }
        do {
            let result = try await client.rpc("thread.rename", params: [
                "instance_id": instanceID, "epoch": epoch,
                "thread_id": threadID, "title": title,
            ])
            guard result["outcome"] as? String == "requested" else { throw GatewayFailure.invalidResponse }
            try await loadThreads()
            delivery = "Session renamed in desktop Zed."
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }

    private func clearUnexposedSelection() {
        // Clear first so the selection observer cannot save photos for a retired thread.
        attachments = []
        contextPaths = []
        attachmentError = nil
        selectedThreadID = nil
    }

    func unexposeSelectedThread() async -> Bool {
        guard capabilities.contains("thread.unexpose"), let client, let instanceID, let epoch,
              let threadID = selectedThreadID else { return false }
        let scope = operationScope
        let current = generation
        do {
            let result = try await client.rpc("thread.unexpose", params: [
                "instance_id": instanceID, "epoch": epoch, "thread_id": threadID,
            ])
            guard result["outcome"] as? String == "unexposed" else { throw GatewayFailure.invalidResponse }
            guard current == generation else { return false }
            if let key = fileScope(threadID) { storedFiles.removeValue(forKey: key) }
            if selectedThreadID == threadID { cacheTask?.cancel(); cacheTask = nil }
            if let profile, let targetID {
                await ConversationCache.shared.remove(gatewayID: profile.gatewayID, targetID: targetID, threadID: threadID)
                guard scope == operationScope else { return false }
                cachedConversations.removeAll { $0.threadID == threadID }
                UserDefaults.standard.removeObject(forKey: selectedThreadKey(profile, targetID: targetID))
            }
            guard scope == operationScope else { return false }
            clearUnexposedSelection()
            snapshot = nil
            lastSnapshotAt = nil
            controlsIssue = ""
            liveActivity = .ready
            commands = []
            try await loadThreads()
            guard generation == current, selectedThreadID == nil else { return false }
            delivery = "Remote exposure stopped. The Agent thread remains open in desktop Zed."
            issue = ""
            return true
        } catch {
            guard current == generation, selectedThreadID == nil || selectedThreadID == threadID else { return false }
            issue = error.localizedDescription
            return false
        }
    }

    private func loadSnapshot(_ id: String, refreshAuxiliary: Bool = true,
                              prefetched: [String: Any]? = nil) async throws {
        guard let client else { return }
        let scope = operationScope
        var params: [String: Any] = ["thread_id": id, "tail_entry_count": 24]
        if capabilities.contains("thread.tool_output") { params["compact_tools"] = true }
        if let old = snapshot, old.threadID == id {
            params["tail_entry_count"] = 16
            if capabilities.contains("thread.snapshot.delta"),
               old.instanceID == instanceID, old.epoch == epoch {
                params["instance_id"] = old.instanceID
                params["epoch"] = old.epoch
                params["after_sequence"] = old.lastSequence
                params["entry_start_index"] = old.entryStartIndex
                params["entry_end_index"] = old.entryStartIndex + old.entries.count
            }
        }
        let result: [String: Any]
        if let prefetched { result = prefetched }
        else { result = try await client.rpc("thread.snapshot", params: params) }
        guard scope == operationScope else { return }
        try checkIdentity(result)
        guard result["thread_id"] as? String == id,
              let entries = result["entries_markdown"] as? [String],
              let sequence = result["last_sequence"] as? Int else { throw GatewayFailure.invalidResponse }
        guard selectedThreadID == id else { return }
        // A slower poll must not overwrite a newer streamed snapshot.
        if let old = snapshot, old.threadID == id, sequence < old.lastSequence { return }
        let pageStart = result["entry_start_index"] as? Int ?? 0
        let pageEnd = result["entry_end_index"] as? Int ?? pageStart + entries.count
        let totalEntries = result["total_entries"] as? Int ?? pageEnd
        guard pageStart >= 0, pageEnd == pageStart + entries.count, totalEntries >= pageEnd else {
            throw GatewayFailure.invalidResponse
        }
        if entries.isEmpty && totalEntries > 0 && result["delta"] as? Bool != true {
            throw GatewayFailure.invalidResponse
        }
        var mergedEntries = entries
        let pageMeta = NativeEntryMeta.page(result["entries_meta"], count: entries.count)
        var mergedMeta = pageMeta
        var mergedStart = pageStart
        let delta = result["delta"] as? Bool == true
        if delta, snapshot?.threadID != id { throw GatewayFailure.invalidResponse }
        if delta, let old = snapshot, old.threadID == id,
           pageStart >= old.entryStartIndex,
           pageStart <= old.entryStartIndex + old.entries.count {
            if entries.isEmpty && pageStart == old.entryStartIndex + old.entries.count {
                mergedEntries = old.entries
                mergedMeta = old.entryMeta.count == old.entries.count ? old.entryMeta : Array(repeating: nil, count: old.entries.count)
            } else {
                mergedEntries = Array(old.entries.prefix(pageStart - old.entryStartIndex)) + entries
                let previous = old.entryMeta.count == old.entries.count ? old.entryMeta : Array(repeating: nil, count: old.entries.count)
                mergedMeta = Array(previous.prefix(pageStart - old.entryStartIndex)) + pageMeta
            }
            mergedStart = old.entryStartIndex
        } else if delta {
            throw GatewayFailure.native("RESYNC_REQUIRED")
        }
        if snapshot?.threadID != id && mergedEntries.count > 24 {
            mergedStart += mergedEntries.count - 24
            mergedMeta = Array(mergedMeta.suffix(24))
            mergedEntries = Array(mergedEntries.suffix(24))
        }
        let childApprovalRows = (result["subagents"] as? [[String: Any]] ?? []).flatMap { child in
            child["pending_approvals"] as? [[String: Any]] ?? []
        }
        let approvalRows = (result["pending_approvals"] as? [[String: Any]] ?? []) + childApprovalRows
        let approvals = approvalRows.compactMap { row -> NativeApproval? in
            guard let approvalID = row["approval_id"] as? String else { return nil }
            let permissionOptions = row["permission_options"] as? [String: Any]
            let decisions = (permissionOptions?["decisions"] as? [[String: Any]] ?? []).compactMap { decision -> NativeApprovalDecision? in
                guard let optionID = decision["option_id"] as? String else { return nil }
                return NativeApprovalDecision(
                    optionID: optionID,
                    label: decision["label"] as? String ?? "Choose",
                    optionKind: decision["option_kind"] as? String ?? "unknown",
                    choiceIndex: decision["choice_index"] as? Int,
                    selectedPatternIndices: decision["selected_pattern_indices"] as? [Int] ?? [],
                    action: decision["action"] as? String
                )
            }
            return NativeApproval(id: approvalID,
                                  turnID: row["turn_id"] as? Int,
                                  toolName: row["tool_name"] as? String ?? "Zed tool",
                                  display: row["display"] as? String ?? "Permission requested",
                                  rawInput: Self.jsonText(row["raw_input"]),
                                  detailsTruncated: row["details_truncated"] as? Bool ?? true,
                                  canApproveOnce: row["can_approve_once"] as? Bool ?? false,
                                  canDenyOnce: row["can_deny_once"] as? Bool ?? false,
                                  subagentID: row["subagent_id"] as? String,
                                  authorizationKind: row["authorization_kind"] as? String ?? "permission_grant",
                                  decisions: decisions)
        }
        let rewindPoints = (result["rewind_points"] as? [[String: Any]] ?? []).compactMap { row -> NativeRewindPoint? in
            guard let clientID = row["client_user_message_id"] as? String,
                  let entryIndex = row["entry_index"] as? Int else { return nil }
            return NativeRewindPoint(id: clientID, entryIndex: entryIndex,
                                     entriesRemoved: row["entries_removed"] as? Int ?? 0)
        }
        let subagents = (result["subagents"] as? [[String: Any]] ?? []).compactMap { row -> NativeSubagent? in
            guard let id = row["session_id"] as? String else { return nil }
            return NativeSubagent(id: id, title: row["title"] as? String ?? row["label"] as? String ?? "Parallel agent",
                                  status: row["status"] as? String ?? "Unknown",
                                  currentTurnID: row["current_turn_id"] as? Int,
                                  entries: row["entries_markdown"] as? [String] ?? [], entryStartIndex: row["entry_start_index"] as? Int ?? 0, totalEntries: row["total_entries"] as? Int ?? 0, entriesTruncated: row["entries_truncated"] as? Bool ?? false)
        }
        lastChildSnapshot = Date()
        var seenChildren = Set<String>()
        let uniqueSubagents = subagents.reversed().filter { seenChildren.insert($0.id).inserted }.reversed().map { child -> NativeSubagent in
            var child = child
            if let history = childHistory[child.id], history.scope == operationScope, history.end >= child.entryStartIndex && history.start <= child.entryStartIndex && history.end <= child.totalEntries {
                child = NativeSubagent(id: child.id, title: child.title, status: child.status, currentTurnID: child.currentTurnID, entries: Array(history.entries.prefix(child.entryStartIndex - history.start)) + child.entries, entryStartIndex: history.start, totalEntries: child.totalEntries, entriesTruncated: history.start > 0)
            }
            childHistory[child.id] = (operationScope, child.entryStartIndex, child.entryStartIndex + child.entries.count, child.entries)
            return child
        }
        let nativeTitle = result["title"] as? String
        let title = nativeTitle.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? (snapshot?.threadID == id ? snapshot?.title : nil)
            ?? threads.first(where: { $0.id == id })?.title ?? "Untitled Agent thread"
        let nativeStatus = result["status"] as? String ?? "Unknown"
        let nativeTurnID = result["current_turn_id"] as? Int
        let nextActivity = NativeAgentActivity(result["activity"], status: nativeStatus, currentTurnID: nativeTurnID)
        if liveActivity != nextActivity { liveActivity = nextActivity }
        if let index = threads.firstIndex(where: { $0.id == id }), threads[index].activity != nextActivity {
            threads[index].activity = nextActivity
        }
        let nextSnapshot = ThreadSnapshot(threadID: id,
                                  title: title,
                                  status: nativeStatus,
                                  currentTurnID: nativeTurnID,
                                  instanceID: instanceID ?? "", epoch: epoch ?? "",
                                  lastSequence: sequence, entries: mergedEntries,
                                  entryStartIndex: mergedStart, totalEntries: totalEntries,
                                  hasOlderEntries: mergedStart > 0,
                                  activityEntries: delta ? mergedEntries : (result["activity_entries_markdown"] as? [String] ?? entries),
                                  truncated: result["truncated"] as? Bool ?? false,
                                  activityTruncated: delta ? mergedStart > 0 : (result["activity_truncated"] as? Bool ?? false),
                                  pendingApprovals: approvals, rewindPoints: rewindPoints, subagents: uniqueSubagents,
                                  agentError: NativeAgentError(snapshot: result), entryMeta: mergedMeta)
        observeBenchmark(nextSnapshot)
        let snapshotChanged = snapshot != nextSnapshot
        if snapshotChanged {
            snapshot = nextSnapshot
            scheduleCacheSave()
        }
        if snapshotChanged || Date().timeIntervalSince(lastSnapshotAt ?? .distantPast) >= 5 {
            lastSnapshotAt = Date()
        }
        if let profile, let targetID, let instanceID, let epoch {
            let useLegacyAlerts = noticeInboxSupported == false
            ApprovalNotifications.shared.update(gateway: profile.gatewayID, target: targetID,
                instance: instanceID, epoch: epoch, thread: id,
                approvals: useLegacyAlerts ? approvals : [], allowActions: useLegacyAlerts && capabilities.contains("approval.respond"),
                activity: liveActivity, turnID: nativeTurnID, agentError: useLegacyAlerts ? snapshot?.agentError : nil)
        }
        if let profile, let targetID {
            LockScreenProgress.shared.receive(profile: profile, target: targetID, snapshot: nextSnapshot,
                activity: nextActivity, input: !elicitations.isEmpty)
        }
        lastFastSnapshot = Date()
        if refreshAuxiliary {
            do {
                try await loadAuxiliaryState(id)
                guard scope == operationScope else { return }
                lastAuxiliaryRefresh = Date()
                controlsIssue = ""
            } catch let error as CancellationError { throw error }
            catch {
                if scope == operationScope { controlsIssue = error.localizedDescription }
            }
        }
    }

    private func notifyTurnEvents(_ events: [[String: Any]], threadID: String) {
        guard noticeInboxSupported == false, let profile, let targetID, let instanceID, let epoch else { return }
        ApprovalNotifications.shared.notifyTurnEvents(gateway: profile.gatewayID, target: targetID,
            instance: instanceID, epoch: epoch, thread: threadID, events: events)
    }

    private func applyEventActivity(_ events: [[String: Any]]) {
        guard let row = events.reversed().compactMap({ $0["activity"] as? [String: Any] }).first else { return }
        let nextActivity = NativeAgentActivity(row, status: snapshot?.status ?? "Unknown", currentTurnID: snapshot?.currentTurnID)
        if liveActivity != nextActivity { liveActivity = nextActivity }
        if let id = selectedThreadID, let index = threads.firstIndex(where: { $0.id == id }),
           threads[index].activity != nextActivity {
            threads[index].activity = nextActivity
        }
    }

    private func loadAuxiliaryState(_ id: String) async throws {
        if Date().timeIntervalSince(lastCommandsRefresh) >= 5 { try await loadCommands(id) }
        guard let client, id == selectedThreadID else { return }
        let scope = operationScope
        let base: [String: Any] = ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": id]
        if capabilities.contains("thread.elicitations") {
            let result = try await client.rpc("thread.elicitations", params: base)
            guard scope == operationScope else { return }
            let rows = result["elicitations"] as? [[String: Any]] ?? []
            inputResolutions = Self.resolvedInputs(rows)
            elicitations = rows.compactMap(Self.decodeElicitation)
            if noticeInboxSupported == false, let profile, let targetID, let instanceID, let epoch {
                ApprovalNotifications.shared.notifyInputs(gateway: profile.gatewayID, target: targetID,
                    instance: instanceID, epoch: epoch, thread: id, inputIDs: elicitations.map(\.id))
            }
        } else { elicitations = [] }
        if capabilities.contains("thread.queue") {
            try await loadQueue(id)
            guard scope == operationScope else { return }
        } else { queuedMessages = [] }
        if capabilities.contains("thread.edit_review"), threads.first(where: { $0.id == id })?.isExternalACP != true {
            let reviewedSnapshot = snapshot
            let result = try await client.rpc("thread.edit_review", params: base)
            guard scope == operationScope else { return }
            if result["pending"] as? Bool == true || result["undo_token"] is String, let reviewedSnapshot, reviewedSnapshot.threadID == id {
                editReview = NativeEditReview(undoToken: result["undo_token"] as? String, threadID: id, instanceID: reviewedSnapshot.instanceID,
                    epoch: reviewedSnapshot.epoch, sequence: reviewedSnapshot.lastSequence,
                    changedFiles: result["changed_files"] as? Int ?? 0,
                    linesAdded: result["lines_added"] as? Int ?? 0, linesRemoved: result["lines_removed"] as? Int ?? 0)
            } else { editReview = nil }
        } else { editReview = nil }
        if capabilities.contains("thread.settings") {
            let version = settingsVersion
            let result = try await client.rpc("thread.settings", params: base)
            guard scope == operationScope, version == settingsVersion, !updatingModel,
                  result["thread_id"] as? String == id else { return }
            supportsImages = result["supports_images"] as? Bool
            threadSettings = NativeThreadSettings.parse(result)
        } else { threadSettings = nil }
    }


    @Published private(set) var inputResolutions: [String: String] = [:]

    static func resolvedInputs(_ rows: [[String: Any]]) -> [String: String] {
        var result: [String: String] = [:]
        for row in rows {
            guard let id = row["elicitation_id"] as? String, let status = row["status"] as? String else { continue }
            switch status {
            case "accepted": result[id] = "Answer submitted"
            case "completed": result[id] = "Request completed"
            case "declined": result[id] = "Request declined"
            case "canceled": result[id] = "Input canceled"
            default: break
            }
        }
        return result
    }

    private static func decodeElicitation(_ row: [String: Any]) -> NativeElicitation? {
        guard row["status"] as? String == "pending",
              let elicitationID = row["elicitation_id"] as? String,
              let request = row["request"] as? [String: Any] else { return nil }
        let schema = request["requestedSchema"] as? [String: Any]
        let required = Set(schema?["required"] as? [String] ?? [])
        let properties = schema?["properties"] as? [String: [String: Any]] ?? [:]
        var fields: [NativeElicitationField] = []
        for (name, value) in properties {
            let oneOfRows = value["oneOf"] as? [[String: Any]] ?? []
            let oneOf = oneOfRows.compactMap { $0["const"].map(String.init(describing:)) }
            let items = value["items"] as? [String: Any]
            let itemRows = items?["oneOf"] as? [[String: Any]] ?? []
            let itemOneOf = itemRows.compactMap { $0["const"].map(String.init(describing:)) }
            let directChoices = (value["enum"] as? [Any] ?? []).map(String.init(describing:))
            let itemChoices = (items?["enum"] as? [Any] ?? []).map(String.init(describing:))
            fields.append(NativeElicitationField(id: name, title: value["title"] as? String ?? name,
                                                  type: value["type"] as? String ?? "string",
                                                  required: required.contains(name),
                                                  choices: directChoices + oneOf + itemChoices + itemOneOf,
                                                  defaultValue: Self.formDefault(value["default"], type: value["type"] as? String),
                                                  minimum: value["minimum"] as? Double, maximum: value["maximum"] as? Double,
                                                  minLength: value["minLength"] as? Int, maxLength: value["maxLength"] as? Int))
        }
        fields.sort { $0.id < $1.id }
        return NativeElicitation(id: elicitationID,
                                 message: request["message"] as? String ?? "Agent needs more information",
                                 url: request["url"] as? String, fields: fields)
    }

    private static func formDefault(_ value: Any?, type: String?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if type == "array", let data = try? JSONSerialization.data(withJSONObject: value), let text = String(data: data, encoding: .utf8) { return text }
        if type == "boolean", let bool = value as? Bool { return bool ? "true" : "false" }
        return String(describing: value)
    }

    func respondToElicitation(_ elicitation: NativeElicitation, action: String, content: [String: Any] = [:]) async {
        guard state == .live, capabilities.contains("elicitation.respond"), !isRespondingToElicitation(elicitation.id),
              let client, let threadID = selectedThreadID, elicitations.contains(where: { $0.id == elicitation.id }) else { return }
        let scope = operationScope
        let key = (scope + [elicitation.id]).joined(separator: "\n")
        resolvingElicitations.insert(key)
        defer { resolvingElicitations.remove(key) }
        do {
            let result = try await client.rpc("elicitation.respond", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID,
                "elicitation_id": elicitation.id, "action": action, "content": content,
            ])
            guard scope == operationScope else { return }
            guard result["outcome"] as? String == "resolved" else { throw GatewayFailure.invalidResponse }
            try await loadAuxiliaryState(threadID)
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    private func loadQueue(_ id: String) async throws {
        guard let client, id == selectedThreadID else { return }
        let scope = operationScope
        let read = UUID()
        queueRead = read
        let result = try await client.rpc("thread.queue", params: [
            "instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": id
        ])
        guard read == queueRead, scope == operationScope else { return }
        guard result["thread_id"] as? String == id,
              let rows = result["entries"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
        let entries = rows.compactMap(NativeQueueEntry.init)
        guard entries.count == rows.count, Set(entries.map(\.id)).count == rows.count else {
            throw GatewayFailure.invalidResponse
        }
        let visible = Set(entries.compactMap(\.originalRequestID))
        queuedDrafts.removeAll { $0.threadID == id && !visible.contains($0.id) }
        queuedMessages = entries
    }

    enum QueueAction {
        case prioritize(NativeQueueEntry, [NativeQueueEntry])
        case edit(NativeQueueEntry)
        case remove(NativeQueueEntry)
        case clear([NativeQueueEntry])
    }

    func updateQueue(_ action: QueueAction, scope: [String]) async -> String? {
        guard scope == operationScope, state == .live, !readOnly, !changingQueue,
              let client, let threadID = selectedThreadID, let instanceID, let epoch else {
            return "Reconnect and review the queue again."
        }
        var params: [String: Any] = ["instance_id": instanceID, "epoch": epoch, "thread_id": threadID]
        let method: String
        let expected: String
        var restoreText: String?
        switch action {
        case .prioritize(let entry, let reviewed):
            guard reviewed == queuedMessages, entry.canRunNext(in: reviewed),
                  let handle = entry.queueEntryID, let original = entry.originalRequestID else {
                return "The queue changed. Review it again before moving this message."
            }
            method = "thread.queue.prioritize"
            expected = "prioritized"
            params["original_request_id"] = original
            params["queue_entry_id"] = handle
            params["expected_queue_entry_ids"] = reviewed.compactMap(\.queueEntryID)
        case .remove(let entry), .edit(let entry):
            if case .edit = action {
                guard let text = editableMessage(entry) else { return "Review this queue and your current draft first." }
                restoreText = text
            }
            guard queuedMessages.contains(entry), let handle = entry.queueEntryID,
                  let original = entry.originalRequestID else { return "This message left the queue." }
            method = "thread.queue.remove"
            expected = "removed"
            params["original_request_id"] = original
            params["queue_entry_id"] = handle
        case .clear(let reviewed):
            let handles = reviewed.compactMap(\.queueEntryID)
            guard !reviewed.isEmpty, reviewed == queuedMessages, handles.count == reviewed.count else {
                return "The queue changed. Review it again before clearing."
            }
            method = "thread.queue.clear"
            expected = "cleared"
            params["expected_queue_entry_ids"] = handles
        }
        guard capabilities.contains(method) else { return "This queue action is unavailable." }
        let token = UUID()
        queueChange = token
        changingQueue = true
        queueRead = UUID()
        defer { if queueChange == token { changingQueue = false; queueChange = nil } }
        var feedback: String?
        do {
            let result = try await client.rpc(method, params: params)
            if result["outcome"] as? String != expected {
                feedback = "Queue change unconfirmed. Review the latest messages."
            }
        } catch {
            feedback = "Couldn’t confirm the queue change. Review the latest messages."
        }
        guard scope == operationScope else { return nil }
        if feedback == nil, let restoreText {
            guard draft.isEmpty, attachments.isEmpty, contextPaths.isEmpty else {
                return "Message removed. Your newer draft was left intact."
            }
            draft = restoreText
            delivery = "Removed from the queue. Review your edited message before sending."
        }
        do { try await loadQueue(threadID) }
        catch { return "Queue unavailable. Reconnect to check the current messages." }
        return feedback
    }

    func resolveEditReview(_ review: NativeEditReview, action: String) async {
        guard state == .live, let client, capabilities.contains("thread.edit_review.respond"),
              review == editReview, selectedThreadID == review.threadID, review.matches(snapshot) else { return }
        let scope = operationScope
        do {
            var params: [String: Any] = [
                "instance_id": review.instanceID, "epoch": review.epoch, "thread_id": review.threadID,
                "action": action, "expected_last_sequence": review.sequence,
            ]
            if action == "undo_reject" { params["undo_token"] = review.undoToken }
            _ = try await client.rpc("thread.edit_review.respond", params: params)
            if scope == operationScope { try await loadAuxiliaryState(review.threadID) }
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    func rewind(to point: NativeRewindPoint) async {
        guard let client, let threadID = selectedThreadID else { return }
        do {
            _ = try await client.rpc("thread.rewind", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID,
                "client_user_message_id": point.id, "expected_last_sequence": snapshot?.lastSequence ?? 0,
            ])
            snapshot = nil
            try await loadSnapshot(threadID)
        } catch { issue = error.localizedDescription }
    }

    private var lastChildSnapshot = Date.distantPast
    private var childHistory: [String: (scope: [String], start: Int, end: Int, entries: [String])] = [:]
    @Published private(set) var loadingChildHistory = false

    func loadEarlierSubagent(_ childID: String) async {
        guard !loadingChildHistory, let client, let threadID = selectedThreadID,
              let child = snapshot?.subagents.first(where: { $0.id == childID }), child.entryStartIndex > 0 else { return }
        let scope = operationScope
        loadingChildHistory = true
        defer { loadingChildHistory = false }
        do {
            let result = try await client.rpc("thread.history", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID, "subagent_id": childID, "before_entry_index": child.entryStartIndex])
            guard scope == operationScope, result["thread_id"] as? String == threadID, result["subagent_id"] as? String == childID,
                  let start = result["entry_start_index"] as? Int, let end = result["entry_end_index"] as? Int,
                  let entries = result["entries_markdown"] as? [String], start >= 0, end == child.entryStartIndex, start + entries.count == end else { return }
            childHistory[childID] = (scope, start, child.entryStartIndex + child.entries.count, entries + child.entries)
            try await loadSnapshot(threadID)
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    func cancelSubagent(_ subagent: NativeSubagent) async {
        guard let client, let threadID = selectedThreadID, let turnID = subagent.currentTurnID else { return }
        do {
            _ = try await client.rpc("subagent.cancel", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID,
                "subagent_id": subagent.id, "turn_id": turnID,
            ])
            try await loadSnapshot(threadID)
        } catch { issue = error.localizedDescription }
    }

    @Published private(set) var updatingModel = false

    private var settingsVersion = UUID()

    var settingsUnavailable: String? {
        if readOnly { return "This device has view-only access." }
        if state != .live || snapshot?.threadID != selectedThreadID { return "Reconnect to change settings." }
        if !capabilities.contains("thread.settings.update") { return "Enable allow_agent_settings in ZedLink on your desktop to make changes." }
        if snapshot?.status != "Idle" { return "You can change settings when this turn finishes." }
        return nil
    }

    func updateAgentSettings(selection: (ModelSelector, ModelSelector.Choice)? = nil,
                             profileID: String? = nil, thinking: Bool? = nil) async {
        guard settingsUnavailable == nil, !updatingModel, let client, let threadID = selectedThreadID,
              let settings = threadSettings else { return }
        var params: [String: Any] = ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID]
        if let (selector, choice) = selection {
            guard settings.selectors.contains(selector), selector.editable, selector.choices.contains(choice),
                  selector.current != choice.id else { return }
            if let revision = selector.revision {
                params["selector_revision"] = revision
                params["selector_id"] = selector.id
                params["value_id"] = choice.id
            } else {
                guard !settings.external, selector.category == .model, let provider = choice.group else { return }
                params["provider_id"] = provider
                params["model_id"] = String(choice.id.dropFirst(provider.count + 1))
            }
        } else if let profileID, !settings.external, settings.profiles.contains(where: { $0.id == profileID }) {
            params["profile_id"] = profileID
        } else if let thinking, !settings.external, settings.thinkingSupported && settings.thinkingCanDisable {
            params["thinking_enabled"] = thinking
        } else { return }
        updatingModel = true
        settingsVersion = UUID()
        let version = settingsVersion
        defer {
            if version == settingsVersion {
                updatingModel = false
                settingsVersion = UUID()
            }
        }
        let scope = operationScope
        do {
            let result = try await client.rpc("thread.settings.update", params: params)
            guard scope == operationScope else { return }
            guard result["thread_id"] as? String == threadID else { throw GatewayFailure.invalidResponse }
            supportsImages = result["supports_images"] as? Bool
            threadSettings = NativeThreadSettings.parse(result)
            controlsIssue = ""
        } catch {
            guard scope == operationScope else { return }
            issue = error.localizedDescription
            settingsVersion = UUID()
            updatingModel = false
            await refreshSessionControls()
        }
    }

    func loadProjectContext(page: WorkspacePage? = nil, backgroundRefresh: Bool = false) async {
        guard let client, let threadID = selectedThreadID else { return }
        guard !backgroundRefresh || !workspaceLoading else { return }
        let request = UUID(); workspaceRequest = request; workspaceLoading = !backgroundRefresh
        defer { if workspaceRequest == request { workspaceLoading = false } }
        let scope = (profile?.id, targetID, instanceID, epoch, threadID)
        func current() -> Bool {
            workspaceRequest == request && !Task.isCancelled && scope.0 == profile?.id && scope.1 == targetID && scope.2 == instanceID && scope.3 == epoch && scope.4 == selectedThreadID
        }
        do {
            let info = try await client.rpc("instance.info")
            guard current() else { return }
            try checkIdentity(info)
            capabilities = Set(info["capabilities"] as? [String] ?? [])
            let base: [String: Any] = ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID]
            if page == nil || page == .files {
                if capabilities.contains("project.files") {
                    let result = try await client.rpc("project.files", params: base)
                    guard current() else { return }
                    projectFilesTruncated = result["truncated"] as? Bool ?? false
                    projectFiles = (result["entries"] as? [[String: Any]] ?? []).compactMap { row in
                        guard let path = row["path"] as? String else { return nil }
                        return NativeProjectFile(id: path, kind: row["kind"] as? String ?? "file", size: row["size"] as? Int)
                    }
                }
            }
            if page == nil || page == .changes {
                if capabilities.contains("changes.snapshot") {
                    let result = try await client.rpc("changes.snapshot", params: base)
                    guard current() else { return }
                    let revision = (result["repository"] as? [String: Any])?["revision"] as? String
                    if revision != changesRevision { diffContent = "" }
                    changesRevision = revision
                    changesBranch = (result["repository"] as? [String: Any])?["branch"] as? String ?? ""
                    changes = (result["entries"] as? [[String: Any]] ?? []).compactMap { row in
                        guard let path = row["path"] as? String else { return nil }
                        return NativeChange(id: path, status: row["status"] as? String ?? "changed", staging: row["staging"] as? String ?? "unstaged")
                    }
                }
            }
            if page == nil || page == .terminal {
                if capabilities.contains("terminal.list") {
                    let result = try await client.rpc("terminal.list", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? ""])
                    guard current() else { return }
                    terminals = (result["terminals"] as? [[String: Any]] ?? []).compactMap(Self.decodeTerminal)
                    let prefix = Array(terminalInputScope.prefix(4))
                    let liveIDs = Set(terminals.map(\.id))
                    terminalDrafts = terminalDrafts.filter { key, _ in
                        key.count == 5 && key.starts(with: prefix) && liveIDs.contains(key[4])
                    }
                    if terminalSnapshot == nil {
                        if let saved = savedTerminalID, let terminal = terminals.first(where: { $0.id == saved }) {
                            await loadTerminal(terminal)
                        }
                    }
                    if let selected = terminalSnapshot?.terminal.id, !terminals.contains(where: { $0.id == selected }) {
                        terminalSnapshot = nil
                    }
                } else {
                    terminals = []
                    terminalSnapshot = nil
                }
            }
            if page == nil || page == .terminal {
                if capabilities.contains("task.catalog") {
                    let result = try await client.rpc("task.catalog", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? ""])
                    guard current() else { return }
                    configuredTasks = (result["tasks"] as? [[String: Any]] ?? []).compactMap { row in
                        guard let id = row["task_id"] as? String, let label = row["label"] as? String else { return nil }
                        return NativeConfiguredTask(id: id, label: label, source: row["source"] as? String ?? "project")
                    }
                } else { configuredTasks = [] }
            }
            if page == nil || page == .debug {
                if capabilities.contains("debugger.catalog") {
                    let result = try await client.rpc("debugger.catalog", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? ""])
                    guard current() else { return }
                    debuggerCatalog = (result["scenarios"] as? [[String: Any]] ?? []).compactMap { row in
                        guard let id = row["scenario_id"] as? String, let label = row["label"] as? String else { return nil }
                        return NativeDebugScenario(id: id, label: label, adapter: row["adapter"] as? String ?? "DAP", source: row["source"] as? String ?? "project")
                    }
                } else { debuggerCatalog = [] }
            }
            if page == nil || page == .debug {
                if capabilities.contains("debugger.snapshot") {
                    let result = try await client.rpc("debugger.snapshot", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? ""])
                    guard current() else { return }
                    debuggerSessions = (result["sessions"] as? [[String: Any]] ?? []).compactMap(Self.decodeDebuggerSession)
                    debuggerUpdatedAt = Date()
                } else { debuggerSessions = []; debuggerUpdatedAt = nil }
            }
        } catch { if current() { issue = error.localizedDescription } }
    }

    func runConfiguredTask(_ task: NativeConfiguredTask) async {
        guard state == .live, let client, capabilities.contains("task.run") else { return }
        let scope = operationScope
        do {
            _ = try await client.rpc("task.run", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "task_id": task.id,
            ], requestID: UUID().uuidString)
            try? await Task.sleep(for: .milliseconds(250))
            guard scope == operationScope else { return }
            await loadProjectContext(page: .terminal)
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    func controlDebugger(_ session: NativeDebuggerSession, action: String, thread: NativeDebuggerThread? = nil) async {
        guard state == .live, let client, capabilities.contains("debugger.control") else { return }
        var params: [String: Any] = [
            "instance_id": instanceID ?? "", "epoch": epoch ?? "", "session_id": session.id, "action": action,
        ]
        if let thread { params["thread_id"] = thread.id }
        let scope = operationScope
        do {
            _ = try await client.rpc("debugger.control", params: params, requestID: UUID().uuidString)
            try? await Task.sleep(for: .milliseconds(180))
            guard scope == operationScope else { return }
            await loadProjectContext(page: .debug)
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    func launchDebugger(_ scenario: NativeDebugScenario) async {
        guard state == .live, let client, capabilities.contains("debugger.launch") else { return }
        let scope = operationScope
        do {
            _ = try await client.rpc("debugger.launch", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "scenario_id": scenario.id,
            ], requestID: UUID().uuidString)
            try? await Task.sleep(for: .milliseconds(350))
            guard scope == operationScope else { return }
            await loadProjectContext(page: .debug)
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    private static func decodeDebuggerSession(_ row: [String: Any]) -> NativeDebuggerSession? {
        guard let id = row["session_id"] as? String else { return nil }
        let capabilities = row["capabilities"] as? [String: Any]
        let threads = (row["threads"] as? [[String: Any]] ?? []).compactMap { thread -> NativeDebuggerThread? in
            guard let id = thread["thread_id"] as? Int else { return nil }
            return NativeDebuggerThread(id: id, name: thread["name"] as? String ?? "Thread \(id)", status: thread["status"] as? String ?? "unknown")
        }
        return NativeDebuggerSession(id: id, label: row["label"] as? String ?? "Debugger",
                                     adapter: row["adapter"] as? String ?? "DAP",
                                     terminated: row["terminated"] as? Bool ?? false,
                                     canRestart: capabilities?["restart"] as? Bool ?? false,
                                     canStepBack: capabilities?["step_back"] as? Bool ?? false, threads: threads)
    }

    func transferClipboard(_ text: String? = nil) async -> String? {
        let method = text == nil ? "clipboard.read" : "clipboard.write"
        guard let client, capabilities.contains(method), let selectedThreadID else {
            issue = "Enable Remote Clipboard in desktop ZedLink settings."; return nil
        }
        let scope = operationScope
        var params: [String: Any] = ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": selectedThreadID]
        if let text { guard text.utf8.count <= 65536, !text.contains("\0") else { issue = "Clipboard exceeds 64 KiB or contains a null character."; return nil }; params["text"] = text }
        do {
            let result = try await client.rpc(method, params: params)
            guard scope == operationScope else { return nil }
            if text != nil { return text }
            guard let value = result["text"] as? String, value.utf8.count <= 65536 else { throw GatewayFailure.invalidResponse }
            return value
        } catch { issue = error.localizedDescription; return nil }
    }

    @Published private var requestedTerminalID: String?
    private var terminalRead = UUID()
    // Terminal drafts can contain secrets. Never write new drafts to defaults.
    var terminalDrafts: [[String]: String] = [:]
    @Published var terminalHistory: [[String]: [String]] = [:]
    func rememberTerminalCommand(_ command: String, scope: [String]) {
        guard scope == terminalInputScope, !command.isEmpty, command.utf8.count <= TerminalSubmission.limit,
              !TerminalSubmission.requiresReview(command) else { return }
        let prior = terminalHistory[scope, default: []].filter { $0 != command }
        terminalHistory[scope] = [command] + Array(prior.prefix(11))
    }
    var terminalInputScope: [String] {
        [profile?.id.uuidString ?? "", targetID ?? "", instanceID ?? "", epoch ?? "", terminalSnapshot?.terminal.id ?? ""]
    }
    var savedTerminalID: String? {
        UserDefaults.standard.string(forKey: "zedlink.terminal." + terminalInputScope.prefix(4).joined(separator: "."))
    }
    var canSendTerminalInput: Bool {
        state == .live && !readOnly && !creatingTerminal && terminalSnapshot != nil &&
            requestedTerminalID == terminalSnapshot?.terminal.id && capabilities.contains("terminal.input")
    }
    private var requestedTerminalSize: (id: String, columns: Int, rows: Int)?
    private var terminalCreationScope: [String] {
        [profile?.id.uuidString ?? "", targetID ?? "", instanceID ?? "", epoch ?? "", selectedThreadID ?? ""]
    }

    func createTerminal() async {
        guard state == .live, !creatingTerminal, capabilities.contains("terminal.create"),
              let client, let threadID = selectedThreadID else { return }
        let scope = terminalCreationScope
        let receiptKey = "zedlink.terminalCreate.\(scope.joined(separator: "."))"
        let requestID = UserDefaults.standard.string(forKey: receiptKey) ?? UUID().uuidString
        UserDefaults.standard.set(requestID, forKey: receiptKey)
        creatingTerminal = true
        defer { creatingTerminal = false }
        do {
            let params: [String: Any] = ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID]
            for _ in 0..<10 {
                guard scope == terminalCreationScope,
                      state == .live, capabilities.contains("terminal.create") else { return }
                let result = try await client.rpc("terminal.create", params: params, requestID: requestID)
                guard scope == terminalCreationScope else { return }
                if result["outcome"] as? String == "ready" {
                    guard let row = result["terminal"] as? [String: Any], let terminal = Self.decodeTerminal(row) else { throw GatewayFailure.invalidResponse }
                    terminals.removeAll { $0.id == terminal.id }; terminals.append(terminal)
                    await loadTerminal(terminal)
                    UserDefaults.standard.removeObject(forKey: receiptKey)
                    return
                }
                guard result["outcome"] as? String == "pending" else { throw GatewayFailure.invalidResponse }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            issue = "Terminal is still starting. Tap New terminal again to check the same request."
        } catch is CancellationError { return }
        catch {
            if scope == terminalCreationScope {
                issue = "\(error.localizedDescription) New terminal checks the same request without creating a duplicate."
            }
        }
    }

    func loadTerminal(_ terminal: NativeTerminal, refresh: Bool = false) async {
        if refresh && requestedTerminalID != terminal.id { return }
        guard let client, capabilities.contains("terminal.snapshot") else { return }
        if !refresh { requestedTerminalID = terminal.id }
        let read = UUID()
        terminalRead = read
        let scope = [profile?.id.uuidString ?? "", targetID ?? "", instanceID ?? "", epoch ?? ""]
        do {
            let result = try await client.rpc("terminal.snapshot", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "terminal_id": terminal.id,
            ])
            guard terminalRead == read, requestedTerminalID == terminal.id, scope == [profile?.id.uuidString ?? "", targetID ?? "", instanceID ?? "", epoch ?? ""], terminals.contains(where: { $0.id == terminal.id }) else { return }
            try applyTerminal(result, terminal: terminal)
            if !refresh { UserDefaults.standard.set(terminal.id, forKey: "zedlink.terminal.\(scope.joined(separator: "."))") }
        } catch {
            guard terminalRead == read, scope == Array(terminalInputScope.prefix(4)) else { return }
            if !refresh { requestedTerminalID = terminalSnapshot?.terminal.id }
            if !isCancelledRequest(error) { issue = error.localizedDescription }
        }
    }

    private func applyTerminal(_ result: [String: Any], terminal: NativeTerminal) throws {
        try checkIdentity(result)
        guard let row = result["terminal"] as? [String: Any], let decoded = Self.decodeTerminal(row) else { throw GatewayFailure.invalidResponse }
        let runs = (result["styled_runs"] as? [[String: Any]] ?? []).prefix(2048).compactMap { row -> NativeTerminalRun? in
            guard let text = row["text"] as? String else { return nil }
            let foreground = row["default_foreground"] as? Bool == true ? "" : (row["foreground"] as? String ?? "")
            let background = row["default_background"] as? Bool == true ? "" : (row["background"] as? String ?? "")
            return NativeTerminalRun(text: text, foreground: foreground, background: background,
                                     bold: row["bold"] as? Bool ?? false, italic: row["italic"] as? Bool ?? false,
                                     underline: row["underline"] as? Bool ?? false, dim: row["dim"] as? Bool ?? false)
        }
        guard decoded.id == terminal.id else { throw GatewayFailure.invalidResponse }
        let next = NativeTerminalSnapshot(terminal: decoded, content: result["content"] as? String ?? "", truncated: result["truncated"] as? Bool ?? false, styledRuns: Array(runs))
        if next != terminalSnapshot { terminalSnapshot = next }
    }

    @Published private(set) var terminalStreaming = false
    private var streamOwner: UUID?

    func followTerminal() async {
        guard let client, let instanceID, let epoch, let terminal = terminalSnapshot?.terminal,
              state == .live, !readOnly, capabilities.contains("terminal.snapshot") else { return }
        let scope = terminalInputScope
        let owner = UUID()
        streamOwner = owner
        terminalStreaming = false
        defer {
            if streamOwner == owner { streamOwner = nil; terminalStreaming = false }
        }
        @MainActor func current() -> Bool {
            !Task.isCancelled && streamOwner == owner && terminalInputScope == scope &&
                state == .live && !readOnly && capabilities.contains("terminal.snapshot")
        }
        while current() {
            do {
                let frames = try await client.terminalStream(id: terminal.id, instance: instanceID, epoch: epoch)
                for try await result in frames {
                    guard current() else { return }
                    guard requestedTerminalID == terminal.id else { continue }
                    terminalRead = UUID() // Prevent an earlier HTTPS snapshot from replacing this frame.
                    try applyTerminal(result, terminal: terminal)
                    if !terminalStreaming { terminalStreaming = true }
                }
            } catch GatewayFailure.changedIdentity {
                if current() { issue = GatewayFailure.changedIdentity.localizedDescription }
                return
            } catch {
                guard current() else { return }
            }
            guard current() else { return }
            terminalStreaming = false
            // Older gateways and networks without WebSocket support retain HTTPS reads.
            for _ in 0..<20 {
                guard current() else { return }
                await loadTerminal(terminal, refresh: true)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func resizeTerminal(columns: Int, rows: Int) async {
        guard state == .live, !readOnly, let client, let terminal = terminalSnapshot?.terminal,
              capabilities.contains("terminal.resize") else { return }
        let columns = min(max(columns, 24), 120), rows = min(max(rows, 8), 80)
        if let prior = requestedTerminalSize,
           prior.id == terminal.id, prior.columns == columns, prior.rows == rows { return }
        requestedTerminalSize = (terminal.id, columns, rows)
        let scope = operationScope
        do {
            _ = try await client.rpc("terminal.resize", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "terminal_id": terminal.id,
                "columns": columns, "rows": rows,
            ], requestID: UUID().uuidString)
            guard scope == operationScope, terminalSnapshot?.terminal.id == terminal.id else { return }
            guard !terminalStreaming else { return }
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled, !terminalStreaming { await loadTerminal(terminal, refresh: true) }
        } catch let failure as GatewayFailure {
            if case .native(let code) = failure, code == "UNSUPPORTED_CAPABILITY" {
                capabilities.remove("terminal.resize")
            } else if scope == operationScope { issue = "Could not fit the terminal to this screen: " + failure.localizedDescription }
        } catch { if scope == operationScope { issue = "Could not fit the terminal to this screen: " + error.localizedDescription } }
    }

    @discardableResult
    func sendTerminalInput(_ input: String, expected: [String]) async -> Bool {
        guard terminalInputScope == expected, canSendTerminalInput, let client,
              let terminal = terminalSnapshot?.terminal, !input.isEmpty,
              input.utf8.count <= TerminalSubmission.limit else { return false }
        let scope = operationScope
        do {
            var params: [String: Any] = [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "terminal_id": terminal.id,
                "input": input,
            ]
            if let size = requestedTerminalSize, size.id == terminal.id {
                params["columns"] = size.columns; params["rows"] = size.rows
            }
            let result = try await client.rpc("terminal.input", params: params, requestID: UUID().uuidString)
            guard result["outcome"] as? String == "accepted" else { throw GatewayFailure.invalidResponse }
            guard scope == operationScope, terminalInputScope == expected else { return false }
            if !terminalStreaming { await loadTerminal(terminal, refresh: true) }
            return true
        } catch {
            guard scope == operationScope else { return false }
            issue = "Terminal input failed. Check the terminal before retrying: " + error.localizedDescription
            return false
        }
    }

    func stopTerminalTask() async {
        guard let client, let terminal = terminalSnapshot?.terminal,
              capabilities.contains("task.stop") else { return }
        let scope = operationScope
        do {
            _ = try await client.rpc("task.stop", params: [
                "instance_id": instanceID ?? "", "epoch": epoch ?? "", "terminal_id": terminal.id,
            ], requestID: UUID().uuidString)
            try? await Task.sleep(for: .milliseconds(150))
            guard scope == operationScope else { return }
            await loadProjectContext()
            await loadTerminal(terminal, refresh: true)
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    private static func decodeTerminal(_ row: [String: Any]) -> NativeTerminal? {
        guard let id = row["terminal_id"] as? String else { return nil }
        let task = row["task"] as? [String: Any]
        let status = task?["status"] as? [String: Any]
        return NativeTerminal(id: id, title: row["title"] as? String ?? "Terminal",
                              workingDirectory: row["working_directory"] as? String,
                              taskLabel: task?["label"] as? String, taskState: status?["state"] as? String)
    }

    func loadDirectory(_ path: String) async {
        projectFolderEntries = nil; projectFolderTruncated = false
        guard capabilities.contains("project.directory"), let client, let thread = selectedThreadID else { return }
        let request = UUID(); directoryRequest = request
        let scope = (profile?.id, targetID, instanceID, epoch)
        do {
            let result = try await client.rpc("project.directory", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": thread, "path": path])
            guard request == directoryRequest, thread == selectedThreadID, scope.0 == profile?.id,
                  scope.1 == targetID, scope.2 == instanceID, scope.3 == epoch else { return }
            guard result["directory"] as? String == path, let rows = result["entries"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
            projectFolderEntries = rows.compactMap { row in
                guard let path = row["path"] as? String else { return nil }
                return NativeProjectFile(id: path, kind: row["kind"] as? String ?? "file", size: row["size"] as? Int)
            }
            projectFolderTruncated = result["truncated"] as? Bool ?? false
        } catch { if request == directoryRequest { issue = error.localizedDescription } }
    }

    func pagePreview(_ source: RemoteImage, command: [String: Any]) async throws -> [String: Any] {
        guard case .page(let url) = source.location, LocalPage.accepts(url), source.scope == operationScope,
              state == .live, !readOnly, capabilities.contains("page.preview"),
              let client, let instanceID, let epoch, let selectedThreadID else { throw CancellationError() }
        var params = command
        params["instance_id"] = instanceID
        params["epoch"] = epoch
        params["thread_id"] = selectedThreadID
        params["url"] = url.absoluteString
        params["interactive"] = true
        let response = try await client.rpc("page.preview", params: params)
        try Task.checkCancellation()
        guard source.scope == operationScope, state == .live, !readOnly else { throw CancellationError() }
        return response
    }

    func fetchImage(_ source: RemoteImage, thumbnail: Bool) async throws -> Data {
        let scope = operationScope
        guard scope == source.scope, state == .live, capabilities.contains(source.method),
              let client, let instanceID, let epoch, let selectedThreadID else { throw CancellationError() }
        var params = source.params
        params["instance_id"] = instanceID
        params["epoch"] = epoch
        params["thread_id"] = selectedThreadID
        params["thumbnail"] = thumbnail
        let response = try await client.rpc(source.method, params: params)
        try Task.checkCancellation()
        guard scope == operationScope, state == .live, capabilities.contains(source.method),
              let data = RemoteImage.decode(response) else { throw URLError(.cannotDecodeContentData) }
        return data
    }

    func linkedText(_ file: LinkedProjectFile) async throws -> (String, Bool) {
        guard operationScope == file.scope, state == .live, capabilities.contains("project.file"),
              let client, let instanceID, let epoch, let threadID = selectedThreadID else {
            throw GatewayFailure.invalidResponse
        }
        let result = try await client.rpc("project.file", params: ["instance_id": instanceID,
            "epoch": epoch, "thread_id": threadID, "path": file.path])
        guard file.scope == operationScope, state == .live, result["path"] as? String == file.path,
              let text = result["content"] as? String else { throw GatewayFailure.invalidResponse }
        return (text, result["truncated"] as? Bool ?? false)
    }

    func previewFile(_ path: String) async {
        guard let client, let threadID = selectedThreadID else { return }
        let request = UUID(); previewRequest = request
        let scope = (profile?.id, targetID, instanceID, epoch, threadID)
        previewTitle = path; previewContent = ""; previewReadable = false; previewLoading = true; previewTruncated = false
        do {
            let result = try await client.rpc("project.file", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID, "path": path])
            guard request == previewRequest, scope.0 == profile?.id, scope.1 == targetID,
                  scope.2 == instanceID, scope.3 == epoch, scope.4 == selectedThreadID else { return }
            guard result["path"] as? String == path, let content = result["content"] as? String else {
                throw NSError(domain: "ZedLink", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid file preview"])
            }
            previewRevision = result["revision"] as? String
            previewReadable = true; previewContent = content; previewTruncated = result["truncated"] as? Bool ?? false
            previewLoading = false
        } catch {
            guard request == previewRequest, scope.0 == profile?.id, scope.1 == targetID,
                  scope.2 == instanceID, scope.3 == epoch, scope.4 == selectedThreadID else { return }
            previewLoading = false; previewContent = "File unavailable: " + error.localizedDescription
        }
    }

    func loadDiff() async {
        guard state == .live, capabilities.contains("changes.diff"), let client, let threadID = selectedThreadID, let revision = changesRevision else { return }
        let scope = operationScope; let request = UUID(); diffRequest = request
        diffLoading = true; diffContent = ""; diffTruncated = false
        defer { if request == diffRequest { diffLoading = false } }
        do {
            for _ in 0..<40 {
                try Task.checkCancellation()
                guard scope == operationScope, request == diffRequest, revision == changesRevision else { return }
                let result = try await client.rpc("changes.diff", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID, "revision": revision])
                guard scope == operationScope, request == diffRequest, revision == changesRevision else { return }
                guard result["revision"] as? String == revision else { throw GatewayFailure.invalidResponse }
                if result["outcome"] as? String == "ready", let content = result["diff"] as? String {
                    diffContent = content.isEmpty ? "No textual diff at this revision." : content
                    diffTruncated = result["truncated"] as? Bool ?? false
                    return
                }
                guard result["outcome"] as? String == "loading" else { throw GatewayFailure.invalidResponse }
                try await Task.sleep(for: .milliseconds(250))
            }
            throw GatewayFailure.native("Diff is still loading. Refresh again to check its status.")
        } catch is CancellationError {} catch { if scope == operationScope, request == diffRequest { issue = error.localizedDescription } }
    }

    func searchProject(_ query: String) async throws -> (matches: [ProjectSearchMatch], truncated: Bool) {
        guard state == .live, capabilities.contains("project.search"), let client, let thread = selectedThreadID else { throw GatewayFailure.native("Project search is unavailable.") }
        let scope = operationScope; let request = UUID(); searchRequest = request
        for _ in 0..<40 {
            try Task.checkCancellation()
            let result = try await client.rpc("project.search", params: ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": thread, "query": query, "case_sensitive": false])
            guard scope == operationScope, searchRequest == request else { throw CancellationError() }
            if result["outcome"] as? String == "ready" {
                let matches = (result["matches"] as? [[String: Any]] ?? []).compactMap { row -> ProjectSearchMatch? in
                    guard let path = row["path"] as? String, let line = row["line"] as? Int, let column = row["column"] as? Int, let preview = row["preview"] as? String else { return nil }
                    return ProjectSearchMatch(path: path, line: line, column: column, preview: preview)
                }
                return (matches, result["truncated"] as? Bool ?? false)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw GatewayFailure.native("Project search timed out. Try again.")
    }

    func performWorkspaceOperation(_ item: WorkspaceOperation, text: String) async throws {
        guard state == .live, !readOnly, let client, let selectedThreadID, operationScope == item.scope,
              capabilities.contains(item.action.method) else { throw GatewayFailure.native("Workspace changed.") }
        var params: [String: Any] = ["instance_id": instanceID ?? "", "epoch": epoch ?? "",
                                    "thread_id": selectedThreadID, "revision": item.revision]
        if item.action == .edit {
            params["path"] = item.target
            params["content"] = text
        } else {
            params["action"] = item.action.rawValue
            params["value"] = item.action.method == "changes.sync" ? "origin" : text
            params["branch"] = item.target
        }
        for _ in 0..<45 {
            guard operationScope == item.scope else { break }
            let result = try await client.rpc(item.action.method, params: params, requestID: item.id.uuidString)
            guard operationScope == item.scope else { break }
            if result["outcome"] as? String == "succeeded" {
                if item.action == .edit { await previewFile(item.target) }
                else { await loadProjectContext(page: .changes) }
                return
            }
            guard result["outcome"] as? String == "running" else { break }
            try await Task.sleep(for: .milliseconds(450))
        }
        throw GatewayFailure.native("Result unknown.")
    }

    func mutateChange(_ change: NativeChange) async {
        guard state == .live, let client, let threadID = selectedThreadID, let revision = changesRevision else { return }
        let method = change.staging == "staged" ? "changes.unstage" : "changes.stage"
        let requestID = UUID().uuidString
        let scope = operationScope
        do {
            _ = try await client.rpc(method, params: ["instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": threadID,
                "revision": revision, "paths": [change.id]], requestID: requestID)
            guard scope == operationScope else { return }
            await loadProjectContext()
        } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    func loadEarlierHistory() async {
        guard capabilities.contains("thread.history"), let client, let old = snapshot,
              old.threadID == selectedThreadID, old.entryStartIndex > 0 else { return }
        let scope = operationScope
        do {
            let result = try await client.rpc("thread.history", params: [
                "thread_id": old.threadID, "before_entry_index": old.entryStartIndex,
                "compact_tools": capabilities.contains("thread.tool_output")
            ])
            guard scope == operationScope else { return }
            try checkIdentity(result)
            guard selectedThreadID == old.threadID, let current = snapshot,
                  current.instanceID == old.instanceID, current.epoch == old.epoch,
                  current.threadID == old.threadID,
                  current.entryStartIndex == old.entryStartIndex,
                  result["thread_id"] as? String == old.threadID,
                  result["entry_end_index"] as? Int == old.entryStartIndex,
                  let start = result["entry_start_index"] as? Int,
                  let entries = result["entries_markdown"] as? [String] else {
                throw GatewayFailure.invalidResponse
            }
            let pageMeta = NativeEntryMeta.page(result["entries_meta"], count: entries.count)
            let currentMeta = current.entryMeta.count == current.entries.count ? current.entryMeta : Array(repeating: nil, count: current.entries.count)
            snapshot = ThreadSnapshot(threadID: current.threadID, title: current.title, status: current.status,
                                      currentTurnID: current.currentTurnID,
                                      instanceID: current.instanceID, epoch: current.epoch,
                                      lastSequence: current.lastSequence,
                                      entries: entries + current.entries,
                                      entryStartIndex: start,
                                      totalEntries: max(current.totalEntries, result["total_entries"] as? Int ?? 0),
                                      hasOlderEntries: start > 0,
                                      activityEntries: current.activityEntries,
                                      truncated: start > 0, activityTruncated: current.activityTruncated,
                                      pendingApprovals: current.pendingApprovals, rewindPoints: current.rewindPoints,
                                      subagents: current.subagents, agentError: current.agentError,
                                      entryMeta: pageMeta + currentMeta)
            scheduleCacheSave()
        } catch {
            if scope == operationScope { issue = error.localizedDescription }
        }
    }

    @Published var localCommandConfirmation: NativeCommand?
    @Published private(set) var localExposureStopped = false
    private var localCommandScope: [String] = []
    private var localCommandText = ""
    private var lastCommandsRefresh = Date.distantPast

    func refreshCommands() async {
        guard let id = selectedThreadID else { return }
        let scope = operationScope
        do { try await loadCommands(id) } catch { if scope == operationScope { issue = error.localizedDescription } }
    }

    private func loadCommands(_ id: String) async throws {
        guard capabilities.contains("thread.commands"), let client else { return }
        let scope = operationScope
        let result = try await client.rpc("thread.commands", params: [
            "instance_id": instanceID ?? "", "epoch": epoch ?? "", "thread_id": id
        ])
        guard scope == operationScope, selectedThreadID == id, result["thread_id"] as? String == id,
              let rows = result["commands"] as? [[String: Any]] else { return }
        commands = rows.compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            return NativeCommand(name: name,
                                 description: row["description"] as? String ?? "Zed Agent command",
                                 category: row["category"] as? String ?? "agent",
                                 requiresArgument: row["requires_argument"] as? Bool ?? false, inputHint: row["input_hint"] as? String,
                                 execution: row["execution"] as? String ?? "prompt", confirmation: row["confirmation"] as? String, warning: row["warning"] as? String)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        lastCommandsRefresh = Date()
    }

    private func checkIdentity(_ result: [String: Any]) throws {
        guard result["instance_id"] as? String == instanceID,
              result["epoch"] as? String == epoch else { throw GatewayFailure.native("Zed restarted. Reconnect before sending.") }
    }

    private func pollLoop(_ current: UUID) async {
        var consecutiveFailures = 0
        while !Task.isCancelled && current == generation {
            let pollingScope = operationScope
            do {
                if let id = selectedThreadID, let client {
                    let result = try await client.rpc("thread.events", params: [
                        "thread_id": id, "after_sequence": snapshot?.lastSequence ?? 0
                    ])
                    guard current == generation, selectedThreadID == id else { continue }
                    try checkIdentity(result)
                    guard result["thread_id"] as? String == id else { throw GatewayFailure.invalidResponse }
                    if let events = result["events"] as? [[String: Any]], !events.isEmpty {
                        notifyTurnEvents(events, threadID: id)
                        applyEventActivity(events)
                        if events.contains(where: { $0["kind"] as? String == "entry.removed" }) {
                            snapshot = nil
                        }
                        try await loadSnapshot(id, refreshAuxiliary: false)
                    } else if snapshot == nil || snapshot?.isBusy == true || (snapshot?.subagents.isEmpty == false && Date().timeIntervalSince(lastChildSnapshot) > 3) {
                        try await loadSnapshot(id, refreshAuxiliary: false)
                    } else if let sequence = result["last_sequence"] as? Int,
                              var old = snapshot, sequence > old.lastSequence {
                        old = ThreadSnapshot(threadID: old.threadID, title: old.title, status: old.status,
                                             currentTurnID: old.currentTurnID,
                                             instanceID: old.instanceID, epoch: old.epoch,
                                             lastSequence: sequence, entries: old.entries,
                                             entryStartIndex: old.entryStartIndex,
                                             totalEntries: old.totalEntries,
                                             hasOlderEntries: old.hasOlderEntries,
                                             activityEntries: old.activityEntries,
                                             truncated: old.truncated, activityTruncated: old.activityTruncated,
                                             pendingApprovals: old.pendingApprovals, rewindPoints: old.rewindPoints,
                                             subagents: old.subagents, agentError: old.agentError,
                                             entryMeta: old.entryMeta)
                        snapshot = old
                    }
                } else {
                    try await loadThreads()
                }
                if let id = selectedThreadID, Date().timeIntervalSince(lastAuxiliaryRefresh) >= 2 {
                    do {
                        try await loadAuxiliaryState(id)
                        lastAuxiliaryRefresh = Date()
                        controlsIssue = ""
                    } catch is CancellationError { break }
                    catch { controlsIssue = error.localizedDescription }
                }
                if pending != nil { await reconcilePending() }
                if current == generation {
                    consecutiveFailures = 0
                    state = .live
                    if issue != threadExposureIssue { issue = "" }
                }
            } catch {
                guard current == generation else { break }
                if case GatewayFailure.native("RESYNC_REQUIRED") = error, let id = selectedThreadID {
                    snapshot = nil
                    do { try await loadSnapshot(id); state = .live }
                    catch { state = .stale; issue = error.localizedDescription }
                } else if case GatewayFailure.native("THREAD_NOT_EXPOSED") = error {
                    guard pollingScope == operationScope else { continue }
                    clearUnexposedSelection()
                    snapshot = nil
                    lastSnapshotAt = nil
                    controlsIssue = ""
                    liveActivity = .ready
                    commands = []
                    do {
                        try await loadThreads()
                        guard current == generation else { break }
                        state = .live
                        issue = threadExposureIssue
                    } catch {
                        guard current == generation else { break }
                        state = .reconnecting
                        issue = error.localizedDescription
                    }
                } else if current == generation && !isCancelledRequest(error) {
                    consecutiveFailures += 1
                    if consecutiveFailures >= 2 {
                        state = .reconnecting
                        issue = error.localizedDescription
                    }
                }
            }
            let ceiling = 2_000 << min(max(0, consecutiveFailures - 1), 4)
            let wait = consecutiveFailures > 0 ? Int.random(in: (ceiling / 2)...ceiling) : (eventStreamLive ? 10_000 : 1_000)
            do { try await Task.sleep(for: .milliseconds(wait)) }
            catch { break }
        }
    }

    func cancelCurrentTurn() async {
        guard canCancel, let client, let instanceID, let epoch,
              let threadID = selectedThreadID, let turnID = snapshot?.currentTurnID else { return }
        do {
            let result = try await client.rpc("thread.cancel", params: [
                "instance_id": instanceID, "epoch": epoch,
                "thread_id": threadID, "turn_id": turnID
            ])
            guard result["outcome"] as? String == "requested",
                  result["turn_id"] as? Int == turnID else { throw GatewayFailure.invalidResponse }
            delivery = "Stop requested for this desktop Zed turn. Completed tool effects remain."
            try await loadSnapshot(threadID)
        } catch {
            issue = error.localizedDescription
            try? await loadSnapshot(threadID)
        }
    }

    private func openNotificationThread(_ data: [String: String]) async -> Bool {
        guard let profile, data["gateway"]?.caseInsensitiveCompare(profile.gatewayID) == .orderedSame,
              let target = data["target"], let thread = data["thread"], !target.isEmpty, !thread.isEmpty else {
            issue = "Open the paired gateway for this alert to review the session."
            notificationNeedsWorkspace = true
            return false
        }
        let expectedInstance = data["instance"]
        let expectedEpoch = data["epoch"]
        if target != targetID || state != .live {
            // An alert is an explicit workspace selection. This uses the active paired route.
            guard target == targetID || canLeaveWorkspace else { return false }
            await connect(profile, target: target, openingThread: thread)
        } else {
            let current = generation
            do {
                try await loadThreads(includeSummaries: false)
                guard current == generation else { return false }
            } catch {
                if current == generation && !isCancelledRequest(error) {
                    issue = "Could not verify the alert’s session. Reconnect and review it from Sessions."
                    notificationNeedsWorkspace = true
                }
                return false
            }
        }
        guard self.profile?.id == profile.id, state == .live, targetID == target,
              expectedInstance == nil || instanceID == expectedInstance,
              expectedEpoch == nil || epoch == expectedEpoch,
              threads.contains(where: { $0.id == thread }) else {
            issue = "The alert’s session is unavailable or has been restarted. Refresh to see current sessions."
            notificationNeedsWorkspace = true
            return false
        }
        let current = generation
        await select(thread)
        guard current == generation, targetID == target, selectedThreadID == thread,
              let snapshot, snapshot.threadID == thread, snapshot.instanceID == instanceID, snapshot.epoch == epoch else {
            return false
        }
        if notificationNeedsWorkspace { clearIssue() }
        return true
    }

    func handleApprovalNotification(_ data: [String: String], action: String) async {
        // Foreground refresh can overlap an alert opened during connection restoration.
        for _ in 0..<80 {
            guard state == .connecting else { break }
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
        }
        guard state != .connecting else { issue = "Connection is still restoring. Open the session to review current requests."; return }
        if data["type"] == "push_test" {
            if data["gateway"]?.caseInsensitiveCompare(profile?.gatewayID ?? "") == .orderedSame {
                await syncAPNs()
            }
            return
        }
        if data["type"] == "push" || data["type"] == "reminder" {
            if await openNotificationThread(data) {
                notificationThreadID = data["thread"]
                if let event = data["event"] {
                    await refreshNoticeInbox()
                    await updateAlerts(read: [event])
                }
            }
            return
        }
        if state != .live { await refresh() }
        guard state == .live else { issue = "Reconnect before reviewing this notification."; return }
        guard data["gateway"] == profile?.gatewayID, data["target"] == targetID,
              data["instance"] == instanceID, data["epoch"] == epoch,
              let thread = data["thread"], threads.contains(where: { $0.id == thread }) else {
            issue = "This notification belongs to an older or different connection. Open the session to review current requests."
            notificationNeedsWorkspace = true
            return
        }
        if notificationNeedsWorkspace { clearIssue() }
        await select(thread)
        guard state == .live, issue.isEmpty, data["gateway"] == profile?.gatewayID, data["target"] == targetID,
              data["instance"] == instanceID, data["epoch"] == epoch, thread == selectedThreadID else { return }
        notificationThreadID = thread
        guard action == "approve" || action == "deny" else { return }
        guard let approval = snapshot?.pendingApprovals.first(where: {
            $0.id == data["approval"] && String($0.turnID ?? -1) == data["turn"] && ($0.subagentID ?? "") == data["child"]
        }), approval.authorizationKind == "permission_grant", !approval.detailsTruncated,
        let decision = approval.decisions.first(where: {
            $0.optionID == data[action] && $0.optionKind == (action == "approve" ? "allow_once" : "reject_once")
                && $0.choiceIndex == nil && $0.selectedPatternIndices.isEmpty && $0.action == nil
        }) else {
            issue = "This approval changed or was already resolved. Review the current session."
            return
        }
        await respond(to: approval, with: decision)
    }

    func respond(to approval: NativeApproval, with decision: NativeApprovalDecision) async {
        guard state == .live, capabilities.contains("approval.respond"), !resolvingApprovals.contains(approval.id), let client, let instanceID, let epoch,
              let threadID = selectedThreadID, let turnID = approval.turnID,
              !readOnly, snapshot?.threadID == threadID, snapshot?.instanceID == instanceID, snapshot?.epoch == epoch,
              snapshot?.pendingApprovals.contains(approval) == true, approval.decisions.contains(decision) else { return }
        let scope = operationScope
        resolvingApprovals.insert(approval.id)
        defer { resolvingApprovals.remove(approval.id) }
        if !decision.isRejecting && decision.action != "deny" && DeviceLock.requiresGrantVerification {
            let authenticated = await DeviceLock.verifyGrant()
            guard operationScope == scope else { return }
            guard authenticated, foregroundActive, state == .live, !readOnly,
                  capabilities.contains("approval.respond"),
                  snapshot?.pendingApprovals.contains(approval) == true else {
                issue = "Permission was not sent. Review the current request before trying again."
                return
            }
        }
        var params: [String: Any] = [
            "instance_id": instanceID, "epoch": epoch, "thread_id": threadID,
            "turn_id": turnID, "approval_id": approval.id, "option_id": decision.optionID
        ]
        if let choiceIndex = decision.choiceIndex { params["choice_index"] = choiceIndex }
        if !decision.selectedPatternIndices.isEmpty {
            params["selected_pattern_indices"] = decision.selectedPatternIndices
        }
        if let subagentID = approval.subagentID { params["subagent_id"] = subagentID }
        do {
            let result = try await client.rpc("approval.respond", params: params)
            guard scope == operationScope else { return }
            guard result["outcome"] as? String == "resolved" else { throw GatewayFailure.invalidResponse }
            delivery = "Sent “\(decision.displayLabel)” to desktop Zed."
            try await loadSnapshot(threadID)
        } catch {
            guard scope == operationScope else { return }
            issue = error.localizedDescription
            try? await loadSnapshot(threadID)
        }
    }

    func confirmLocalCommand() async {
        guard localCommandConfirmation != nil, localCommandScope == operationScope, draft.trimmingCharacters(in: .whitespacesAndNewlines) == localCommandText else { localCommandConfirmation = nil; return }
        localCommandConfirmation = nil
        await send(localConfirmed: true)
    }

    var canChooseBenchmarkSetup: Bool {
        state == .live && !readOnly && !preparingBenchmark && benchmarkRun == nil &&
            pending == nil && !sending && !updatingModel && !changingQueue && !creatingThread
    }

    // Native Zed exposes its registry through an explicitly shared native thread.
    // Reading the catalog must never select a thread or change the desktop model.
    func benchmarkCatalog(threadID: String) async throws -> NativeThreadSettings {
        guard state == .live, threads.contains(where: { $0.id == threadID && !$0.isExternalACP })
        else { throw GatewayFailure.invalidResponse }
        #if DEBUG
        if demoPreview {
            return .parse(["model": ["provider_id": "demo", "id": "brain"],
                           "models": [["provider_id": "demo", "id": "brain", "name": "Brain 256K · Demo"]]])
        }
        #endif
        guard let client, let instanceID, let epoch, capabilities.contains("thread.settings")
        else { throw GatewayFailure.invalidResponse }
        let scope = operationScope
        let result = try await client.rpc("thread.settings", params: [
            "instance_id": instanceID, "epoch": epoch, "thread_id": threadID
        ])
        guard scope == operationScope, result["thread_id"] as? String == threadID,
              result["configuration_owner"] as? String == "zed" else { throw GatewayFailure.invalidResponse }
        return .parse(result)
    }

    func startBenchmark(_ plan: BenchmarkPlan) async {
        guard !preparingBenchmark, benchmarkRun == nil, benchmarkBlocker == nil,
              plan.scope == operationScope, let threadID = selectedThreadID,
              plan.valid else { return }
        preparingBenchmark = true
        defer { preparingBenchmark = false }
        benchmarkIssue = ""
        do { try await loadSnapshot(threadID) }
        catch {
            if plan.scope == operationScope { benchmarkIssue = "Couldn’t verify the session. Nothing sent." }
            return
        }
        guard plan.scope == operationScope else { return }
        var current = benchmarkPlan(plan.kind, skill: plan.skill)
        current.caseName = plan.caseName
        guard !Task.isCancelled, foregroundActive, benchmarkBlocker == nil, controlsIssue.isEmpty,
              current.matchesReviewedSetup(plan),
              let token = client?.token, let profile, let instanceID, let epoch, let snapshot else {
            benchmarkIssue = "The session or setup changed. Review it again. Nothing sent."
            return
        }
        benchmarkRun = BenchmarkRun(plan: plan, start: ProcessInfo.processInfo.systemUptime,
                                    firstEntry: snapshot.totalEntries, previousChildren: Set(snapshot.subagents.map(\.id)))
        let submission = PendingSend(id: plan.id.uuidString, instanceID: instanceID, epoch: epoch,
                                     threadID: threadID, text: plan.prompt)
        retryCredential = token
        pending = submission
        persistPending(for: profile)
        await submitPending(requestID: submission.id)
    }

    func clearBenchmarks() {
        benchmarkResults = []
        benchmarkIssue = ""
    }

    func endBenchmark() {
        benchmarkRun = nil
        benchmarkIssue = "Measurement ended. Check the original turn and delivery in Sessions."
    }

    private func observeBenchmark(_ current: ThreadSnapshot) {
        guard var run = benchmarkRun, run.plan.scope == operationScope, run.accepted else { return }
        run.observe(current, now: ProcessInfo.processInfo.systemUptime)
        if let sample = BenchmarkSample(run) {
            do { try benchmarkArchive?.remember(sample) }
            catch { benchmarkIssue = "Run finished, but its history could not be saved." }
            // Retain only summaries across threads. Disconnect clears the workspace.
            benchmarkResults = Array(([sample] + benchmarkResults).prefix(20))
            benchmarkRun = nil
        } else { benchmarkRun = run }
    }

    func send(localConfirmed: Bool = false) async {
        guard canSend, let token = client?.token, let profile, let instanceID, let epoch,
              let threadID = selectedThreadID else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty || !contextPaths.isEmpty else { return }
        if let command = commands.first(where: { "/" + $0.name == text && $0.execution == "local" }) {
            guard attachments.isEmpty, contextPaths.isEmpty else { issue = "Run local commands without attachments."; return }
            if !localConfirmed { localCommandScope = operationScope; localCommandText = text; localCommandConfirmation = command; return }
        }
        guard attachments.count + contextPaths.count <= 8 else { issue = "A prompt can include at most eight attachments."; return }

        if !attachments.isEmpty || !contextPaths.isEmpty {
            let command = text.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            if commands.contains(where: { "/" + $0.name == command && $0.category == "native" }) {
                issue = "Send attachments with a normal prompt; run the native slash command separately."; return
            }
        }
        var submission = PendingSend(id: UUID().uuidString, instanceID: instanceID,
                              epoch: epoch, threadID: threadID, text: text, contextPaths: Array(contextPaths), attachments: attachments)
        if let problem = submission.attachmentIssue(imageOnly: capabilities.contains("thread.attachments.image_only"),
                                                    supportsImages: supportsImages) {
            attachmentError = problem
            return
        }
        attachmentError = nil
        submission.localConfirmed = localConfirmed ? true : nil
        retryCredential = token
        pending = submission
        persistPending(for: profile)
        await submitPending(requestID: submission.id)
    }

    func retryPending(requestID: String) async {
        guard canRetryPending else { return }
        await submitPending(requestID: requestID)
    }

    private func submitPending(requestID: String) async {
        guard canSubmitPending, let client, let pending, pending.id == requestID else { return }
        retryableRequestID = nil
        let current = generation
        statusCheck = nil
        sending = true
        defer {
            if generation == current, selectedThreadID != pending.threadID, let profile {
                restorePending(for: profile)
            }
        }
        delivery = "Sending to desktop Zed…"
        do {
            let result = try await client.rpc("thread.send", params: pending.submissionParams, requestID: pending.id)
            guard generation == current, self.pending?.id == pending.id else { return }
            guard let outcome = result["outcome"] as? String else { throw GatewayFailure.invalidResponse }
            // Immediate sends and retries can both return a provisional receipt.
            if !pending.confirmedImmediateDelivery(result) {
                sending = false
                delivery = "Checking the original message…"
                await reconcilePending()
                return
            }
            sending = false
            if benchmarkRun?.id.uuidString == pending.id {
                benchmarkRun = nil
                benchmarkIssue = "The request did not start immediately. Check the queue in Sessions before running another test."
            }
            if outcome == "queued" { rememberQueued(pending) }
            finishDelivery(pending)
            delivery = outcome == "queued" ? "Queued in desktop Zed."
                : outcome == "removed" ? "Removed from the desktop queue."
                : "Received by desktop Zed. Watching the conversation for progress."
            guard pending.threadID == selectedThreadID else { return }
            if outcome == "local_completed" || outcome == "desktop_review_required" {
                delivery = outcome == "desktop_review_required" ? "Complete the feedback form in desktop Zed." : "Desktop action completed."
                if pending.text == "/remote-control" { localExposureStopped = true; clearUnexposedSelection(); try await loadThreads(); return }
            }
            do {
                try await loadSnapshot(pending.threadID)
            } catch {
                // A refresh failure cannot undo a confirmed queue receipt.
                if outcome == "queued", generation == current, pending.threadID == selectedThreadID {
                    try? await loadQueue(pending.threadID)
                }
            }
        } catch {
            guard generation == current, self.pending?.id == pending.id else { return }
            sending = false
            delivery = "Delivery unknown. \(error.localizedDescription)"
        }
    }

    func reconcilePending() async {
        guard let client, let pending, !sending, statusCheck == nil else { return }
        guard pending.instanceID == instanceID, pending.epoch == epoch else {
            delivery = "Zed restarted. Check desktop Zed before sending again."
            return
        }
        let check = UUID()
        statusCheck = check
        defer { if statusCheck == check { statusCheck = nil } }
        do {
            let result = try await client.rpc("request.status", params: [
                "instance_id": pending.instanceID, "epoch": pending.epoch,
                "original_request_id": pending.id
            ])
            guard statusCheck == check, self.pending?.id == pending.id else { return }
            applyDeliveryStatus(result)
        } catch {
            guard statusCheck == check, self.pending?.id == pending.id else { return }
            retryableRequestID = nil
            delivery = "Request status unavailable. \(error.localizedDescription)"
        }
    }

    private func applyDeliveryStatus(_ status: [String: Any]) {
        guard !sending, let pending, pending.instanceID == instanceID, pending.epoch == epoch else { return }
        retryableRequestID = status["known"] as? Bool == false ? pending.id : nil
        guard let message = pending.confirmedDelivery(status) else {
            delivery = "Delivery unconfirmed. No automatic retry."
            return
        }
        if benchmarkRun?.id.uuidString == pending.id {
            let dispatched = ["submission_accepted", "desktop_turn_active", "submission_completed"].contains {
                status[$0] as? Bool == true
            }
            if dispatched, status["outcome"] as? String != "queued" {
                benchmarkRun?.accepted = true
                benchmarkRun?.outcome = "Waiting for a reply"
                if let snapshot { observeBenchmark(snapshot) }
            } else {
                benchmarkRun = nil
                benchmarkIssue = "Check the original submission in Sessions. Timing is unavailable."
            }
        }
        if status["outcome"] as? String == "queued" { rememberQueued(pending) }
        finishDelivery(pending)
        delivery = message
    }

    private func finishDelivery(_ sent: PendingSend) {
        // Only remove the original in-memory payload. After relaunch only the ID was persisted.
        if let text = sent.text {
            let images = Set(sent.attachments.map(\.id))
            if sent.threadID == selectedThreadID {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                contextPaths.subtract(sent.contextPaths)
                attachments.removeAll { images.contains($0.id) }
            } else if let profile {
                let key = draftKey(profileID: profile.id, targetID: targetID, threadID: sent.threadID)
                if (try? LocalVault.shared.draft(key))?.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                if let scope = fileScope(sent.threadID), var files = storedFiles[scope] {
                    files.images.removeAll { images.contains($0.id) }
                    files.paths.subtract(sent.contextPaths)
                    storedFiles[scope] = files.images.isEmpty && files.paths.isEmpty ? nil : files
                }
            }
        }
        settlePending()
    }

    func clearPending(requestID: String) {
        guard !sending, pending?.id == requestID else { return }
        settlePending()
        delivery = "Cleared locally. Check desktop Zed before sending similar text."
    }

    func insertCommand(_ command: NativeCommand) {
        draft = "/\(command.name)\(command.requiresArgument ? " " : "")"
    }

    func prepareSubagentTask() {
        draft = "Use the native spawn_agent tool to delegate the following task to a child Zed Agent. Keep the child scoped to this project and return its result in this conversation:\n\nTask: "
    }

    private func settlePending() {
        retryableRequestID = nil
        statusCheck = nil
        retryCredential = nil
        if let profile, let pending {
            DeliveryReceipts.remove(pending.id, profile, targetID ?? "default")
        }
        pending = nil
        if let profile { restorePending(for: profile) }
    }

    private static func jsonText(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let value = value as? String { return value }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else {
            return String(describing: value)
        }
        return String(data: data, encoding: .utf8)
    }

    private func targetKey(_ profile: ConnectionProfile) -> String { "zedlink.target.\(profile.id)" }

    private func selectedThreadKey(_ profile: ConnectionProfile, targetID: String) -> String {
        "zedlink.selected.\(profile.gatewayID.lowercased()).\(targetID)"
    }

    private func scheduleCacheSave() {
        guard cacheTask == nil else { return }
        cacheTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled else { return }
            await self.persistConversation()
            self.cacheTask = nil
        }
    }

    func deleteLocalSession(key: String, target: String, thread: String, library: SessionLibrary) -> Bool {
        guard let profile, key == SessionLibrary.key(profile: profile.gatewayID, target: target, thread: thread)
        else { return false }
        let defaults = UserDefaults.standard
        let saved = DeliveryReceipts.load(profile, target)
        guard !(targetID == target && pending?.threadID == thread), !saved.contains(where: { $0.threadID == thread }) else {
            issue = "Check delivery of the pending message before deleting this session."
            return false
        }
        library.remove(key)
        if targetID == target {
            cachedConversations.removeAll { $0.threadID == thread }
            if selectedThreadID == thread {
                cacheTask?.cancel(); cacheTask = nil
                eventTask?.cancel(); eventTask = nil; eventStreamLive = false
                attachments = []; contextPaths = []
                selectedThreadID = nil
                snapshot = nil; lastSnapshotAt = nil
                queuedMessages = []; elicitations = []; commands = []; editReview = nil
            }
        }
        storedFiles = storedFiles.filter { scope, _ in scope.target != target || scope.thread != thread }
        guard !demoPreview else { return true }
        defaults.removeObject(forKey: draftKey(profileID: profile.id, targetID: target, threadID: thread))
        let selection = selectedThreadKey(profile, targetID: target)
        if defaults.string(forKey: selection) == thread { defaults.removeObject(forKey: selection) }
        Task {
            await ConversationCache.shared.remove(gatewayID: profile.gatewayID, targetID: target, threadID: thread)
        }
        return true
    }

    func persistConversation() async {
        guard !demoPreview, let profile, let targetID, let snapshot,
              let cached = CachedConversation(gatewayID: profile.gatewayID, targetID: targetID, snapshot: snapshot) else { return }
        let scope = operationScope
        let key = SessionLibrary.key(profile: profile.gatewayID, target: targetID, thread: snapshot.threadID)
        guard UserDefaults.standard.stringArray(forKey: "zedlink.sessionRemoved")?.contains(key) != true else { return }
        await ConversationCache.shared.save(cached)
        let saved = await ConversationCache.shared.list(gatewayID: profile.gatewayID, targetID: targetID)
        guard scope == operationScope else { return }
        cachedConversations = saved
    }

    private func draftKey(profileID: UUID, targetID: String?, threadID: String) -> String {
        "zedlink.draft.\(profileID.uuidString).\(targetID ?? "default").\(threadID)"
    }

    private func persistPending(for profile: ConnectionProfile) {
        if let pending { DeliveryReceipts.save(pending, profile, targetID ?? "default") }
    }

    private func restorePending(for profile: ConnectionProfile) {
        let rows = DeliveryReceipts.load(profile, targetID ?? "default")
        let receipt = DeliveryReceipts.matching(rows, thread: selectedThreadID)
        otherReceipts = rows.filter { $0.id != receipt?.id }
        guard receipt?.id != pending?.id else { return }
        if let pending, pending.text != nil, retryCredential == client?.token, retryCredential != nil,
           pausedSends.count < 8 { pausedSends[pending.id] = pending }
        statusCheck = nil
        retryableRequestID = nil
        retryCredential = nil
        pending = receipt
        if let receipt, let original = pausedSends.removeValue(forKey: receipt.id),
           original.instanceID == instanceID, original.epoch == epoch, original.threadID == receipt.threadID {
            pending = original
            retryCredential = client?.token
        }
        delivery = receipt == nil ? "" : "Previous send has uncertain delivery. Check its status before another send."
    }
}

extension SessionManager {
    // Home reads a separate snapshot so polling never changes the selected input destination.
    func homeTerminals(lines: Bool, query: String) async throws -> [HomeTerminal] {
        guard foregroundActive, state == .live, !demoPreview, !readOnly,
              capabilities.contains("terminal.list"), let client, let instanceID, let epoch else { return [] }
        let scope = operationScope
        let identity = ["instance_id": instanceID, "epoch": epoch]
        let list = try await client.rpc("terminal.list", params: identity)
        try checkIdentity(list)
        let terminals = (list["terminals"] as? [[String: Any]] ?? []).compactMap(Self.decodeTerminal)
        var result: [HomeTerminal] = []
        for terminal in terminals where query.isEmpty || terminal.title.localizedCaseInsensitiveContains(query) {
            try Task.checkCancellation()
            guard scope == operationScope, foregroundActive, !readOnly, state == .live else { throw CancellationError() }
            var sample: String?
            if lines && result.count < 3 && capabilities.contains("terminal.snapshot") {
                var params = identity
                params["terminal_id"] = terminal.id
                let value = try await client.rpc("terminal.snapshot", params: params)
                try checkIdentity(value)
                guard (value["terminal"] as? [String: Any])?["terminal_id"] as? String == terminal.id else {
                    throw GatewayFailure.invalidResponse
                }
                sample = HomeTerminal.tail(value["content"] as? String ?? "")
            }
            result.append(HomeTerminal(terminal: terminal, scope: scope, sample: sample))
        }
        guard scope == operationScope, state == .live, !readOnly, foregroundActive else { throw CancellationError() }
        return result
    }

    func openHomeTerminal(_ row: HomeTerminal) async -> Bool {
        guard row.scope == operationScope, state == .live, !readOnly else { return false }
        await loadProjectContext(page: .terminal)
        guard row.scope == operationScope, state == .live, !readOnly,
              let terminal = terminals.first(where: { $0.id == row.id }) else { return false }
        await loadTerminal(terminal)
        return operationScope == row.scope && terminalSnapshot?.terminal.id == row.id &&
            state == .live && requestedTerminalID == row.id
    }

    func desktopPreview(_ scope: [String], platform: String? = nil,
                        gesture: [String: Any] = [:]) async throws -> [String: Any] {
        let method = platform == nil ? "page.list" : "simulator.preview"
        guard scope == operationScope, foregroundActive, state == .live, !readOnly,
              capabilities.contains(method), let client, let instanceID, let epoch, let selectedThreadID
        else { throw CancellationError() }
        var request = gesture
        request["platform"] = platform
        request["instance_id"] = instanceID
        request["epoch"] = epoch
        request["thread_id"] = selectedThreadID
        let result = try await client.rpc(method, params: request)
        try Task.checkCancellation()
        guard foregroundActive, scope == operationScope, !readOnly, state == .live else { throw CancellationError() }
        return result
    }
}

extension SessionManager {
    func homeUsage() async throws -> NativeThreadSettings {
        guard foregroundActive, state == .live, let client, let instanceID, let epoch,
              capabilities.contains("thread.settings"), let selectedThreadID else { throw CancellationError() }
        let scope = operationScope
        let result = try await client.rpc("thread.settings", params: ["instance_id": instanceID,
            "epoch": epoch, "thread_id": selectedThreadID])
        // thread.settings validates instance and epoch on the desktop and echoes the thread ID.
        guard scope == operationScope, state == .live, foregroundActive,
              result["thread_id"] as? String == selectedThreadID else { throw CancellationError() }
        return .parse(result)
    }
}
