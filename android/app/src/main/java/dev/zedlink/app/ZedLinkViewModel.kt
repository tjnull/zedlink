package dev.zedlink.app

import android.app.Application
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.async
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import okhttp3.WebSocket

data class AppState(
    val inbox: ActivityInbox? = null,
    val activityIssue: String = "",
    val profile: ConnectionProfile? = null,
    val profiles: List<ConnectionProfile> = emptyList(),
    val targets: List<ZedTarget> = emptyList(),
    val targetId: String? = null,
    val readOnly: Boolean = false,
    val pendingReview: Boolean = false,
    val canRetry: Boolean = false,
    val status: String = "Offline",
    val live: Boolean = false,
    val connecting: Boolean = false,
    val connectionBusy: Boolean = false,
    val connectionIssue: String = "",
    val threads: List<NativeThread> = emptyList(),
    val pinnedThreads: Set<String> = emptySet(),
    val updatedThreads: Set<String> = emptySet(),
    val selectedThreadId: String? = null,
    val snapshot: ThreadSnapshot? = null,
    val commands: List<NativeCommand> = emptyList(),
    val localConfirmation: NativeCommand? = null,
    val createAgents: List<AgentOption> = emptyList(),
    val creatingThread: Boolean = false,
    val capabilities: Set<String> = emptySet(),
    val instanceId: String? = null,
    val epoch: String? = null,
    val draft: String = "",
    val delivery: String = "",
    val issue: String = "",
    val sending: Boolean = false,
    val elicitations: List<NativeElicitation> = emptyList(),
    val resolvingElicitations: Set<String> = emptySet(),
    val queuedMessages: List<NativeQueueEntry> = emptyList(),
    val editReview: NativeEditReview? = null,
    val threadSettings: NativeThreadSettings? = null,
    val projectFiles: List<NativeProjectFile> = emptyList(),
    val changes: List<NativeChange> = emptyList(),
    val changesRevision: String? = null,
    val changesBranch: String = "",
    val previewRevision: String? = null,
    val terminals: List<NativeTerminal> = emptyList(),
    val terminalSnapshot: NativeTerminalSnapshot? = null,
    val terminalInputPending: Boolean = false,
    val creatingTerminal: Boolean = false,
    val terminalInputUncertain: Boolean = false,
    val terminalDelivery: String = "",
    val terminalAcceptedDraft: String? = null,
    val configuredTasks: List<NativeConfiguredTask> = emptyList(),
    val debuggerCatalog: List<NativeDebugScenario> = emptyList(),
    val debuggerSessions: List<NativeDebuggerSession> = emptyList(),
    val notificationsEnabled: Boolean = false,
    val appearance: String = "dark",
    val updatingModel: Boolean = false,
    val projectFolderEntries: List<NativeProjectFile>? = null,
    val projectFolderTruncated: Boolean = false,
    val projectFolderLoading: Boolean = false,
    val projectFolderError: String = "",
    val projectFolderPath: String = "",
    val projectFilesTruncated: Boolean = false,
    val projectFilesLoading: Boolean = false,
    val projectFilesError: String = "",
    val previewReadable: Boolean = false,
    val previewLoading: Boolean = false,
    val previewTruncated: Boolean = false,
    val previewTitle: String = "",
    val previewContent: String = "",
    val previewError: String = "",
    val contextPaths: Set<String> = emptySet(),
    val contextScope: List<String?> = emptyList(),
    val attachments: List<PromptImageAttachment> = emptyList(),
    val supportsImages: Boolean? = null,
)

internal fun AppState.clearProjectAccess() = copy(
    contextPaths = emptySet(), contextScope = emptyList(), attachments = emptyList(), supportsImages = null,
    projectFiles = emptyList(), projectFilesLoading = false, projectFilesError = "", projectFilesTruncated = false,
    projectFolderEntries = null, projectFolderPath = "", projectFolderLoading = false, projectFolderError = "", projectFolderTruncated = false,
    previewTitle = "", previewContent = "", previewLoading = false, previewReadable = false, previewError = "", previewTruncated = false,
    terminalSnapshot = null, terminals = emptyList(), terminalInputPending = false, terminalInputUncertain = false,
    terminalDelivery = "", terminalAcceptedDraft = null,
)

internal val AppState.captionNeeded: Boolean
    get() = draft.isBlank() && (contextPaths.isNotEmpty() ||
        (attachments.isNotEmpty() && "thread.attachments.image_only" !in capabilities))

internal fun projectAccessScope(state: AppState) = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)

internal fun confirmedSubmission(result: JSONObject, thread: String, id: String, status: Boolean): String? {
    if (id.isBlank() || !result.optString("native_request_id").endsWith(":$id")) return null
    if (status && (result.opt("known") != true || result.optString("thread_id") != thread)) return null
    return when (result.optString("outcome")) {
        "queued" -> if (result.optLong("queue_entry_id", -1) >= 0) "Queued in desktop Zed." else null
        "removed" -> "Removed from the desktop queue."
        "local_completed" -> "Desktop action completed."
        "desktop_review_required" -> "Complete the feedback form in desktop Zed."
        else -> when {
            !status -> null
            result.opt("submission_completed") == true -> "Desktop Zed finished this request."
            result.opt("desktop_turn_active") == true -> "Desktop Zed dispatched this turn."
            result.opt("submission_accepted") == true -> "Accepted by desktop Zed."
            else -> null
        }
    }
}
internal fun terminalDraftKey(state: AppState) = "draft.${state.profile?.gatewayId}.${state.targetId}.${state.instanceId}.${state.epoch}.${state.terminalSnapshot?.terminal?.id}"

class ZedLinkViewModel(application: Application) : AndroidViewModel(application) {
    private val terminalPreferences = application.getSharedPreferences("zedlink-terminal", 0)
    var state by mutableStateOf(AppState())
        private set
    var notificationRevision by mutableStateOf(0)
        private set
    var notificationMessage by mutableStateOf("")
        private set
    var desktopProjects by mutableStateOf<List<DesktopWorkspace>>(emptyList())
        private set
    var desktopMessage by mutableStateOf("")
        private set
    private var desktopGateway: String? = null
    private var nextPushRefresh = 0L
    var pushStatus by mutableStateOf("")
        private set

    fun openDesktop(item: DesktopWorkspace) = viewModelScope.launch {
        val profile = state.profile ?: return@launch
        if (state.readOnly || profile.gatewayId != desktopGateway || item !in desktopProjects) return@launch
        val token = TokenVault.read(getApplication(), profile.gatewayId) ?: return@launch
        val generation = connectionGeneration
        desktopMessage = "Requesting workspace…"
        val outcome = try {
            GatewayClient(profile, token).rpc("desktop.open", JSONObject().put("id", item.id)).optString("outcome")
        } catch (cancel: CancellationException) { throw cancel }
          catch (_: Exception) { "unknown" }
        if (generation == connectionGeneration) desktopMessage =
            if (outcome == "requested") "Open requested. Complete sign-in or trust prompts in Zed."
            else "Check the desktop before retrying."
    }

    private fun updateCatalog(registry: JSONObject, gateway: String) {
        desktopGateway = gateway
        if (client != null && registry.optJSONObject("push_providers")?.optBoolean("firebase") == true
            && registry.optJSONObject("push_registered")?.optBoolean("firebase") == false
            && preferences.getBoolean("fcm.$gateway", false) && pushStatus != "Updating…"
            && android.os.SystemClock.elapsedRealtime() >= nextPushRefresh) {
            nextPushRefresh = android.os.SystemClock.elapsedRealtime() + 60_000
            configurePush(true)
        }
        val rows = registry.optJSONArray("desktop_projects")
        desktopProjects = if (registry.optBoolean("read_only", true) || rows == null) emptyList() else
            (0 until rows.length()).mapNotNull { i ->
                val row = rows.optJSONObject(i) ?: return@mapNotNull null
                val id = row.optString("id")
                if (runCatching { UUID.fromString(id) }.isFailure) return@mapNotNull null
                DesktopWorkspace(id, row.optString("name"), row.optString("kind"))
            }
    }

    fun catalogFor(profile: ConnectionProfile) =
        if (profile.gatewayId == desktopGateway && !state.readOnly) desktopProjects else emptyList()

    fun configurePush(enabled: Boolean) = viewModelScope.launch {
        val profile = state.profile ?: return@launch
        val gateway = profile.gatewayId
        val generation = connectionGeneration
        val active = client ?: TokenVault.read(getApplication(), gateway)?.let { GatewayClient(profile, it) } ?: return@launch
        fun current() = generation == connectionGeneration && state.profile == profile
        if (pushStatus == "Updating…") return@launch
        if (enabled && (!FirebaseAlerts.available || !approvalNotifications.generalDeliveryStatus().allowed)) return@launch
        pushStatus = "Updating…"
        try {
            val registration = if (enabled) FirebaseAlerts.registration() else null
            if (!current()) return@launch
            active.updatePush(enabled, registration)
            if (!current()) return@launch
            preferences.edit().putBoolean("fcm.$gateway", enabled).apply()
            pushStatus = if (enabled) "Registered" else "Disabled"
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (error: Exception) {
            if (current()) pushStatus = "Update unconfirmed. Check Firebase and gateway configuration."
        }
    }

    fun notificationPermissionResult(allowed: Boolean) {
        notificationRevision++
        notificationMessage = if (allowed) "" else "Permission was not granted. Allow notifications in Android Settings."
        if (allowed) enableNotifications()
    }
    // Only UI lifecycle state is saved; pairing secrets remain memory-only.
    var pairingScanInFlight by mutableStateOf(false)
    var pairingScanIssue by mutableStateOf("")
        private set
    fun clearPairingScanIssue() { pairingScanIssue = "" }
    fun reportPairingScanIssue(message: String) {
        pairingScanInFlight = false
        pairingScanIssue = message
        state = state.clearProjectAccess().copy(selectedThreadId = null)
        pairingImportPending = true
        pairingImportRevision++
    }
    var pairingImportPending by mutableStateOf(false)
    var pairingImportRevision by mutableStateOf(0)
        private set
    fun importPairingLink(value: String) {
        runCatching { ConnectionLinks.parse(value) }.onSuccess { (profile, code) ->
            pairingScanIssue = ""
            pairingDraft = ConnectionDraft(endpoint = profile.endpoint, gateway = profile.gatewayId, code = code.orEmpty())
            state = state.clearProjectAccess().copy(selectedThreadId = null)
            pairingImportPending = true
            pairingImportRevision++
        }.onFailure { reportPairingScanIssue("Pairing link is invalid. Use the workstation QR or HTTPS pairing link.") }
    }
    var pairingDraft by mutableStateOf(ConnectionDraft())
    val approvalNotifications = ApprovalNotifications(application)
    fun enableNotifications() { approvalNotifications.enable(); state = state.copy(notificationsEnabled = true); approvalNotifications.update(state) }
    fun disableNotifications() { approvalNotifications.disable(); state = state.copy(notificationsEnabled = false) }
    private var directoryRequest = 0
    private var previewRequest = 0
    private var client: GatewayClient? = null
    suspend fun renderMermaid(source: String): ByteArray? {
        if (!state.live || source.toByteArray(Charsets.UTF_8).size > 8 * 1024) return null
        val activeClient = client ?: return null
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        val result = runCatching { activeClient.rpc("diagram.render", JSONObject().put("source", source)) }.getOrNull() ?: return null
        if (activeClient !== client || scope != listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)) return null
        if (result.optString("mime_type") != "image/png") return null
        val encoded = result.optString("png_base64")
        if (encoded.length > 960_000) return null
        val bytes = runCatching { android.util.Base64.decode(encoded, android.util.Base64.DEFAULT) }.getOrNull() ?: return null
        if (bytes.size !in 24..(700 * 1024) || !bytes.copyOfRange(0, 8).contentEquals(
                byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))) return null
        fun dimension(offset: Int): Long = (0..3).fold(0L) { value, index ->
            (value shl 8) or (bytes[offset + index].toLong() and 0xff)
        }
        return bytes.takeIf { dimension(16) in 1L..1200L && dimension(20) in 1L..800L }
    }
    private var pollJob: Job? = null
    private var connectionJob: Job? = null
    private var connectionGeneration = 0L
    private var eventSocket: WebSocket? = null
    private var eventStreamLive = false
    private var eventStreamGeneration = 0L
    private var pendingId: String? = null
    private var pendingText: String? = null
    private var pendingScope: List<String?>? = null
    private var pendingContextPaths: Set<String> = emptySet()
    private var pendingAttachments: List<PromptImageAttachment> = emptyList()
    private var pendingLocalConfirmed = false
    private var pendingGeneration: Long? = null
    private var receiptCheck: Job? = null
    private var lastReceiptCheck = 0L
    private val resolvingApprovals = mutableSetOf<NativeApproval>()
    private var localConfirmationScope: List<String?>? = null
    private var localConfirmationText = ""
    private var lastCommandsRefresh = 0L
    private val preferences = application.getSharedPreferences("zedlink-profile", 0)
    internal var machineRoutes by mutableStateOf(preferences.getStringSet("machineRoutes", emptySet()).orEmpty().toSet())
        private set

    internal fun monitor(profile: ConnectionProfile, enabled: Boolean) {
        val other = state.profiles.filter { it.id in machineRoutes && it.id != profile.id &&
            (!enabled || !it.gatewayId.equals(profile.gatewayId, true)) }.map { it.id }.toSet()
        machineRoutes = if (enabled) other + profile.id else other
        preferences.edit().putStringSet("machineRoutes", machineRoutes).apply()
    }

    internal data class MachineReport(
        val targets: List<ZedTarget>, val resources: String, val wakeId: String?, val wakeName: String?
    )

    internal suspend fun wakeMachine(profile: ConnectionProfile, id: String) {
        check(profile in state.profiles && profile.id in machineRoutes)
        val token = TokenVault.read(getApplication(), profile.gatewayId) ?: throw GatewayException("Pair this device.")
        check(GatewayClient(profile, token).rpc("machine.wake", JSONObject().put("id", id)).optBoolean("sent"))
    }

    internal suspend fun inspectMachine(profile: ConnectionProfile): MachineReport {
        val token = TokenVault.read(getApplication(), profile.gatewayId) ?: throw GatewayException("Pair this device.")
        val registry = GatewayClient(profile, token).rpc("instance.list", JSONObject().put("include_sessions", true))
        val targets = registry.getJSONArray("targets").objects().mapNotNull { row ->
            val id = row.optString("target_id").takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val sessions = row.optJSONArray("threads")?.let { parseThreads(it) }
            ZedTarget(id, row.optString("label", id), row.optBoolean("available"),
                row.optString("instance_id"), row.optString("epoch"), sessions, stale = sessions == null)
        }
        val host = registry.optJSONObject("host")
        val resources = buildList<String> {
            if (host != null && host.has("memory_percent")) add(host.getInt("memory_percent").toString() + "% memory used")
            if (host != null && host.has("load_1m")) add("1 min load " + host.getDouble("load_1m"))
        }.joinToString(" · ")
        val wake = if (registry.optBoolean("read_only")) null else host?.optJSONObject("wake")
        return MachineReport(targets, resources, wake?.optString("id"), wake?.optString("name"))
    }

    private fun canChangeMachine(): Boolean {
        if (state.connectionBusy || state.connecting || state.creatingThread || state.sending || state.pendingReview ||
            state.attachments.isNotEmpty() || state.contextPaths.isNotEmpty()) {
            reportIssue("Finish pending work or remove attachments before switching machines.")
            return false
        }
        return true
    }

    internal fun openMachine(profile: ConnectionProfile, target: ZedTarget, thread: NativeThread) {
        if (!canChangeMachine() || profile !in state.profiles || profile.id !in machineRoutes) return
        if (!target.matchesSession(target.id, target.instance, target.epoch, thread.id, target.sessions.orEmpty())) return
        changeConnection(profile, target, thread.id)
    }

    internal var archivedSessions by mutableStateOf(preferences.getStringSet("sessionArchive", emptySet()).orEmpty().toSet())
        private set
    internal var removedSessions by mutableStateOf(preferences.getStringSet("sessionRemoved", emptySet()).orEmpty().toSet())
        private set

    internal fun setArchived(key: String, archived: Boolean) {
        archivedSessions = if (archived) archivedSessions + key else archivedSessions - key
        preferences.edit().putStringSet("sessionArchive", archivedSessions).apply()
    }

    internal fun restoreSession(key: String) {
        removedSessions = removedSessions - key
        preferences.edit().putStringSet("sessionRemoved", removedSessions).apply()
    }

    internal fun deleteLocalSession(row: SessionRow, key: String): Boolean {
        val gateway = state.profile?.gatewayId ?: return false
        if (row.localKey(gateway) != key || state.selectedThreadId != null) return false
        val target = row.target.id
        val thread = row.thread.id
        val draft = draftStorageKey(gateway, target, thread) ?: return false
        if (preferences.contains("receipt.$draft")) return false
        val pinsKey = sessionPinsKey(target)
        val pins = preferences.getStringSet(pinsKey, emptySet()).orEmpty() - thread
        archivedSessions = archivedSessions - key
        removedSessions = removedSessions + key
        preferences.edit().remove(draft).putStringSet(pinsKey, pins)
            .putStringSet("sessionRemoved", removedSessions).putStringSet("sessionArchive", archivedSessions).apply()
        state = state.copy(
            pinnedThreads = if (state.targetId == target) pins else state.pinnedThreads,
            updatedThreads = if (state.targetId == target) state.updatedThreads - thread else state.updatedThreads,
            targets = state.targets.map { if (it.id == target) it.copy(pins = pins, updated = it.updated - thread) else it }
        )
        return true
    }

    init {
        val saved = loadProfiles()
        val preferred = loadProfile(saved)
        state = state.copy(profile = preferred, profiles = saved, notificationsEnabled = approvalNotifications.enabled, appearance = preferences.getString("appearance", "dark") ?: "dark")
        preferred?.let { profile ->
            if (TokenVault.read(application, profile.gatewayId) != null) connect()
        }
    }

    fun setAppearance(value: String) {
        if (value !in setOf("system", "dark", "light")) return
        preferences.edit().putString("appearance", value).apply()
        state = state.copy(appearance = value)
    }

    fun applyPairingLink(text: String): Pair<ConnectionProfile, String?> = GatewayClient.profileFromPairingLink(text)

    fun pair(profile: ConnectionProfile, code: String, deviceName: String, finished: (Boolean) -> Unit = {}) = viewModelScope.launch {
        if (state.connectionBusy || state.connecting) return@launch
        val generation = connectionGeneration
        state = state.copy(connectionBusy = true, connectionIssue = "")
        try {
            val (_, token) = GatewayClient(profile, null).pair(code.trim(), deviceName.trim().ifBlank { "Android" })
            if (generation != connectionGeneration) return@launch
            TokenVault.write(getApplication(), profile.gatewayId, token)
            val saved = saveProfile(profile)
            state = state.copy(profiles = loadProfiles(), connectionBusy = false)
            connect(saved)
            finished(true)
        } catch (error: Exception) {
            if (generation == connectionGeneration) {
                state = state.copy(connectionIssue = connectionFailure(error))
                finished(false)
            }
        } finally { state = state.copy(connectionBusy = false) }
    }

    fun updateRoute(profile: ConnectionProfile, finished: (Boolean) -> Unit = {}) = viewModelScope.launch {
        if (state.connectionBusy || state.connecting) return@launch
        val generation = connectionGeneration
        state = state.copy(connectionBusy = true, connectionIssue = "")
        try {
            val observed = GatewayClient(profile, null).gatewayId()
            if (generation != connectionGeneration) return@launch
            if (!observed.equals(profile.gatewayId, ignoreCase = true)) throw GatewayException("This address belongs to a different gateway. No credential was sent.")
            if (TokenVault.read(getApplication(), profile.gatewayId) == null) throw GatewayException("The saved credential is missing. Pair this device again.")
            val saved = saveProfile(profile)
            state = state.copy(profiles = loadProfiles(), connectionBusy = false)
            connect(saved)
            finished(true)
        } catch (error: Exception) {
            if (generation == connectionGeneration) { state = state.copy(connectionIssue = connectionFailure(error)); finished(false) }
        } finally { state = state.copy(connectionBusy = false) }
    }

    private fun parseThreads(rows: JSONArray) = rows.objects().mapNotNull { row ->
            val id = row.optString("thread_id"); if (id.isBlank()) null else NativeThread(
                id, row.optString("title", "Untitled Agent thread"), row.optString("status", "Unknown"), row.optIntOrNull("current_turn_id"),
                row.optJSONObject("agent")?.optString("name")?.takeIf { it.isNotBlank() } ?: "Zed Agent",
                row.optJSONObject("retry_status") != null || row.optBoolean("retrying"), row.optBoolean("had_error") || row.optJSONObject("agent_error") != null,
                approvalCount = row.optIntOrNull("approval_count"), inputCount = row.optIntOrNull("input_count"),
                desktopSelected = row.optBoolean("desktop_selected"),
                phase = row.optJSONObject("activity")?.optString("phase"),
                lastSequence = row.optIntOrNull("last_sequence"),
                lastActivityMs = row.optLong("last_activity_ms").takeIf { it > 0 },
                runningObservedMs = row.optLong("running_observed_ms", -1).takeIf { it >= 0 },
                isExternalAcp = row.optJSONObject("agent")?.optString("kind") == "external_acp")
    }

    private fun parseTargets(registry: JSONObject) = registry.getJSONArray("targets").objects().mapNotNull { row ->
        val id = row.optString("target_id")
        val label = row.optString("label")
        if (id.isBlank() || label.isBlank()) return@mapNotNull null
        val old = state.targets.firstOrNull {
            it.id == id && it.instance == row.optString("instance_id") && it.epoch == row.optString("epoch")
        }
        val stale = row.optBoolean("available") && row.optJSONArray("threads") == null
        val sessions = row.optJSONArray("threads")?.let { parseThreads(it) }
        val changed = sessions.orEmpty().filter { thread ->
            old?.sessions?.any { it.id == thread.id && (it.lastSequence != thread.lastSequence || it.status != thread.status) } == true
        }.map { it.id }
        ZedTarget(id, label, row.optBoolean("available"), row.optString("instance_id"), row.optString("epoch"),
            if (stale) old?.sessions else sessions, preferences.getStringSet(sessionPinsKey(id), emptySet()).orEmpty().toSet(),
            if (id == state.targetId) state.updatedThreads else old?.updated.orEmpty() + changed, stale,
            if (sessions != null) System.currentTimeMillis() else old?.lastSyncMs)
    }

    fun connect() = connectToSession(null, null)

    private fun connectToSession(destination: ZedTarget?, threadId: String?, eventId: String? = null) {
        if (connectionJob?.isActive == true || state.connectionBusy) return
        requestedTerminalId = null
        // Cold-start notification intents consume their receipt after ViewModel initialization.
        approvalNotifications.clear(preserveReceipts = true)
        val profile = state.profile ?: return
        pollJob?.cancel(); eventSocket?.cancel()
        val generation = ++connectionGeneration
        pushStatus = ""
        desktopProjects = emptyList()
        desktopMessage = ""
        client = null; eventStreamLive = false
        val token = TokenVault.read(getApplication(), profile.gatewayId) ?: run {
            state = state.copy(status = "Pair this device", live = false, connecting = false); return
        }
        connectionJob = viewModelScope.launch {
            state = state.copy(status = "Connecting…", live = false, connecting = true, issue = "")
            try {
                val discovery = GatewayClient(profile, token)
                val registry = discovery.rpc("instance.list", JSONObject().put("include_sessions", true))
                if (generation != connectionGeneration) return@launch
                updateCatalog(registry, profile.gatewayId)
                if (registry.optJSONObject("push_providers")?.optBoolean("firebase") == false)
                    pushStatus = "Firebase provider missing on gateway"
                else if (preferences.getBoolean("fcm.${profile.gatewayId}", false)) configurePush(true)
                val targets = parseTargets(registry)
                if (targets.isEmpty()) throw GatewayException("This gateway has no configured Zed targets.")
                val savedTarget = preferences.getString("target.${profile.gatewayId}", null)
                val preferredTarget = state.targetId ?: savedTarget ?: registry.optString("default_target_id").takeIf { it.isNotBlank() }
                // Show the discovered choices even when a formerly selected workspace was removed.
                state = state.copy(targets = targets, readOnly = registry.optBoolean("read_only"))
                val selectedTarget = if (preferredTarget != null) {
                    targets.firstOrNull { it.id == preferredTarget }
                        ?: run {
                            state = state.clearProjectAccess().copy(targetId = null, instanceId = null, epoch = null,
                                selectedThreadId = null, threads = emptyList(), snapshot = null, capabilities = emptySet(),
                                commands = emptyList(), elicitations = emptyList(), queuedMessages = emptyList(), editReview = null)
                            throw GatewayException("The saved workspace is no longer configured. Choose a workspace in Connections.")
                        }
                } else targets.firstOrNull { it.available } ?: targets.first()
                if (destination != null && threadId != null &&
                    !destination.matchesSession(selectedTarget.id, selectedTarget.instance, selectedTarget.epoch,
                        threadId, selectedTarget.sessions.orEmpty())) {
                    throw GatewayException("That session is no longer shared. Choose it again.")
                }
                preferences.edit().putString("target.${profile.gatewayId}", selectedTarget.id).apply()
                val next = GatewayClient(profile, token, selectedTarget.id)
                val info = next.rpc("instance.info")
                if (generation != connectionGeneration) return@launch
                client = next
                val sameEpoch = state.targetId == selectedTarget.id && state.instanceId == info.getString("instance_id") && state.epoch == info.getString("epoch")
                if (!sameEpoch) state = state.clearProjectAccess().copy(
                    snapshot = null,
                    commands = emptyList(),
                    threadSettings = null,
                    elicitations = emptyList(),
                    queuedMessages = emptyList(),
                    editReview = null,
                )
                state = state.copy(
                    status = "Loading sessions…", live = false, connecting = true,
                    targets = targets, targetId = selectedTarget.id,
                    instanceId = info.getString("instance_id"), epoch = info.getString("epoch"),
                    capabilities = info.optJSONArray("capabilities").strings().toSet(), issue = "",
                )
                loadThreads()
                if (generation != connectionGeneration) return@launch
                if (state.selectedThreadId != null) loadSnapshot(state.selectedThreadId!!)
                if (generation != connectionGeneration) return@launch
                state = state.copy(status = "Connected to Zed", live = true, connecting = false, sending = false)
                if (eventId == null) refreshActivity()
                pollJob = viewModelScope.launch { poll(generation) }
                if (destination != null && threadId != null) {
                    if (destination.matchesSession(state.targetId, state.instanceId, state.epoch, threadId, state.threads)) {
                        selectThread(threadId)
                        if (eventId != null) refreshActivity(listOf(eventId))
                    } else state = state.copy(issue = "The workspace changed. Choose the session again.")
                } else if (state.selectedThreadId != null) restoreReceipt()
            } catch (error: Exception) {
                if (generation == connectionGeneration) state = state.copy(status = "Connection failed", live = false, connecting = false, issue = connectionFailure(error))
            }
        }
    }

    fun refresh() = connect()

    fun loadCreateOptions() = viewModelScope.launch {
        val active = client ?: return@launch
        if (!state.live || state.readOnly || "thread.create" !in state.capabilities) return@launch
        state = state.copy(createAgents = emptyList())
        if ("thread.create.options" !in state.capabilities) {
            state = state.copy(createAgents = listOf(AgentOption("zed-agent", "Zed Agent", "zed")))
            return@launch
        }
        try {
            val result = active.rpc("thread.create.options", JSONObject()
                .put("instance_id", state.instanceId).put("epoch", state.epoch))
            if (client !== active) return@launch
            checkIdentity(result)
            val agents = result.optJSONArray("agents").objects().mapNotNull { row ->
                val id = row.optString("id"); val name = row.optString("name")
                if (id.isBlank() || name.isBlank()) null else AgentOption(id, name, row.optString("kind", "external_acp"))
            }
            state = state.copy(createAgents = agents)
        } catch (error: Exception) { if (active === client) state = state.copy(issue = error.message.orEmpty()) }
    }

    fun createThread(title: String, agentId: String) = viewModelScope.launch {
        val activeClient = client ?: return@launch
        val instance = state.instanceId ?: return@launch
        val epoch = state.epoch ?: return@launch
        if (!state.live || state.readOnly || state.createAgents.none { it.id == agentId } || state.creatingThread || "thread.create" !in state.capabilities) return@launch
        val requestId = UUID.randomUUID().toString()
        state = state.copy(creatingThread = true, issue = "")
        try {
            repeat(40) {
                val params = JSONObject().put("instance_id", instance).put("epoch", epoch)
                    .put("title", title.trim().ifEmpty { JSONObject.NULL }).put("agent_id", agentId)
                val result = activeClient.rpc("thread.create", params, requestId)
                if (client !== activeClient) return@launch
                if (result.optString("outcome") == "ready" && result.optString("thread_id").isNotBlank()) {
                    loadThreads(); if (client === activeClient) selectThread(result.getString("thread_id")); return@launch
                }
                if (result.optString("outcome") != "creating") throw GatewayException("Zed returned an invalid creation state.")
                delay(250)
            }
            throw GatewayException("Zed is still creating the session. Refresh to check its status.")
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
        finally { state = state.copy(creatingThread = false) }
    }

    fun selectTarget(id: String, threadId: String? = null, eventId: String? = null) {
        if (state.connecting || state.connectionBusy || state.creatingThread) return
        if (state.sending || state.pendingReview || state.attachments.isNotEmpty() || state.contextPaths.isNotEmpty()) {
            reportIssue("Finish pending work or remove attachments before switching projects.")
            return
        }
        val target = state.targets.firstOrNull { it.id == id && it.available && (threadId == null || !it.stale) } ?: return
        approvalNotifications.clear(); directoryRequest += 1; previewRequest += 1
        val profile = state.profile ?: return
        pollJob?.cancel(); client = null; pendingId = null; pendingText = null
        preferences.edit().putString("target.${profile.gatewayId}", target.id).apply()
        state = state.clearProjectAccess().copy(
            createAgents = emptyList(), targetId = target.id, delivery = "", draft = "", sending = false, pendingReview = false, canRetry = false,
            elicitations = emptyList(), queuedMessages = emptyList(), editReview = null, threadSettings = null,
            threads = emptyList(),
            selectedThreadId = null,
            updatedThreads = emptySet(),
            pinnedThreads = emptySet(),
            snapshot = null,
            commands = emptyList(),
            instanceId = null,
            epoch = null,
            live = false,
        )
        connectToSession(target, threadId, eventId)
    }

    fun connect(profile: ConnectionProfile) {
        val sameGateway = state.profile?.gatewayId?.equals(profile.gatewayId, true) == true &&
            profile in state.profiles && !state.connectionBusy && !state.connecting && !state.creatingThread && !state.sending
        if (sameGateway || canChangeMachine()) changeConnection(profile, null, null)
    }

    private fun changeConnection(profile: ConnectionProfile, destination: ZedTarget?, thread: String?) {
        connectionGeneration++; connectionJob?.cancel(); connectionJob = null
        if (destination != null || state.profile?.gatewayId?.equals(profile.gatewayId, true) != true) {
            pollJob?.cancel(); client = null; pendingId = null; pendingText = null
            state = state.clearProjectAccess().copy(
                inbox = null, activityIssue = "", profile = profile, draft = "", pendingReview = false, canRetry = false, sending = false,
                threads = emptyList(),
                selectedThreadId = null,
                updatedThreads = emptySet(),
                pinnedThreads = emptySet(),
                snapshot = null,
                commands = emptyList(),
                capabilities = emptySet(),
                targets = emptyList(),
                targetId = null,
                instanceId = null,
                epoch = null,
                issue = "",
                delivery = "",
            )
        }
        state = state.copy(profile = profile, targetId = destination?.id ?: state.targetId)
        preferences.edit().putString("active_profile", profile.id).putString("active_gateway", profile.gatewayId).apply()
        connectToSession(destination, thread)
    }

    fun selectThread(id: String) = viewModelScope.launch {
        if (state.selectedThreadId != id) childHistory.clear()
        if (state.threads.none { it.id == id }) return@launch
        val generation = connectionGeneration
        val draft = draftStorageKey(state.profile?.gatewayId, state.targetId, id)?.let { preferences.getString(it, "") }.orEmpty()
        previewRequest += 1; directoryRequest += 1
        state = state.clearProjectAccess().copy(
            selectedThreadId = id,
            snapshot = null,
            commands = emptyList(),
            elicitations = emptyList(),
            queuedMessages = emptyList(),
            editReview = null,
            threadSettings = null,
            draft = draft, delivery = "", pendingReview = false, canRetry = false,
            issue = "",
            sending = false,
            updatedThreads = state.updatedThreads - id,
        )
        restoreReceipt()
        runCatching { loadSnapshot(id); if (generation == connectionGeneration && state.selectedThreadId == id) loadCommands(id) }
            .onFailure { if (generation == connectionGeneration && state.selectedThreadId == id) state = state.copy(issue = it.message.orEmpty()) }
        if (generation == connectionGeneration && state.selectedThreadId == id) startEventStream(id)
    }

    fun closeThread() { eventStreamGeneration++; approvalNotifications.clear(); eventSocket?.cancel(); eventSocket = null; eventStreamLive = false; state = state.clearProjectAccess().copy(selectedThreadId = null, snapshot = null, commands = emptyList()) }

    private fun startEventStream(threadId: String) {
        val streamGeneration = ++eventStreamGeneration
        eventSocket?.cancel()
        val activeClient = client ?: return
        val generation = connectionGeneration
        eventSocket = activeClient.eventStream(threadId, state.snapshot?.lastSequence ?: 0, { result ->
            viewModelScope.launch {
                if (streamGeneration != eventStreamGeneration || generation != connectionGeneration || activeClient !== client || state.selectedThreadId != threadId) return@launch
                eventStreamLive = true
                runCatching {
                    checkIdentity(result)
                    approvalNotifications.notifyTurnEvents(state, threadId, result.optJSONArray("events").objects())
                    loadSnapshot(threadId)
                }
                    .onFailure { state = state.copy(issue = it.message.orEmpty()) }
            }
        }, { error -> viewModelScope.launch {
            if (streamGeneration != eventStreamGeneration || generation != connectionGeneration || activeClient !== client || state.selectedThreadId != threadId) return@launch
            eventStreamLive = false
            if (state.selectedThreadId == threadId) {
                state = state.copy(issue = "Live updates reconnecting: ${error.message}")
                delay(1_500)
                if (streamGeneration == eventStreamGeneration && generation == connectionGeneration && activeClient === client && state.selectedThreadId == threadId && !eventStreamLive) startEventStream(threadId)
            }
        } })
    }

    fun renameSelectedThread(proposedTitle: String) = viewModelScope.launch {
        val title = proposedTitle.trim()
        val activeClient = client ?: return@launch
        val threadId = state.selectedThreadId ?: return@launch
        val instance = state.instanceId ?: return@launch
        val epoch = state.epoch ?: return@launch
        if (title.isEmpty() || "thread.rename" !in state.capabilities) return@launch
        try {
            val result = activeClient.rpc("thread.rename", JSONObject()
                .put("instance_id", instance).put("epoch", epoch)
                .put("thread_id", threadId).put("title", title))
            if (result.optString("outcome") != "requested") throw GatewayException("Zed did not accept the title change.")
            loadThreads()
            state = state.copy(delivery = "Session renamed in desktop Zed.", issue = "")
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }

    fun unexposeSelectedThread() = viewModelScope.launch {
        val activeClient = client ?: return@launch
        val threadId = state.selectedThreadId ?: return@launch
        val instance = state.instanceId ?: return@launch
        val epoch = state.epoch ?: return@launch
        if ("thread.unexpose" !in state.capabilities) return@launch
        try {
            val result = activeClient.rpc("thread.unexpose", JSONObject()
                .put("instance_id", instance).put("epoch", epoch).put("thread_id", threadId))
            if (result.optString("outcome") != "unexposed") throw GatewayException("Zed did not stop exposure.")
            state = state.copy(selectedThreadId = null, snapshot = null, commands = emptyList(),
                delivery = "Remote exposure stopped. The Agent thread remains open in desktop Zed.", issue = "")
            loadThreads()
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }

    fun setDraft(value: String) {
        state = state.copy(draft = value)
        draftStorageKey(state.profile?.gatewayId, state.targetId, state.selectedThreadId)?.let { preferences.edit().putString(it, value).apply() }
    }

    fun reportIssue(message: String) { state = state.copy(issue = message) }

    fun addImage(data: ByteArray, scope: List<String?>) {
        if (!state.live || state.readOnly || state.selectedThreadId == null || projectAccessScope(state) != scope) {
            reportIssue("Reopen the live conversation and choose the image again.")
            return
        }
        if ("thread.attachments" !in state.capabilities || state.supportsImages == false) {
            reportIssue("This thread or model does not support image attachments.")
            return
        }
        if (data.isEmpty() || data.size > 1024 * 1024 || state.attachments.size + state.contextPaths.size >= 8) {
            reportIssue("Use at most eight attachments, each image up to 1 MiB.")
            return
        }
        state = state.copy(attachments = state.attachments + PromptImageAttachment(
            name = "image-${state.attachments.size + 1}.jpg", mimeType = "image/jpeg", data = data))
    }

    fun removeImage(id: String) { state = state.copy(attachments = state.attachments.filterNot { it.id == id }) }

    fun insertCommand(command: NativeCommand) = setDraft("/${command.name}${if (command.requiresArgument) " " else ""}")

    fun prepareSubagentTask() = setDraft("Use the native spawn_agent tool to delegate the following task to a child Zed Agent. Keep the child scoped to this project and return its result in this conversation:\n\nTask: ")

    fun dismissLocalCommand() { state = state.copy(localConfirmation = null) }
    fun confirmLocalCommand() {
        if (state.localConfirmation == null || state.draft.trim() != localConfirmationText || localConfirmationScope != listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)) { dismissLocalCommand(); return }
        dismissLocalCommand(); send(localConfirmed = true)
    }

    private fun receiptKey(): String? = draftStorageKey(state.profile?.gatewayId, state.targetId, state.selectedThreadId)?.let { "receipt.$it" }

    private fun settleReceipt(key: String, id: String, message: String) {
        preferences.edit().remove(key).apply()
        if (pendingId == id && pendingScope == projectAccessScope(state)) {
            if (state.draft.trim() == pendingText) setDraft("")
            val sentImageIds = pendingAttachments.map { it.id }.toSet()
            state = state.copy(contextPaths = state.contextPaths - pendingContextPaths,
                attachments = state.attachments.filterNot { it.id in sentImageIds })
            pendingId = null
            pendingText = null
            pendingGeneration = null
            pendingAttachments = emptyList()
            pendingContextPaths = emptySet()
        }
        state = state.copy(sending = false, pendingReview = false, canRetry = false, delivery = message)
    }

    fun restoreReceipt(background: Boolean = false) {
        if (state.sending) return
        val now = android.os.SystemClock.elapsedRealtime()
        if (background && (receiptCheck?.isActive == true || now - lastReceiptCheck < 5000)) return
        val key = receiptKey() ?: return
        val saved = preferences.getString(key, null) ?: return
        val receipt = runCatching { JSONObject(saved) }.getOrNull()
        val scope = projectAccessScope(state)
        val id = receipt?.optString("id").orEmpty()
        val same = receipt?.optString("instance") == state.instanceId && receipt?.optString("epoch") == state.epoch
        if (!background) state = state.copy(pendingReview = true, sending = false,
            canRetry = false,
            delivery = "Delivery unknown. Check the desktop conversation. Nothing was resent.")
        val active = client ?: return
        if (!same || id.isBlank()) return
        receiptCheck?.cancel()
        lastReceiptCheck = now
        receiptCheck = viewModelScope.launch {
            val result = runCatching { active.rpc("request.status", JSONObject()
                .put("instance_id", scope[2]).put("epoch", scope[3]).put("original_request_id", id)) }.getOrNull()
            if (!isActive || active !== client || scope != projectAccessScope(state) || preferences.getString(key, null) != saved || state.sending) return@launch
            val thread = state.selectedThreadId ?: return@launch
            val message = result?.let { confirmedSubmission(it, thread, id, status = true) }
            if (message != null) {
                settleReceipt(key, id, message)
                runCatching { loadSnapshot(thread) }
            } else {
                state = state.copy(canRetry = result?.opt("known") == false && pendingScope == scope &&
                    pendingId == id && pendingText != null && pendingGeneration == connectionGeneration,
                    delivery = "Delivery unconfirmed. Check desktop Zed before retrying. Nothing was resent.")
            }
        }
    }

    fun acknowledgeReceipt() {
        if (state.sending || !state.pendingReview) return
        val key = receiptKey() ?: return
        preferences.edit().remove(key).apply()
        pendingId = null
        pendingText = null
        pendingGeneration = null
        pendingAttachments = emptyList()
        pendingContextPaths = emptySet()
        state = state.copy(pendingReview = false, canRetry = false, delivery = "Cleared locally. Nothing was resent.")
    }

    fun send(localConfirmed: Boolean = false) = viewModelScope.launch {
        val text = state.draft.trim()
        val threadId = state.selectedThreadId ?: return@launch
        val instance = state.instanceId ?: return@launch
        val epoch = state.epoch ?: return@launch
        val activeClient = client ?: return@launch
        val generation = connectionGeneration
        val submissionScope = listOf(state.profile?.gatewayId, state.targetId, instance, epoch, threadId)
        fun current() = generation == connectionGeneration && activeClient === client &&
            submissionScope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        if (state.readOnly || state.sending) return@launch
        val key = receiptKey() ?: return@launch
        if (preferences.contains(key)) { restoreReceipt(); return@launch }
        if ((text.isEmpty() && state.attachments.isEmpty() && state.contextPaths.isEmpty()) || state.sending || !state.live) return@launch
        val command = state.commands.firstOrNull { "/${it.name}" == text && it.execution == "local" }
        if (command != null && !localConfirmed) {
            localConfirmationText = text
            localConfirmationScope = listOf(state.profile?.gatewayId, state.targetId, instance, epoch, threadId)
            state = state.copy(localConfirmation = command); return@launch
        }
        if (command != null && (state.contextPaths.isNotEmpty() || state.attachments.isNotEmpty())) { state = state.copy(issue = "Run local commands without attachments."); return@launch }
        if (state.contextPaths.isNotEmpty() && scopedAttachments(state.contextPaths, state.contextScope, projectAccessScope(state)).isEmpty()) {
            state = state.copy(contextPaths = emptySet(), contextScope = emptyList(), issue = "Attached files belong to another session. Select files again before sending.")
            return@launch
        }
        if (state.contextPaths.isNotEmpty() && "thread.attachments" !in state.capabilities) {
            state = state.copy(contextPaths = emptySet(), contextScope = emptyList(), issue = "Prompt attachments are unavailable in this Zed session. Your message was not sent; send it without attachments or enable them in desktop Zed.")
            return@launch
        }
        if (state.attachments.isNotEmpty() && ("thread.attachments" !in state.capabilities || state.supportsImages == false)) {
            state = state.copy(issue = "The selected model does not support images. Remove the image or select a supported model.")
            return@launch
        }
        if (state.captionNeeded) {
            reportIssue("Add a message to send these attachments.")
            return@launch
        }
        if (text.toByteArray().size > 3000) {
            reportIssue("Shorten the message to 3,000 UTF-8 bytes or less.")
            return@launch
        }
        val submission = JSONObject()
            .put("instance_id", instance).put("epoch", epoch).put("thread_id", threadId).put("text", text)
        if (state.contextPaths.isNotEmpty()) submission.put("context_paths", JSONArray(state.contextPaths.toList()))
        if (state.attachments.isNotEmpty()) {
            if (state.attachments.sumOf { it.data.size } > 1536 * 1024) {
                reportIssue("These photos are too large together. Send fewer at a time.")
                return@launch
            }
            submission.put("uploads", JSONArray(state.attachments.map { image -> JSONObject()
                .put("name", image.name).put("mime_type", image.mimeType)
                .put("data", Base64.encodeToString(image.data, Base64.NO_WRAP)) }))
        }
        if (localConfirmed) submission.put("local_confirmed", true)
        if (submission.toString().toByteArray().size > 2 * 1024 * 1024 - 4096) {
            reportIssue("These attachments exceed the request limit. Send fewer at a time.")
            return@launch
        }
        pendingLocalConfirmed = localConfirmed
        pendingGeneration = generation
        val requestId = UUID.randomUUID().toString()
        pendingId = requestId; pendingText = text
        pendingScope = listOf(state.profile?.gatewayId, state.targetId, instance, epoch, threadId)
        pendingContextPaths = state.contextPaths.toSet()
        pendingAttachments = state.attachments.toList()
        state = state.copy(sending = true, delivery = "Sending to native Zed…")
        val receipt = JSONObject().put("id", requestId).put("instance", instance).put("epoch", epoch).toString()
        val recorded = withContext(Dispatchers.IO) { preferences.edit().putString(key, receipt).commit() }
        if (!current() || pendingId != requestId || !recorded) {
            if (preferences.getString(key, null) == receipt) preferences.edit().remove(key).apply()
            if (current()) state = state.copy(sending = false, delivery = "Could not record delivery. Message was not sent.")
            return@launch
        }
        try {
            val result = activeClient.rpc("thread.send", submission, requestId)
            if (!current() || pendingId != requestId) return@launch
            val confirmed = confirmedSubmission(result, threadId, requestId, status = false)
            if (confirmed == null) {
                state = state.copy(sending = false)
                restoreReceipt()
                return@launch
            }
            settleReceipt(key, requestId, confirmed)
            if (result.optString("outcome") == "local_completed" || result.optString("outcome") == "desktop_review_required") {
                if (text == "/remote-control") { closeThread(); loadThreads(); return@launch }
            }
            loadSnapshot(threadId)
        } catch (error: Exception) {
            if (!current() || pendingId != requestId) return@launch
            state = state.copy(sending = false)
            restoreReceipt()
        }
    }

    fun retryPending() = viewModelScope.launch {
        if (!state.canRetry || state.readOnly || "thread.send" !in state.capabilities) return@launch
        if (state.snapshot?.instanceId != state.instanceId || state.snapshot?.epoch != state.epoch ||
            state.snapshot?.threadId != state.selectedThreadId) return@launch
        val id = pendingId ?: return@launch
        val text = pendingText ?: return@launch
        val threadId = state.selectedThreadId ?: return@launch
        val instance = state.instanceId ?: return@launch
        val epoch = state.epoch ?: return@launch
        val activeClient = client ?: return@launch
        if (state.sending || !state.live) return@launch
        val generation = connectionGeneration
        val retryScope = listOf(state.profile?.gatewayId, state.targetId, instance, epoch, threadId)
        val key = receiptKey() ?: return@launch
        if (generation != pendingGeneration || !preferences.contains(key)) return@launch
        fun current() = generation == connectionGeneration && activeClient === client && pendingId == id &&
            retryScope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        if (pendingScope != listOf(state.profile?.gatewayId, state.targetId, instance, epoch, threadId)) {
            state = state.copy(delivery = "Delivery remains unknown for the original Zed instance/session. The request was not resent.")
            return@launch
        }
        receiptCheck?.cancel()
        state = state.copy(sending = true, canRetry = false)
        try {
            val result = activeClient.rpc("thread.send", JSONObject().put("instance_id", instance).put("epoch", epoch)
                .put("thread_id", threadId).put("text", text).apply {
                    if (pendingContextPaths.isNotEmpty()) put("context_paths", JSONArray(pendingContextPaths.toList()))
                    if (pendingAttachments.isNotEmpty()) put("uploads", JSONArray(pendingAttachments.map { image -> JSONObject()
                        .put("name", image.name).put("mime_type", image.mimeType)
                        .put("data", Base64.encodeToString(image.data, Base64.NO_WRAP)) }))
                    if (pendingLocalConfirmed) put("local_confirmed", true)
                }, id)
            if (!current()) return@launch
            val confirmed = confirmedSubmission(result, threadId, id, status = false)
            if (confirmed == null) {
                state = state.copy(sending = false)
                restoreReceipt()
                return@launch
            }
            settleReceipt(key, id, confirmed)
            if (text == "/remote-control") { closeThread(); loadThreads(); return@launch }
            loadSnapshot(threadId)
        } catch (error: Exception) {
            if (current()) {
                state = state.copy(sending = false)
                restoreReceipt()
            }
        }
    }

    fun cancel() = viewModelScope.launch {
        val snapshot = state.snapshot ?: return@launch
        val turn = snapshot.currentTurnId ?: return@launch
        try {
            client?.rpc("thread.cancel", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("thread_id", snapshot.threadId).put("turn_id", turn))
            state = state.copy(delivery = "Stop requested for this desktop Zed turn.")
            loadSnapshot(snapshot.threadId)
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }

    fun loadEarlierHistory() = viewModelScope.launch {
        val old = state.snapshot ?: return@launch
        val activeClient = client ?: return@launch
        if (old.entryStartIndex <= 0 || "thread.history" !in state.capabilities) return@launch
        try {
            val result = activeClient.rpc("thread.history", JSONObject()
                .put("compact_tools", "thread.tool_output" in state.capabilities)
                .put("thread_id", old.threadId).put("before_entry_index", old.entryStartIndex))
            checkIdentity(result)
            val current = state.snapshot
            if (state.selectedThreadId != old.threadId || current == null
                || current.threadId != old.threadId || current.entryStartIndex != old.entryStartIndex
                || result.optString("thread_id") != old.threadId
                || result.optInt("entry_end_index", -1) != old.entryStartIndex) return@launch
            val start = result.optInt("entry_start_index", -1)
            val entries = result.optJSONArray("entries_markdown").strings()
            if (start < 0 || start + entries.size != old.entryStartIndex) return@launch
            val pageMeta = NativeEntryMeta.page(result.optJSONArray("entries_meta"), entries.size)
            val currentMeta = current.entryMeta.takeIf { it.size == current.entries.size } ?: List(current.entries.size) { null }
            state = state.copy(snapshot = current.copy(
                entries = entries + current.entries,
                entryMeta = pageMeta + currentMeta,
                entryStartIndex = start,
                totalEntries = maxOf(current.totalEntries, result.optInt("total_entries")),
                hasOlderEntries = start > 0,
                truncated = start > 0,
            ))
        } catch (error: Exception) {
            state = state.copy(issue = error.message.orEmpty())
        }
    }

    fun forget() {
        approvalNotifications.clear()
        state.profile?.let(::forget)
    }

    fun removeConnection(profile: ConnectionProfile) {
        if (state.connectionBusy || state.connecting) return
        val remaining = loadProfiles().filterNot { it.id == profile.id }
        val linked = remaining.any { it.gatewayId.equals(profile.gatewayId, true) }
        if (!linked) {
            preferences.edit().remove("fcm.${profile.gatewayId}").apply()
            TokenVault.clear(getApplication(), profile.gatewayId)
        }
        persistProfiles(remaining)
        if (state.profile?.id != profile.id) { state = state.copy(profiles = remaining); return }
        connectionGeneration++; connectionJob?.cancel(); connectionJob = null
        pollJob?.cancel(); eventSocket?.cancel(); eventSocket = null; eventStreamLive = false; client = null
        approvalNotifications.clear()
        val next = remaining.firstOrNull()
        preferences.edit().putString("active_profile", next?.id).putString("active_gateway", next?.gatewayId).apply()
        state = AppState(profile = next, profiles = remaining, appearance = state.appearance,
            notificationsEnabled = approvalNotifications.enabled, status = if (next == null) "Pair this device" else "Offline")
    }

    fun forget(profile: ConnectionProfile) {
        val active = state.profile?.gatewayId?.equals(profile.gatewayId, true) == true
        if (active) {
            connectionGeneration++; connectionJob?.cancel(); connectionJob = null
            approvalNotifications.clear()
            pollJob?.cancel(); eventSocket?.cancel(); eventSocket = null; eventStreamLive = false; client = null
        }
        preferences.edit().remove("fcm.${profile.gatewayId}").apply()
        TokenVault.clear(getApplication(), profile.gatewayId)
        val remaining = loadProfiles().filterNot { it.gatewayId.equals(profile.gatewayId, true) }
        persistProfiles(remaining)
        if (!active) { state = state.copy(profiles = remaining); return }
        val next = remaining.firstOrNull()
        preferences.edit().putString("active_profile", next?.id).putString("active_gateway", next?.gatewayId).apply()
        state = AppState(profile = next, profiles = remaining, appearance = state.appearance,
            notificationsEnabled = approvalNotifications.enabled, status = if (next == null) "Pair this device" else "Offline")
    }

    private val activityMutex = Mutex()
    private var pendingActivity: Pair<String, String>? = null

    var machineAlert by mutableStateOf<Pair<ConnectionProfile, String>?>(null)
        private set

    fun reviewPush(gateway: String?, id: String) {
        if (!id.matches(Regex("[a-f0-9]{64}"))) return
        if (gateway == null || gateway.equals(state.profile?.gatewayId, true)) { reviewActivity(id); return }
        val profile = state.profiles.singleOrNull { it.id in machineRoutes && it.gatewayId.equals(gateway, true) }
        if (profile == null) reportIssue("Select the paired machine in Connections to review this alert.")
        else machineAlert = profile to id
    }

    fun confirmMachineAlert(open: Boolean) {
        val (route, event) = machineAlert ?: return
        machineAlert = null
        if (!open || route !in state.profiles || route.id !in machineRoutes || !canChangeMachine()) return
        changeConnection(route, null, null)
        reviewActivity(event)
    }

    fun reviewActivity(id: String) {
        val gateway = state.profile?.gatewayId ?: return
        if (!id.matches(Regex("[a-f0-9]{64}"))) return
        pendingActivity = gateway to id
        if (state.live) refreshActivity() else if (!state.connecting) connect()
    }

    fun openActivity(event: ActivityEvent) {
        if (state.inbox?.events?.contains(event) != true || event.destination(state) == null ||
            !state.live || state.sending || state.pendingReview || state.attachments.isNotEmpty() ||
            state.contextPaths.isNotEmpty() || state.creatingThread || state.connectionBusy || state.connecting) {
            state = state.copy(issue = "Open Activity when the workspace is current and pending work is resolved.")
            return
        }
        selectTarget(event.target, event.thread, event.id)
    }

    fun refreshActivity(read: List<String> = emptyList(), policy: AlertPolicy? = null) {
        val active = client ?: return
        val gateway = state.profile?.gatewayId ?: return
        if (read.isEmpty() && policy == null && activityMutex.isLocked && pendingActivity == null) return
        viewModelScope.launch {
            activityMutex.withLock {
                if (client !== active) return@withLock
                try {
                    if (read.isNotEmpty() || policy != null) {
                        val update = JSONObject().put("read", JSONArray(read))
                        policy?.let { update.put("preferences", it.json()) }
                        check(active.rpc("notifications.update", update).getBoolean("updated"))
                        if (client !== active) return@withLock
                    }
                    val result = active.rpc("notifications.inbox")
                    if (client !== active) return@withLock
                    check(result.getString("gateway_id").equals(gateway, true))
                    val seen = result.optJSONArray("read").strings().toSet()
                    val events = result.getJSONArray("events").objects().map { row ->
                        val id = row.getString("id")
                        ActivityEvent(id, row.getString("target"), row.getString("instance"), row.getString("epoch"),
                            row.getString("thread"), row.getString("kind"), row.getLong("created"), id in seen)
                    }
                    val preferences = result.optJSONObject("preferences")?.let { prefs ->
                        val muted = prefs.getJSONArray("muted")
                        AlertPolicy(prefs.getBoolean("attention_only"), prefs.getInt("quiet_start"), prefs.getInt("quiet_end"),
                            (0 until muted.length()).map { i ->
                                val row = muted.getJSONArray(i)
                                List(3) { row.getString(it) }
                            }.toSet())
                    }
                    state = state.copy(inbox = ActivityInbox(events, preferences, result.optInt("push_failures")), activityIssue = "")
                    val pending = pendingActivity
                    pendingActivity = null
                    if (pending != null && pending.first == gateway) {
                        val event = events.firstOrNull { it.id == pending.second }
                        if (event == null) expiredNotification() else openActivity(event)
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (_: Exception) {
                    if (client === active) {
                        pendingActivity = null
                        state = state.copy(activityIssue = if (read.isEmpty() && policy == null)
                            "Activity unavailable. Check the gateway version and reconnect." else "Changes unconfirmed. Refresh to check.")
                    }
                }
            }
        }
    }

    private suspend fun poll(generation: Long) {
        var nextOverview = android.os.SystemClock.elapsedRealtime() + 5000
        var failures = 0
        while (viewModelScope.isActive && generation == connectionGeneration) {
            try {
                val selected = state.selectedThreadId
                if (selected == null && android.os.SystemClock.elapsedRealtime() >= nextOverview) {
                    nextOverview = android.os.SystemClock.elapsedRealtime() + 5000
                    val registry = runCatching { client?.rpc("instance.list", JSONObject().put("include_sessions", true)) }.getOrNull()
                    if (generation != connectionGeneration) return
                    if (registry != null) state.profile?.let { updateCatalog(registry, it.gatewayId) }
                    state = if (registry != null) state.copy(targets = parseTargets(registry), readOnly = registry.optBoolean("read_only"))
                    else state.copy(targets = state.targets.map { it.copy(stale = true) })
                    refreshActivity()
                }
                if (selected == null) loadThreads() else {
                    val events = client!!.rpc("thread.events", JSONObject().put("thread_id", selected)
                        .put("after_sequence", state.snapshot?.lastSequence ?: 0))
                    if (generation != connectionGeneration) return
                    checkIdentity(events)
                    val eventRows = events.optJSONArray("events").objects()
                    approvalNotifications.notifyTurnEvents(state, selected, eventRows)
                    if (eventRows.any { it.optString("kind") == "entry.removed" }) {
                        state = state.copy(snapshot = null)
                    }
                    if (eventRows.isNotEmpty() || state.snapshot?.isBusy == true || (state.snapshot?.subagents?.isNotEmpty() == true && System.currentTimeMillis() - lastChildSnapshot > 3000)) loadSnapshot(selected)
                }
                if (state.selectedThreadId != null && System.currentTimeMillis() - lastCommandsRefresh >= 5000) loadCommands(state.selectedThreadId!!)
                if (generation != connectionGeneration) return
                if (state.pendingReview && !state.sending) restoreReceipt(background = state.live)
                failures = 0
                state = state.copy(live = true, status = "Connected to Zed", issue = "")
            } catch (error: Exception) {
                if (generation != connectionGeneration) return
                if (error.message?.contains("no longer exposed") == true) {
                    state = state.copy(selectedThreadId = null, snapshot = null, commands = emptyList(), issue = error.message.orEmpty())
                    runCatching { loadThreads() }
                } else if (error.message?.contains("event history changed") == true && state.selectedThreadId != null) {
                    state = state.copy(snapshot = null)
                    runCatching { loadSnapshot(state.selectedThreadId!!) }
                } else state = state.copy(live = false, status = "Reconnecting", issue = error.message.orEmpty())
            }
            if (state.live) delay(if (eventStreamLive) 10_000 else 1_000)
            else {
                val ceiling = 2_000L shl failures.coerceAtMost(4)
                failures = (failures + 1).coerceAtMost(4)
                delay(kotlin.random.Random.nextLong(ceiling / 2, ceiling + 1))
            }
        }
    }

    private suspend fun loadThreads() {
        val rpcClient = client ?: return
        val scope = listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch)
        val result = rpcClient.rpc("thread.list")
        if (scope != listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch)) return
        checkIdentity(result)
        val threads = parseThreads(result.getJSONArray("threads")).map { thread ->
            if (scope != listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch)) return
            if (state.selectedThreadId != null || (thread.approvalCount != null && thread.inputCount != null)) thread else {
                val cacheKey = (scope + thread.id).joinToString("\n")
                val cached = sessionCounts[cacheKey]
                if (cached != null && System.currentTimeMillis() - cached.first < 5000 && cached.second.currentTurnId == thread.currentTurnId && cached.second.status == thread.status) {
                    thread.copy(approvalCount = cached.second.approvalCount, inputCount = cached.second.inputCount)
                } else {
                    val params = JSONObject().put("thread_id", thread.id).put("instance_id", state.instanceId).put("epoch", state.epoch)
                    val approvals = if ("thread.approvals" in state.capabilities) rpcClient.rpc("thread.approvals", params).optJSONArray("approvals")?.length() else null
                    if (scope != listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch)) return
                    val inputs = if ("thread.elicitations" in state.capabilities) rpcClient.rpc("thread.elicitations", params).optJSONArray("elicitations").objects().count { it.optString("status") == "pending" } else null
                    thread.copy(approvalCount = approvals, inputCount = inputs).also { sessionCounts[cacheKey] = System.currentTimeMillis() to it }
                }
            }
        }
        if (scope != listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch)) return
        val changed = threads.filter { thread -> state.threads.any { it.id == thread.id && it.copy(runningObservedMs = null, desktopSelected = false) != thread.copy(runningObservedMs = null, desktopSelected = false) } && thread.id != state.selectedThreadId }.map { it.id }.toSet()
        val selected = state.selectedThreadId?.takeIf { id -> threads.any { it.id == id } }
        state = state.copy(threads = threads, selectedThreadId = selected,
            pinnedThreads = preferences.getStringSet(sessionPinsKey(), emptySet()).orEmpty().toSet(),
            updatedThreads = (state.updatedThreads + changed) - setOfNotNull(selected),
            snapshot = if (selected == null) null else state.snapshot)
    }

    private val sessionCounts = mutableMapOf<String, Pair<Long, NativeThread>>()
    fun toggleWorkspacePin(target: ZedTarget, id: String) {
        val pins = if (id in target.pins) target.pins - id else target.pins + id
        preferences.edit().putStringSet(sessionPinsKey(target.id), pins).apply()
        state = state.copy(targets = state.targets.map { if (it.id == target.id) it.copy(pins = pins) else it })
    }
    private fun sessionPinsKey(targetId: String? = state.targetId) = "sessionPins." + listOf(state.profile?.gatewayId, targetId).joinToString("\n")
    fun toggleSessionPin(id: String) {
        val pins = if (id in state.pinnedThreads) state.pinnedThreads - id else state.pinnedThreads + id
        preferences.edit().putStringSet(sessionPinsKey(), pins).apply()
        state = state.copy(pinnedThreads = pins)
    }

    suspend fun toolOutput(snapshot: ThreadSnapshot, call: String): String {
        val transport = client ?: throw GatewayException("Disconnected")
        val generation = connectionGeneration
        fun current() = generation == connectionGeneration && client === transport &&
            state.instanceId == snapshot.instanceId && state.epoch == snapshot.epoch &&
            state.selectedThreadId == snapshot.threadId && "thread.tool_output" in state.capabilities
        if (!current()) throw GatewayException("Session changed")
        val result = transport.rpc("thread.tool_output", JSONObject()
            .put("instance_id", snapshot.instanceId).put("epoch", snapshot.epoch)
            .put("thread_id", snapshot.threadId).put("call_id", call))
        if (!current() || result.getString("call_id") != call) throw GatewayException("Session changed")
        return result.getString("text") + if (result.optBoolean("truncated")) "\n… More output in Zed" else ""
    }

    private suspend fun loadSnapshot(id: String) {
        val transport = client ?: return
        val scope = listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, id)
        fun current() = scope == listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        if (!current()) return
        val params = JSONObject().put("thread_id", id)
        if ("thread.tool_output" in state.capabilities) params.put("compact_tools", true)
        if (state.snapshot?.threadId == id) params.put("tail_entry_count", 16)
        val result = transport.rpc("thread.snapshot", params)
        if (!current()) return
        checkIdentity(result)
        if (state.selectedThreadId != id) return
        val pageEntries = result.optJSONArray("entries_markdown").strings()
        val pageMeta = NativeEntryMeta.page(result.optJSONArray("entries_meta"), pageEntries.size)
        val pageStart = result.optInt("entry_start_index", 0)
        val pageEnd = result.optInt("entry_end_index", pageStart + pageEntries.size)
        val totalEntries = result.optInt("total_entries", pageEnd)
        if (pageStart < 0 || pageEnd != pageStart + pageEntries.size || totalEntries < pageEnd) {
            throw GatewayException("Invalid transcript page from desktop Zed.")
        }
        val old = state.snapshot
        if (old?.threadId == id && old.instanceId == state.instanceId && old.epoch == state.epoch && result.optInt("last_sequence") < old.lastSequence) return
        val canMerge = old?.instanceId == state.instanceId && old?.epoch == state.epoch && old?.threadId == id && pageStart >= old.entryStartIndex
            && pageStart <= old.entryStartIndex + old.entries.size
        val mergedStart = if (canMerge) old!!.entryStartIndex else pageStart
        val mergedEntries = if (canMerge) old!!.entries.take(pageStart - old.entryStartIndex) + pageEntries else pageEntries
        val mergedMeta = if (canMerge) {
            val prefixCount = pageStart - old!!.entryStartIndex
            val previous = old.entryMeta.takeIf { it.size == old.entries.size } ?: List(old.entries.size) { null }
            previous.take(prefixCount) + pageMeta
        } else pageMeta
        val approvalRows = result.optJSONArray("pending_approvals").objects() +
            result.optJSONArray("subagents").objects().flatMap { child ->
                child.optJSONArray("pending_approvals").objects()
            }
        val approvals = approvalRows.mapNotNull { row ->
            val approvalId = row.optString("approval_id"); if (approvalId.isBlank()) null else NativeApproval(
                approvalId, row.optIntOrNull("turn_id"), row.optString("tool_name", "Zed tool"),
                row.optString("display", "Permission requested"), row.opt("raw_input")?.takeUnless { it == JSONObject.NULL }?.toString(),
                row.optBoolean("details_truncated", true), row.optString("subagent_id").takeIf { it.isNotBlank() },
                row.optString("authorization_kind", "permission_grant"),
                row.optJSONObject("permission_options")?.optJSONArray("decisions").objects().mapNotNull { decision ->
                    val optionId = decision.optString("option_id")
                    if (optionId.isBlank()) null else NativeApprovalDecision(
                        optionId, decision.optString("label", "Choose"), decision.optString("option_kind", "unknown"),
                        decision.optIntOrNull("choice_index"),
                        decision.optJSONArray("selected_pattern_indices").integers(),
                        if (decision.isNull("action")) null else decision.optString("action").takeIf { it.isNotBlank() })
                })
        }
        state = state.copy(snapshot = ThreadSnapshot(
            id, result.optString("title").takeIf { it.isNotBlank() && it != "null" }
                ?: state.snapshot?.takeIf { it.threadId == id }?.title ?: state.threads.firstOrNull { it.id == id }?.title ?: "Untitled Agent thread", result.optString("status", "Unknown"),
            result.optIntOrNull("current_turn_id"), state.instanceId.orEmpty(), state.epoch.orEmpty(),
            result.optInt("last_sequence"), mergedEntries,
            mergedStart, totalEntries, mergedStart > 0,
            result.optJSONArray("activity_entries_markdown").strings(), result.optBoolean("truncated"),
            result.optBoolean("activity_truncated"), approvals,
            result.optJSONArray("rewind_points").objects().mapNotNull { row ->
                val clientId = row.optString("client_user_message_id")
                if (clientId.isBlank()) null else NativeRewindPoint(clientId, row.optInt("entry_index"), row.optInt("entries_removed"))
            }, result.optJSONArray("subagents").objects().mapNotNull { row ->
                val sessionId = row.optString("session_id")
                if (sessionId.isBlank()) null else NativeSubagent(sessionId, row.optString("title", row.optString("label", "Parallel agent")),
                    row.optString("status", "Unknown"), row.optIntOrNull("current_turn_id"), row.optJSONArray("entries_markdown").strings(), row.optInt("entry_start_index"), row.optInt("total_entries"), row.optBoolean("entries_truncated"))
            }.associateBy { it.id }.values.map { child ->
                val history = childHistory[child.id]
                val merged = if (history != null && history.scope == childScope() && history.start <= child.entryStartIndex && history.end >= child.entryStartIndex && history.end <= child.totalEntries)
                    child.copy(entries = history.entries.take(child.entryStartIndex - history.start) + child.entries, entryStartIndex = history.start, entriesTruncated = history.start > 0)
                else child
                childHistory[child.id] = ChildHistory(childScope(), merged.entryStartIndex, merged.entryStartIndex + merged.entries.size, merged.entries)
                merged
            }, agentError = NativeAgentError.decode(result), entryMeta = mergedMeta,
            activityPhase = result.optJSONObject("activity")?.optString("phase")))
        lastChildSnapshot = System.currentTimeMillis()
        approvalNotifications.update(state)
        approvalNotifications.notifyCompaction(state, id, state.snapshot?.currentTurnId,
            result.optJSONObject("activity")?.optString("phase").orEmpty())
        loadAuxiliaryState(id)
    }

    private suspend fun loadAuxiliaryState(id: String) {
        if (System.currentTimeMillis() - lastCommandsRefresh >= 5000) loadCommands(id)
        val activeClient = client ?: return
        val scope = listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, id)
        fun current() = scope == listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        if (!current()) return
        val base = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("thread_id", id)
        var elicitations = emptyList<NativeElicitation>()
        var queued = emptyList<NativeQueueEntry>()
        var review: NativeEditReview? = null
        var settings: NativeThreadSettings? = null
        var supportsImages = state.supportsImages
        if ("thread.elicitations" in state.capabilities) {
            val result = activeClient.rpc("thread.elicitations", JSONObject(base.toString()))
            if (!current()) return
            elicitations = result.optJSONArray("elicitations").objects().mapNotNull { row ->
                if (row.optString("status") != "pending") return@mapNotNull null
                val request = row.optJSONObject("request") ?: return@mapNotNull null
                val schema = request.optJSONObject("requestedSchema")
                val required = schema?.optJSONArray("required").strings().toSet()
                val properties = schema?.optJSONObject("properties")
                val fields = properties?.keys()?.asSequence()?.mapNotNull { name ->
                    val field = properties.optJSONObject(name) ?: return@mapNotNull null
                    val items = field.optJSONObject("items")
                    val choices = listOf(
                        field.optJSONArray("enum").strings(),
                        field.optJSONArray("oneOf").objects().mapNotNull { it.opt("const")?.toString() },
                        (items?.optJSONArray("enum")).strings(),
                        (items?.optJSONArray("oneOf")).objects().mapNotNull { it.opt("const")?.toString() },
                    ).flatten()
                    NativeElicitationField(name, field.optString("title", name), field.optString("type", "string"),
                        name in required, choices,
                        field.opt("default")?.takeIf { it != JSONObject.NULL && it !is JSONArray }?.toString(),
                        field.optJSONArray("default")?.strings(),
                        field.opt("minimum")?.let { (it as? Number)?.toDouble() }, field.opt("maximum")?.let { (it as? Number)?.toDouble() },
                        field.opt("minLength")?.let { (it as? Number)?.toInt() }, field.opt("maxLength")?.let { (it as? Number)?.toInt() })
                }?.sortedBy { it.id }?.toList().orEmpty()
                NativeElicitation(row.optString("elicitation_id"), request.optString("message", "Agent needs more information"),
                    request.optString("url").takeIf { it.isNotBlank() }, fields)
            }
        }
        if ("thread.queue" in state.capabilities) {
            val result = activeClient.rpc("thread.queue", JSONObject(base.toString()))
            if (!current()) return
            queued = result.optJSONArray("entries").objects().map { row ->
                NativeQueueEntry(row.optInt("index"), row.optString("preview", "Attachment"), row.optBoolean("steer"))
            }
        }
        if ("thread.edit_review" in state.capabilities && state.threads.firstOrNull { it.id == id }?.isExternalAcp != true) {
            val snapshot = state.snapshot?.takeIf { it.threadId == id }
            val result = activeClient.rpc("thread.edit_review", JSONObject(base.toString()))
            if (!current()) return
            if (snapshot != null && (result.optBoolean("pending") || !result.isNull("undo_token"))) {
                review = NativeEditReview(result.optInt("changed_files"), result.optInt("lines_added"),
                    result.optInt("lines_removed"), id, snapshot.instanceId, snapshot.epoch, snapshot.lastSequence,
                    if (result.isNull("undo_token")) null else result.getString("undo_token"))
            }
        }
        if ("thread.settings" in state.capabilities) {
            val result = activeClient.rpc("thread.settings", JSONObject(base.toString()))
            if (!current()) return
            val selected = result.optJSONObject("model")
            val usage = result.optJSONObject("context_usage")
            supportsImages = if (result.isNull("supports_images")) null else result.optBoolean("supports_images")
            settings = NativeThreadSettings(selected?.optString("id"), selected?.optString("provider_id"),
                result.optJSONArray("models").objects().mapNotNull { row ->
                    val modelId = row.optString("id"); val providerId = row.optString("provider_id")
                    if (modelId.isBlank() || providerId.isBlank()) null else NativeModelOption("$providerId\n$modelId", modelId, providerId, row.optString("name", modelId))
                }, usage?.optInt("used_tokens"), usage?.optInt("max_tokens"),
                result.optString("profile_id").takeIf { it.isNotBlank() && it != "null" }, result.optJSONArray("profiles").objects().mapNotNull { row ->
                    val profileId = row.optString("id"); if (profileId.isBlank()) null else NativeAgentProfile(profileId, row.optString("name", profileId))
                }, if (result.isNull("thinking_enabled")) null else result.optBoolean("thinking_enabled"), result.optBoolean("thinking_supported"), result.optBoolean("thinking_can_disable"), parseAgentSelectors(result))
        }
        if (current()) {
            state = state.copy(elicitations = elicitations, queuedMessages = queued, editReview = review,
                threadSettings = settings, supportsImages = supportsImages)
            approvalNotifications.notifyInputs(state, id, elicitations.map { it.id })
        }
    }

    fun respondElicitation(item: NativeElicitation, action: String, content: JSONObject = JSONObject()) = viewModelScope.launch {
        val threadId = state.selectedThreadId ?: return@launch
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, threadId)
        val key = (scope + item.id).joinToString("\n")
        if (!state.live || "elicitation.respond" !in state.capabilities || key in state.resolvingElicitations || state.elicitations.none { it.id == item.id }) return@launch
        val rpcClient = client ?: return@launch
        state = state.copy(resolvingElicitations = state.resolvingElicitations + key)
        fun current() = scope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        try {
            val result = rpcClient.rpc("elicitation.respond", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("thread_id", threadId).put("elicitation_id", item.id).put("action", action).put("content", content))
            if (current()) {
                require(result.optString("outcome") == "resolved") { "Zed did not confirm this response." }
                loadAuxiliaryState(threadId)
            }
        } catch (error: Exception) { if (current()) state = state.copy(issue = error.message.orEmpty()) }
        finally { state = state.copy(resolvingElicitations = state.resolvingElicitations - key) }
    }

    fun clearQueue() = viewModelScope.launch {
        val threadId = state.selectedThreadId ?: return@launch
        try { client?.rpc("thread.queue.clear", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("thread_id", threadId)); loadAuxiliaryState(threadId) }
        catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }

    fun resolveEditReview(review: NativeEditReview, action: String) = viewModelScope.launch {
        if (!state.live || "thread.edit_review.respond" !in state.capabilities || review != state.editReview ||
            review.threadId != state.selectedThreadId || !review.matches(state.snapshot)) return@launch
        try {
            client?.rpc("thread.edit_review.respond", JSONObject().put("instance_id", review.instanceId)
                .put("epoch", review.epoch).put("thread_id", review.threadId).put("action", action)
                .put("undo_token", if (action == "undo_reject") review.undoToken else null)
                .put("expected_last_sequence", review.sequence))
            if (review.threadId == state.selectedThreadId) loadAuxiliaryState(review.threadId)
        } catch (error: Exception) { if (review.threadId == state.selectedThreadId) state = state.copy(issue = error.message.orEmpty()) }
    }

    fun rewind(point: NativeRewindPoint) = viewModelScope.launch {
        val threadId = state.selectedThreadId ?: return@launch
        try {
            client?.rpc("thread.rewind", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("thread_id", threadId).put("client_user_message_id", point.id)
                .put("expected_last_sequence", state.snapshot?.lastSequence ?: 0))
            state = state.copy(snapshot = null)
            loadSnapshot(threadId)
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }

    private data class ChildHistory(val scope: List<Any?>, val start: Int, val end: Int, val entries: List<String>)
    private var lastChildSnapshot = 0L
    private val childHistory = mutableMapOf<String, ChildHistory>()
    var loadingChildHistory by mutableStateOf(false)
        private set
    private fun childScope(): List<Any?> = listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)

    fun loadEarlierSubagent(childId: String) = viewModelScope.launch {
        val child = state.snapshot?.subagents?.firstOrNull { it.id == childId } ?: return@launch
        val threadId = state.selectedThreadId ?: return@launch
        val activeClient = client ?: return@launch
        if (loadingChildHistory || child.entryStartIndex <= 0) return@launch
        val scope = childScope(); loadingChildHistory = true
        try {
            val result = activeClient.rpc("thread.history", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("thread_id", threadId).put("subagent_id", childId).put("before_entry_index", child.entryStartIndex))
            if (scope != childScope() || result.optString("thread_id") != threadId || result.optString("subagent_id") != childId) return@launch
            val start = result.optInt("entry_start_index", -1); val end = result.optInt("entry_end_index", -1)
            val entries = result.optJSONArray("entries_markdown").strings()
            if (start < 0 || end != child.entryStartIndex || start + entries.size != end) return@launch
            childHistory[childId] = ChildHistory(scope, start, child.entryStartIndex + child.entries.size, entries + child.entries)
            loadSnapshot(threadId)
        } catch (error: Exception) { if (scope == childScope()) state = state.copy(issue = error.message.orEmpty()) }
        finally { loadingChildHistory = false }
    }

    fun cancelSubagent(subagent: NativeSubagent) = viewModelScope.launch {
        val threadId = state.selectedThreadId ?: return@launch
        val turnId = subagent.currentTurnId ?: return@launch
        try { client?.rpc("subagent.cancel", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
            .put("thread_id", threadId).put("subagent_id", subagent.id).put("turn_id", turnId)); loadSnapshot(threadId) }
        catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }

    fun selectModel(option: NativeModelOption) = updateAgentSettings(modelOption = option)

    fun updateAgentSettings(modelOption: NativeModelOption? = null, profileId: String? = null, thinking: Boolean? = null,
                            selection: Pair<AgentSelector, String>? = null) = viewModelScope.launch {
        val threadId = state.selectedThreadId ?: return@launch
        val frozenClient = client ?: return@launch
        if (!state.live || state.snapshot?.threadId != threadId || state.snapshot?.status != "Idle" || state.updatingModel ||
            "thread.settings.update" !in state.capabilities) return@launch
        val settings = state.threadSettings ?: return@launch
        if (state.readOnly || listOfNotNull(modelOption, profileId, thinking, selection).size != 1) return@launch
        if (selection != null && (selection.first !in settings.selectors || !selection.first.accepts(selection.second))) return@launch
        if (modelOption != null && modelOption !in settings.models) return@launch
        if (profileId != null && settings.profiles.none { it.id == profileId }) return@launch
        if (thinking != null && (!settings.thinkingSupported || (!thinking && !settings.thinkingCanDisable))) return@launch
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, threadId)
        fun current() = scope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        state = state.copy(updatingModel = true)
        try {
            frozenClient.rpc("thread.settings.update", JSONObject().put("instance_id", scope[2]).put("epoch", scope[3])
                .put("thread_id", threadId).apply {
                    selection?.let { (selector, value) ->
                        put("selector_id", selector.id)
                        put("selector_revision", selector.revision)
                        put("value_id", value)
                    }
                    modelOption?.let { put("provider_id", it.providerId); put("model_id", it.modelId) }
                    profileId?.let { put("profile_id", it) }; thinking?.let { put("thinking_enabled", it) }
                })
            if (current()) loadAuxiliaryState(threadId)
        } catch (error: Exception) { if (current()) state = state.copy(issue = error.message.orEmpty()) }
        finally { state = state.copy(updatingModel = false) }
    }

    fun loadProjectContext(openDiff: Boolean = false) = viewModelScope.launch {
        val threadId = state.selectedThreadId ?: return@launch
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, threadId)
        fun current() = scope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        state = state.copy(projectFilesLoading = true, projectFilesError = "")
        try {
            val info = client!!.rpc("instance.info")
            if (!current()) return@launch
            checkIdentity(info)
            state = state.copy(capabilities = info.optJSONArray("capabilities").strings().toSet())
            val base = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("thread_id", threadId)
            var files = state.projectFiles; var entries = state.changes
            var revision: String? = null
            var branch = ""
            var terminals = emptyList<NativeTerminal>(); var configuredTasks = state.configuredTasks; var debuggerCatalog = state.debuggerCatalog; var debuggerSessions = state.debuggerSessions
            if ("project.files" in state.capabilities) {
                val result = client!!.rpc("project.files", JSONObject(base.toString()))
                if (!current()) return@launch
                files = result.optJSONArray("entries").objects().mapNotNull { row ->
                    val path = row.optString("path"); if (path.isBlank()) null else NativeProjectFile(path, row.optString("kind", "file"), row.optIntOrNull("size")) }
                state = state.copy(projectFiles = files, projectFilesTruncated = result.optBoolean("truncated"), projectFilesLoading = false)
            }
            if ("changes.snapshot" in state.capabilities) {
                val result = client!!.rpc("changes.snapshot", JSONObject(base.toString()))
                revision = result.optJSONObject("repository")?.optString("revision")
                branch = result.optJSONObject("repository")?.opt("branch") as? String ?: ""
                entries = result.optJSONArray("entries").objects().mapNotNull { row -> val path = row.optString("path"); if (path.isBlank()) null else NativeChange(path, row.optString("status", "changed"), row.optString("staging", "unstaged")) }
            }
            if ("terminal.list" in state.capabilities) {
                terminals = client!!.rpc("terminal.list", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch))
                    .optJSONArray("terminals").objects().mapNotNull(::decodeTerminal)
            }
            configuredTasks = if ("task.catalog" in state.capabilities) {
                client!!.rpc("task.catalog", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch))
                    .optJSONArray("tasks").objects().mapNotNull { row ->
                        val id = row.optString("task_id"); val label = row.optString("label")
                        if (id.isBlank() || label.isBlank()) null else NativeConfiguredTask(id, label, row.optString("source", "project"))
                    }
            } else emptyList()
            debuggerCatalog = if ("debugger.catalog" in state.capabilities) {
                client!!.rpc("debugger.catalog", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch))
                    .optJSONArray("scenarios").objects().mapNotNull { row ->
                        val id = row.optString("scenario_id"); val label = row.optString("label")
                        if (id.isBlank() || label.isBlank()) null else NativeDebugScenario(id, label, row.optString("adapter", "DAP"), row.optString("source", "project"))
                    }
            } else emptyList()
            debuggerSessions = if ("debugger.snapshot" in state.capabilities) {
                client!!.rpc("debugger.snapshot", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch))
                    .optJSONArray("sessions").objects().mapNotNull(::decodeDebuggerSession)
            } else emptyList()
            if (!current()) return@launch
            val staleDiff = revision != state.changesRevision && state.previewTitle == "Working tree diff"
            state = state.copy(projectFiles = files, changes = entries, changesRevision = revision, changesBranch = branch, terminals = terminals,
                previewTitle = if (staleDiff) "" else state.previewTitle,
                previewContent = if (staleDiff) "" else state.previewContent,
                previewLoading = if (staleDiff) false else state.previewLoading,
                previewTruncated = if (staleDiff) false else state.previewTruncated,
                terminalSnapshot = state.terminalSnapshot?.takeIf { snapshot -> terminals.any { it.id == snapshot.terminal.id } },
                configuredTasks = configuredTasks, debuggerCatalog = debuggerCatalog, debuggerSessions = debuggerSessions)
            if (openDiff && revision != null && entries.isNotEmpty()) loadDiff()
            if (state.terminalSnapshot == null) {
                val remembered = preferences.getString(terminalRecoveryKey(), null)
                terminals.firstOrNull { it.id == remembered }?.let { loadTerminal(it) }
            }
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (error: Exception) { if (current()) state = state.copy(issue = error.message.orEmpty(),
            projectFilesError = if (state.projectFilesLoading) error.message ?: "Project catalog unavailable." else state.projectFilesError) }
        finally { if (current()) state = state.copy(projectFilesLoading = false) }
    }
    suspend fun transferClipboard(text: String? = null): String? {
        val method = if (text == null) "clipboard.read" else "clipboard.write"
        val transport = client ?: return null
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        if (method !in state.capabilities || state.selectedThreadId == null) { state = state.copy(issue = "Enable Remote Clipboard in desktop ZedLink settings."); return null }
        if (text != null && (text.toByteArray().size > 65536 || text.contains('\u0000'))) { state = state.copy(issue = "Clipboard exceeds 64 KiB or contains a null character."); return null }
        return try {
            val params = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("thread_id", state.selectedThreadId)
            if (text != null) params.put("text", text)
            val result = transport.rpc(method, params)
            if (transport !== client || scope != listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)) return null
            if (text != null) text else result.getString("text").also { require(it.toByteArray().size <= 65536) }
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()); null }
    }
    private fun terminalRecoveryKey() = "terminal.${state.profile?.gatewayId}.${state.targetId}.${state.instanceId}.${state.epoch}"
    private var requestedTerminalId: String? = null
    private var requestedTerminalSize: Triple<String, Int, Int>? = null
    fun createTerminal() = viewModelScope.launch {
        val transport = client ?: return@launch
        val thread = state.selectedThreadId ?: return@launch
        if (!state.live || state.creatingTerminal || "terminal.create" !in state.capabilities) return@launch
        val scope = projectAccessScope(state)
        val receiptKey = "terminal-create.${scope.joinToString(".")}"
        val requestId = preferences.getString(receiptKey, null) ?: UUID.randomUUID().toString()
        state = state.copy(creatingTerminal = true)
        try {
            val saved = withContext(Dispatchers.IO) { preferences.edit().putString(receiptKey, requestId).commit() }
            if (!saved) throw GatewayException("Cannot save terminal creation receipt. Nothing was sent.")
            val params = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("thread_id", thread)
            repeat(10) {
                if (scope != projectAccessScope(state) || transport !== client || !state.live || "terminal.create" !in state.capabilities) return@launch
                val result = transport.rpc("terminal.create", params, requestId)
                if (scope != projectAccessScope(state) || transport !== client) return@launch
                if (result.optString("outcome") == "ready") {
                    val terminal = result.optJSONObject("terminal")?.let(::decodeTerminal)
                        ?: throw GatewayException("Invalid terminal creation response. Check desktop Zed.")
                    state = state.copy(terminals = state.terminals.filterNot { it.id == terminal.id } + terminal)
                    loadTerminal(terminal).join()
                    preferences.edit().remove(receiptKey).apply()
                    return@launch
                }
                if (result.optString("outcome") != "pending") throw GatewayException("Terminal creation result is unknown. Check desktop Zed.")
                delay(500)
            }
            state = state.copy(issue = "Terminal is still starting. Tap New terminal again to check the same request.")
        } catch (error: CancellationException) { throw error }
        catch (error: Exception) {
            if (scope == projectAccessScope(state)) state = state.copy(issue = "${error.message.orEmpty()} New terminal will check the same request; it will not create a duplicate.")
        } finally { state = state.copy(creatingTerminal = false) }
    }

    fun loadTerminal(terminal: NativeTerminal, refresh: Boolean = false): Job = viewModelScope.launch {
        if (refresh && requestedTerminalId != terminal.id) return@launch
        if (!refresh) {
            requestedTerminalId = terminal.id
            if (state.terminalSnapshot?.terminal?.id != terminal.id) state = state.copy(terminalSnapshot = null,
                terminalInputPending = false, terminalInputUncertain = false, terminalDelivery = "", terminalAcceptedDraft = null)
        }
        val transport = client ?: return@launch
        val recoveryKey = terminalRecoveryKey()
        try {
        val result = transport.rpc("terminal.snapshot", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("terminal_id", terminal.id))
        if (requestedTerminalId != terminal.id || transport !== client || recoveryKey != terminalRecoveryKey() || state.terminals.none { it.id == terminal.id }) return@launch
        val decoded = result.optJSONObject("terminal")?.let(::decodeTerminal) ?: throw GatewayException("Zed returned an invalid terminal snapshot.")
        val runs = result.optJSONArray("styled_runs") ?: JSONArray()
        val styles = (0 until minOf(runs.length(), 2048)).mapNotNull { index ->
            val row = runs.optJSONObject(index) ?: return@mapNotNull null
            NativeTerminalRun(row.optString("text"), row.optString("foreground"), row.optString("background"), row.optBoolean("bold"), row.optBoolean("italic"), row.optBoolean("underline"), row.optBoolean("dim"))
        }
        preferences.edit().putString(recoveryKey, terminal.id).apply()
        val next = state.copy(terminalSnapshot = NativeTerminalSnapshot(decoded, result.optString("content"), result.optBoolean("truncated"), styles))
        val uncertain = terminalPreferences.getString("delivery.${terminalDraftKey(next)}", null) != null
        state = next.copy(terminalInputUncertain = uncertain && !next.terminalInputPending,
            terminalDelivery = if (uncertain && !next.terminalInputPending) "Delivery unknown. Check desktop Zed before sending more input." else next.terminalDelivery)
    } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) } }
    private val terminalInputMutex = Mutex()
    private var terminalInputGeneration = 0
    fun sendTerminalInput(input: String, appendReturn: Boolean = true, draft: String? = null): kotlinx.coroutines.Deferred<Boolean> {
        val terminal = state.terminalSnapshot?.terminal
        val instance = state.instanceId
        val epoch = state.epoch
        val transport = client
        val generation = terminalInputGeneration
        val draftKey = terminalDraftKey(state)
        return viewModelScope.async {
            terminalInputMutex.withLock {
                if (generation != terminalInputGeneration || state.terminalInputUncertain || state.terminalInputPending || terminal == null || transport == null || !state.live || input.isEmpty() || "terminal.input" !in state.capabilities ||
                    instance != state.instanceId || epoch != state.epoch || transport !== client || terminal.id != state.terminalSnapshot?.terminal?.id) return@withLock false
                state = state.copy(terminalInputPending = true, terminalDelivery = "Sending terminal input…", terminalAcceptedDraft = null)
                try {
                    val recorded = withContext(Dispatchers.IO) { terminalPreferences.edit().putString("delivery.$draftKey", "pending").commit() }
                    if (!recorded || instance != state.instanceId || epoch != state.epoch || transport !== client ||
                        terminal.id != state.terminalSnapshot?.terminal?.id || !state.live || "terminal.input" !in state.capabilities) {
                        terminalPreferences.edit().remove("delivery.$draftKey").apply()
                        if (terminalDraftKey(state) == draftKey) state = state.copy(terminalDelivery = "Input not sent. Reconnect or check device storage.", issue = "Input not sent. Your draft is retained.")
                        return@withLock false
                    }
                    val params = JSONObject().put("instance_id", instance).put("epoch", epoch)
                        .put("terminal_id", terminal.id).put("input", if (appendReturn) "$input\r" else input)
                    requestedTerminalSize?.takeIf { it.first == terminal.id }?.let { size ->
                        params.put("columns", size.second).put("rows", size.third)
                    }
                    val accepted = transport.rpc("terminal.input", params, UUID.randomUUID().toString())
                    if (accepted.optString("outcome") != "accepted") throw GatewayException("Zed did not confirm terminal input.")
                    val savedDraft = terminalPreferences.getString(draftKey, "")
                    terminalPreferences.edit().remove("delivery.$draftKey").apply {
                        if (draft != null && savedDraft == draft) remove(draftKey)
                    }.apply()
                    if (instance != state.instanceId || epoch != state.epoch || transport !== client || terminal.id != state.terminalSnapshot?.terminal?.id) return@withLock false
                    state = state.copy(terminalDelivery = "Input accepted by Zed", terminalAcceptedDraft = draft, terminalInputUncertain = false,
                        issue = if (state.issue.startsWith("Terminal input rejected.") || state.issue.startsWith("Terminal delivery unknown.")) "" else state.issue)
                    loadTerminal(terminal, refresh = true)
                    true
                } catch (cancelled: CancellationException) {
                    if (terminalDraftKey(state) == draftKey) state = state.copy(terminalInputUncertain = true, terminalDelivery = "Delivery unknown. Check desktop Zed before sending more input.")
                    throw cancelled
                }
                catch (error: Exception) {
                    terminalInputGeneration += 1
                    val rejected = terminalInputRejected((error as? GatewayException)?.code)
                    if (rejected) terminalPreferences.edit().remove("delivery.$draftKey").apply()
                    else terminalPreferences.edit().putString("delivery.$draftKey", "unknown").apply()
                    if (instance == state.instanceId && epoch == state.epoch && transport === client && terminal.id == state.terminalSnapshot?.terminal?.id) {
                        val message = if (rejected) "Terminal input rejected. Your draft is retained: ${error.message.orEmpty()}"
                            else "Terminal delivery unknown. Your draft is retained. Check desktop Zed before resending; the command may have run: ${error.message.orEmpty()}"
                        state = state.copy(issue = message, terminalDelivery = message, terminalInputUncertain = !rejected,
                            capabilities = if ((error as? GatewayException)?.code == "UNSUPPORTED_CAPABILITY") state.capabilities - "terminal.input" else state.capabilities)
                    }
                    false
                } finally {
                    if (terminalDraftKey(state) == draftKey) state = state.copy(terminalInputPending = false)
                }
            }
        }
    }
    fun acknowledgeTerminalDelivery() {
        if (state.terminalInputPending || !state.terminalInputUncertain) return
        terminalPreferences.edit().remove("delivery.${terminalDraftKey(state)}").apply()
        state = state.copy(terminalInputUncertain = false, terminalDelivery = "Previous input reviewed. Nothing was resent.",
            issue = if (state.issue.startsWith("Terminal delivery unknown.")) "" else state.issue)
    }
    fun resizeTerminal(columns: Int, rows: Int) = viewModelScope.launch {
        val terminal = state.terminalSnapshot?.terminal ?: return@launch
        val transport = client ?: return@launch
        val safeColumns = columns.coerceIn(24, 120)
        val safeRows = rows.coerceIn(8, 80)
        val requested = Triple(terminal.id, safeColumns, safeRows)
        if (!state.live || "terminal.resize" !in state.capabilities || requestedTerminalSize == requested) return@launch
        requestedTerminalSize = requested
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, terminal.id)
        try {
            transport.rpc("terminal.resize", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("terminal_id", terminal.id).put("columns", safeColumns).put("rows", safeRows), UUID.randomUUID().toString())
            if (transport === client && scope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.terminalSnapshot?.terminal?.id)) {
                delay(100)
                loadTerminal(terminal, refresh = true)
            }
        } catch (error: Exception) {
            if ((error as? GatewayException)?.code == "UNSUPPORTED_CAPABILITY") {
                state = state.copy(capabilities = state.capabilities - "terminal.resize")
            } else if (transport === client) state = state.copy(issue = "Could not fit the terminal to this screen: ${error.message.orEmpty()}")
        }
    }
    fun stopTerminalTask() = viewModelScope.launch {
        val terminal = state.terminalSnapshot?.terminal ?: return@launch
        if ("task.stop" !in state.capabilities) return@launch
        try {
            client!!.rpc("task.stop", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("terminal_id", terminal.id), UUID.randomUUID().toString())
            delay(150); loadProjectContext(); loadTerminal(terminal, refresh = true)
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }
    private fun decodeTerminal(row: JSONObject): NativeTerminal? {
        val id = row.optString("terminal_id"); if (id.isBlank()) return null
        val task = row.optJSONObject("task")
        return NativeTerminal(id, row.optString("title", "Terminal"), row.optString("working_directory").takeIf { it.isNotBlank() },
            task?.optString("label")?.takeIf { it.isNotBlank() }, task?.optJSONObject("status")?.optString("state")?.takeIf { it.isNotBlank() })
    }
    fun runConfiguredTask(task: NativeConfiguredTask) = viewModelScope.launch {
        if ("task.run" !in state.capabilities) return@launch
        try {
            client!!.rpc("task.run", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("task_id", task.id), UUID.randomUUID().toString())
            delay(250); loadProjectContext()
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }
    fun controlDebugger(session: NativeDebuggerSession, action: String, thread: NativeDebuggerThread? = null) = viewModelScope.launch {
        if ("debugger.control" !in state.capabilities) return@launch
        val params = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
            .put("session_id", session.id).put("action", action)
        if (thread != null) params.put("thread_id", thread.id)
        try {
            client!!.rpc("debugger.control", params, UUID.randomUUID().toString())
            delay(180); loadProjectContext()
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }
    fun launchDebugger(scenario: NativeDebugScenario) = viewModelScope.launch {
        if ("debugger.launch" !in state.capabilities) return@launch
        try {
            client!!.rpc("debugger.launch", JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("scenario_id", scenario.id), UUID.randomUUID().toString())
            delay(350); loadProjectContext()
        } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) }
    }
    private fun decodeDebuggerSession(row: JSONObject): NativeDebuggerSession? {
        val id = row.optString("session_id"); if (id.isBlank()) return null
        val capabilities = row.optJSONObject("capabilities")
        val threads = row.optJSONArray("threads").objects().mapNotNull { thread ->
            if (!thread.has("thread_id")) null else NativeDebuggerThread(thread.optLong("thread_id"),
                thread.optString("name", "Thread ${thread.optLong("thread_id")}"), thread.optString("status", "unknown"))
        }
        return NativeDebuggerSession(id, row.optString("label", "Debugger"), row.optString("adapter", "DAP"),
            row.optBoolean("terminated"), capabilities?.optBoolean("restart") ?: false,
            capabilities?.optBoolean("step_back") ?: false, threads)
    }
    fun loadDirectory(path: String) = viewModelScope.launch {
        val request = ++directoryRequest
        val scope = projectAccessScope(state)
        fun current() = request == directoryRequest && scope == projectAccessScope(state)
        state = state.copy(projectFolderEntries = null, projectFolderPath = path, projectFolderTruncated = false,
            projectFolderLoading = true, projectFolderError = "")
        val transport = client
        val unavailable = when {
            !state.live || transport == null -> "Reconnect to browse this workspace."
            state.selectedThreadId == null -> "Open an exposed session to browse its project."
            "project.directory" !in state.capabilities && "project.files" !in state.capabilities -> "Enable project file access in desktop ZedLink settings."
            else -> null
        }
        if (unavailable != null) {
            state = state.copy(projectFolderLoading = false, projectFolderError = unavailable)
            return@launch
        }
        if ("project.directory" !in state.capabilities) {
            val prefix = if (path.isEmpty()) "" else "$path/"
            state = state.copy(projectFolderLoading = false, projectFolderEntries = state.projectFiles.filter {
                it.id.startsWith(prefix) && !it.id.removePrefix(prefix).contains('/')
            }, projectFolderTruncated = state.projectFilesTruncated)
            return@launch
        }
        try {
            val result = transport!!.rpc("project.directory", JSONObject().put("instance_id", scope[2]).put("epoch", scope[3]).put("thread_id", scope[4]).put("path", path))
            if (!current()) return@launch
            if (result.optString("directory") != path || result.optJSONArray("entries") == null) throw GatewayException("Invalid directory listing")
            val files = result.optJSONArray("entries").objects().mapNotNull { row ->
                val name = row.optString("path"); if (name.isBlank()) null else NativeProjectFile(name, row.optString("kind", "file"), row.optIntOrNull("size")) }
            state = state.copy(projectFolderEntries = files, projectFolderLoading = false, projectFolderTruncated = result.optBoolean("truncated"))
        } catch (cancelled: CancellationException) {
            if (current()) state = state.copy(projectFolderLoading = false)
            throw cancelled
        } catch (error: Exception) {
            if (current()) state = state.copy(projectFolderLoading = false, projectFolderError = error.message ?: "Folder unavailable.")
        }
    }
    private val imageRequests = kotlinx.coroutines.sync.Semaphore(2)

    internal suspend fun fetchImage(source: ImageSource, thumbnail: Boolean): ImagePayload {
        val transport = checkNotNull(client)
        fun current() = transport === client && state.live && projectAccessScope(state) == source.scope &&
            source.method in state.capabilities
        imageRequests.acquire()
        try {
            check(current())
            val params = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("thread_id", state.selectedThreadId).put("thumbnail", thumbnail)
            if (source.page != null) params.put("url", source.page)
            else if (source.path != null) params.put("path", source.path)
            else params.put("entry_index", source.entryIndex).put("image_id", source.id)
            val result = transport.rpc(source.method, params)
            val payload = withContext(Dispatchers.Default) { decodeImagePayload(result) }
            check(current())
            return payload
        } finally {
            imageRequests.release()
        }
    }

    internal suspend fun performWorkspaceOperation(item: WorkspaceOperation, text: String) {
        val transport = client ?: throw GatewayException("No connection.")
        fun current() = transport === client && state.live && !state.readOnly &&
            item.scope == projectAccessScope(state) && item.action.method in state.capabilities
        val params = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
            .put("thread_id", state.selectedThreadId).put("revision", item.revision)
        if (item.action == WorkspaceAction.EDIT) {
            params.put("path", item.target).put("content", text)
        } else {
            params.put("action", item.action.name.lowercase()).put("branch", item.target)
                .put("value", if (item.action.method == "changes.sync") "origin" else text)
        }
        repeat(45) {
            if (!current()) throw GatewayException("Workspace changed.")
            val result = transport.rpc(item.action.method, params, item.id)
            if (!current()) throw GatewayException("Workspace changed.")
            when (result.optString("outcome")) {
                "succeeded" -> {
                    if (item.action == WorkspaceAction.EDIT) previewFile(item.target) else loadProjectContext()
                    return
                }
                "running" -> delay(450)
                else -> throw GatewayException("Result unknown.")
            }
        }
        throw GatewayException("Result unknown.")
    }

    fun previewFile(path: String) = viewModelScope.launch {
        val scope = projectAccessScope(state)
        val request = ++previewRequest
        state = state.copy(previewTitle = path, previewContent = "", previewReadable = false, previewLoading = true, previewTruncated = false, previewError = "")
        fun current() = request == previewRequest && scope == projectAccessScope(state)
        val transport = client
        val unavailable = when {
            !state.live || transport == null -> "Reconnect to read this file."
            state.selectedThreadId == null -> "Open an exposed session first."
            "project.file" !in state.capabilities -> "File reading is unavailable. Enable project file access in desktop ZedLink settings."
            else -> null
        }
        if (unavailable != null) {
            state = state.copy(previewLoading = false, previewError = unavailable)
            return@launch
        }
        try {
            val result = transport!!.rpc("project.file", JSONObject().put("instance_id", scope[2]).put("epoch", scope[3]).put("thread_id", scope[4]).put("path", path))
            if (!current()) return@launch
            if (result.optString("path") != path || result.opt("content") !is String) throw GatewayException("Invalid file preview")
            state = state.copy(previewContent = result.getString("content"), previewRevision = result.opt("revision") as? String, previewReadable = true, previewLoading = false, previewTruncated = result.optBoolean("truncated"))
        } catch (cancelled: CancellationException) {
            if (current()) state = state.copy(previewLoading = false)
            throw cancelled
        } catch (error: Exception) {
            if (current()) state = state.copy(previewLoading = false, previewError = error.message ?: "File unavailable.")
        }
    }
    fun toggleContextPath(path: String) {
        if (path in state.contextPaths) {
            state = state.copy(contextPaths = state.contextPaths - path)
        } else if (state.live && state.selectedThreadId != null && "project.file" in state.capabilities && "thread.attachments" in state.capabilities &&
            path == state.previewTitle && state.previewReadable && !state.previewTruncated && state.previewError.isBlank()) {
            state = state.copy(contextPaths = state.contextPaths + path, contextScope = projectAccessScope(state))
        }
    }
    fun loadDiff() = viewModelScope.launch {
        val activeClient = client ?: return@launch
        val revision = state.changesRevision ?: return@launch
        val scope = listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)
        if (!state.live || "changes.diff" !in state.capabilities) return@launch
        fun current() = scope == listOf(state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId) && revision == state.changesRevision && activeClient === client
        state = state.copy(previewTitle = "Working tree diff", previewContent = "", previewLoading = true, previewTruncated = false)
        try {
            repeat(40) {
                val result = activeClient.rpc("changes.diff", JSONObject().put("instance_id", scope[2]).put("epoch", scope[3])
                    .put("thread_id", scope[4]).put("revision", revision))
                if (!current()) return@launch
                if (result.optString("revision") != revision) throw GatewayException("Diff revision changed. Refresh Changes.")
                when (result.optString("outcome")) {
                    "ready" -> {
                        state = state.copy(previewContent = result.optString("diff").ifEmpty { "No textual diff at this revision." },
                            previewLoading = false, previewTruncated = result.optBoolean("truncated"))
                        return@launch
                    }
                    "loading" -> delay(250)
                    else -> throw GatewayException("Diff is unavailable at this revision.")
                }
            }
            throw GatewayException("Diff is still loading. Refresh again to check its status.")
        } catch (error: CancellationException) { throw error }
        catch (error: Exception) { if (current()) state = state.copy(issue = error.message.orEmpty(), previewLoading = false) }
    }
    fun mutateChange(change: NativeChange) = viewModelScope.launch { try {
        val method = if (change.staging == "staged") "changes.unstage" else "changes.stage"
        client!!.rpc(method, JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch).put("thread_id", state.selectedThreadId)
            .put("revision", state.changesRevision).put("paths", JSONArray(listOf(change.id))), UUID.randomUUID().toString())
        loadProjectContext()
    } catch (error: Exception) { state = state.copy(issue = error.message.orEmpty()) } }

    fun refreshCommands() = viewModelScope.launch {
        val id = state.selectedThreadId ?: return@launch
        val scope = listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, id)
        runCatching { loadCommands(id) }.onFailure {
            if (scope == listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)) state = state.copy(issue = it.message.orEmpty())
        }
    }

    private suspend fun loadCommands(id: String) {
        if ("thread.commands" !in state.capabilities) return
        val scope = listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, id)
        val result = client!!.rpc("thread.commands", JSONObject().put("instance_id", state.instanceId)
            .put("epoch", state.epoch).put("thread_id", id))
        if (scope != listOf(connectionGeneration, state.profile?.gatewayId, state.targetId, state.instanceId, state.epoch, state.selectedThreadId)) return
        lastCommandsRefresh = System.currentTimeMillis()
        state = state.copy(commands = result.optJSONArray("commands").objects().mapNotNull { row ->
            val name = row.optString("name"); if (name.isBlank()) null else NativeCommand(name,
                row.optString("description", "Zed Agent command"), row.optString("category", "agent"),
                row.optBoolean("requires_argument"), row.optString("input_hint").takeIf { it.isNotBlank() && it != "null" },
                row.optString("execution", "prompt"), row.optString("confirmation").takeIf { it.isNotBlank() }, row.optString("warning").takeIf { it.isNotBlank() && it != "null" })
        }.sortedBy { it.name })
    }

    private fun checkIdentity(result: JSONObject) {
        if (result.optString("instance_id") != state.instanceId || result.optString("epoch") != state.epoch) {
            throw GatewayException("Desktop Zed restarted. Reconnect before sending.")
        }
    }

    fun expiredNotification() {
        state = state.copy(issue = "This notification expired or was already opened. Open the session to review current requests.")
    }
    fun handleApprovalNotification(data: Map<String, String>, action: String) = viewModelScope.launch {
        fun matches() = data["gateway"] == state.profile?.gatewayId && data["target"] == state.targetId &&
            data["instance"] == state.instanceId && data["epoch"] == state.epoch
        // A notification can cold-start the app before its saved connection has loaded.
        for (attempt in 0 until 80) {
            if (!state.connecting) break
            delay(250)
        }
        if (state.connecting) {
            state = state.copy(issue = "Connection is still restoring. Open the session to review current requests.")
            return@launch
        }
        val thread = data["thread"] ?: return@launch
        if (!matches() || state.threads.none { it.id == thread }) {
            state = state.copy(issue = "This notification belongs to an older or different connection. Open the session to review current requests.")
            return@launch
        }
        selectThread(thread).join()
        if (!matches() || !state.live || state.issue.isNotBlank() || state.selectedThreadId != thread || state.snapshot == null) return@launch
        if (action != "approve" && action != "deny") return@launch
        val approval = state.snapshot?.approvals?.firstOrNull { it.id == data["approval"] && it.turnId.toString() == data["turn"] && it.subagentId.orEmpty() == data["child"] }
        val kind = if (action == "approve") "allow_once" else "reject_once"
        val decision = approval?.decisions?.firstOrNull { it.optionId == data["option"] && it.optionKind == kind && it.choiceIndex == null && it.selectedPatternIndices.isEmpty() && it.action == null }
        if (approval == null || decision == null || approval.detailsTruncated || approval.authorizationKind != "permission_grant") {
            state = state.copy(issue = "This approval changed or was already resolved. Review the current session.")
            return@launch
        }
        respondApproval(approval, decision).join()
    }

    fun respondApproval(approval: NativeApproval, decision: NativeApprovalDecision) = viewModelScope.launch {
        val activeClient = client ?: return@launch
        val threadId = state.selectedThreadId ?: return@launch
        val turnId = approval.turnId ?: return@launch
        if (!state.live || state.readOnly || "approval.respond" !in state.capabilities ||
            state.snapshot?.instanceId != state.instanceId || state.snapshot?.epoch != state.epoch ||
            state.snapshot?.threadId != threadId || state.snapshot?.approvals?.contains(approval) != true ||
            decision !in approval.decisions || !resolvingApprovals.add(approval)) return@launch
        val scope = projectAccessScope(state)
        fun current() = activeClient === client && scope == projectAccessScope(state)
        try {
            val params = JSONObject().put("instance_id", state.instanceId).put("epoch", state.epoch)
                .put("thread_id", threadId).put("turn_id", turnId)
                .put("approval_id", approval.id).put("option_id", decision.optionId)
            decision.choiceIndex?.let { params.put("choice_index", it) }
            if (decision.selectedPatternIndices.isNotEmpty()) {
                params.put("selected_pattern_indices", JSONArray(decision.selectedPatternIndices))
            }
            approval.subagentId?.let { params.put("subagent_id", it) }
            val result = activeClient.rpc("approval.respond", params)
            if (!current()) return@launch
            if (result.optString("outcome") != "resolved") throw GatewayException("Zed returned an invalid approval state.")
            state = state.copy(delivery = "Sent “${decision.displayLabel}” to desktop Zed.", issue = "")
            loadSnapshot(threadId)
        } catch (error: Exception) {
            if (!current()) return@launch
            state = state.copy(issue = error.message.orEmpty())
            runCatching { loadSnapshot(threadId) }
        } finally {
            resolvingApprovals.remove(approval)
        }
    }

    private fun saveProfile(profile: ConnectionProfile): ConnectionProfile {
        val profiles = loadProfiles()
        val saved = ConnectionProfiles.profileForSave(profile, profiles)
        profiles.firstOrNull { it.id == saved.id && it != saved }?.let { monitor(it, false) }
        persistProfiles(profiles.filterNot { it.id == saved.id } + saved)
        return saved
    }

    private fun loadProfiles(): List<ConnectionProfile> {
        val saved = runCatching {
            preferences.getString("profiles", null)?.let(::JSONArray)?.objects()?.mapNotNull { row ->
                val endpoint = row.optString("endpoint")
                val gateway = row.optString("gateway_id")
                if (endpoint.isBlank() || gateway.isBlank()) null else ConnectionProfile(
                    row.optString("name", "Desktop"), endpoint, gateway,
                    row.optString("id").ifBlank { java.util.UUID.nameUUIDFromBytes("$gateway|$endpoint".toByteArray()).toString() }, row.optString("route", "Private HTTPS"))
            }
        }.getOrNull().orEmpty()
        if (saved.isNotEmpty()) return saved
        val endpoint = preferences.getString("endpoint", null) ?: return emptyList()
        val gateway = preferences.getString("gateway", null) ?: return emptyList()
        val migrated = listOf(ConnectionProfile(preferences.getString("name", "Desktop")!!, endpoint, gateway))
        // Scope the old credential while its legacy gateway identity still exists.
        TokenVault.read(getApplication(), gateway)
        persistProfiles(migrated)
        return migrated
    }

    override fun onCleared() {
        eventStreamGeneration++
        eventSocket?.cancel(); eventSocket = null
        pollJob?.cancel(); connectionJob?.cancel()
        super.onCleared()
    }

    private fun persistProfiles(profiles: List<ConnectionProfile>) {
        val rows = JSONArray()
        profiles.forEach { profile -> rows.put(JSONObject().put("name", profile.name)
            .put("endpoint", profile.endpoint).put("gateway_id", profile.gatewayId).put("id", profile.id).put("route", profile.route)) }
        // Empty saved profiles must not resurrect a removed legacy connection.
        preferences.edit().putString("profiles", rows.toString())
            .remove("endpoint").remove("gateway").remove("name").apply()
    }

    private fun loadProfile(profiles: List<ConnectionProfile>): ConnectionProfile? {
        val active = preferences.getString("active_gateway", null)
        return profiles.firstOrNull { it.id == preferences.getString("active_profile", null) }
            ?: profiles.firstOrNull { it.gatewayId == active } ?: profiles.firstOrNull()
    }
}

private fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }
private fun JSONArray?.strings(): List<String> = if (this == null) emptyList() else (0 until length()).mapNotNull { optString(it).takeIf(String::isNotBlank) }
private fun JSONArray?.integers(): List<Int> = if (this == null) emptyList() else (0 until length()).mapNotNull { index ->
    if (isNull(index)) null else optInt(index)
}
private fun JSONObject.optIntOrNull(key: String): Int? = if (!has(key) || isNull(key)) null else optInt(key)

private fun parseAgentSelectors(result: JSONObject): List<AgentSelector> {
    val revision = result.opt("selector_revision") as? String ?: return emptyList()
    val rows = result.optJSONArray("selectors").objects()
    return rows.mapNotNull { row ->
        val category = row.optString("category")
        val id = row.opt("id") as? String ?: return@mapNotNull null
        if (id.isBlank() || category !in setOf("model", "thought_level") ||
            rows.count { it.opt("id") == id } != 1) return@mapNotNull null
        val values = row.optJSONArray("choices") ?: return@mapNotNull null
        val choices = values.objects().mapNotNull choice@{ item ->
            val key = item.opt("id") as? String ?: return@choice null
            val name = item.opt("name") as? String ?: return@choice null
            if (key.isBlank() || name.isBlank()) return@choice null
            AgentChoice(key, name, item.opt("group") as? String)
        }
        if (choices.isEmpty() || choices.distinctBy { it.id }.size != values.length()) return@mapNotNull null
        AgentSelector(id, row.optString("name", category), category, revision, row.opt("current") as? String,
            choices, row.opt("editable") == true)
    }
}
