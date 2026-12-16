package dev.zedlink.app

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import org.json.JSONArray
import org.json.JSONObject
import java.text.DateFormat
import java.util.Date

data class ActivityEvent(val id: String, val target: String, val instance: String, val epoch: String,
                         val thread: String, val kind: String, val created: Long, val read: Boolean) {
    fun destination(state: AppState) = state.targets.firstOrNull {
        it.matchesSession(target, instance, epoch, thread, it.sessions.orEmpty())
    }
    fun title(state: AppState): String {
        val workspace = destination(state) ?: return "Session unavailable"
        val row = workspace.sessions?.firstOrNull { it.id == thread }
        return listOfNotNull(workspace.label, row?.agentName, row?.title).joinToString(" · ")
    }
}

data class AlertPolicy(val attention: Boolean, val start: Int, val end: Int, val muted: Set<List<String>>) {
    fun json() = JSONObject().put("attention_only", attention).put("quiet_start", start)
        .put("quiet_end", end).put("muted", JSONArray(muted.map { JSONArray(it) }))

    fun silent(state: AppState, thread: String, routine: Boolean): Boolean {
        val hour = ((System.currentTimeMillis() / 3600000) % 24).toInt()
        if ((if (start <= end) hour in start until end else hour >= start || hour < end) || attention && routine) return true
        val agent = state.threads.firstOrNull { it.id == thread }?.agentName
        return muted.any { (id, type, value) ->
            state.targetId == id && when (type) {
                "workspace" -> true
                "agent" -> agent == value
                "thread" -> thread == value
                else -> false
            }
        }
    }
}

data class ActivityInbox(val events: List<ActivityEvent>, val policy: AlertPolicy?, val failures: Int) {
    val unread get() = events.count { !it.read }
}

@Composable
internal fun ActivityScreen(state: AppState, model: ZedLinkViewModel) {
    val inbox = state.inbox
    var query by remember(state.profile?.gatewayId) { mutableStateOf("") }
    var editing by remember(state.profile?.gatewayId) { mutableStateOf(false) }
    val rows = inbox?.events.orEmpty().filter {
        (it.title(state) + " " + it.kind.replace('_', ' ')).contains(query.trim(), ignoreCase = true)
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 12.dp)) {
        item {
            Header("Activity", inbox?.let { "${it.unread} unread" } ?: state.status) {
                TextButton(onClick = { model.refreshActivity() }, enabled = state.live) { Text("Refresh") }
            }
            if (state.activityIssue.isNotEmpty()) Notice(state.activityIssue)
            if (state.issue.isNotEmpty()) Notice(state.issue)
            if (inbox != null && inbox.failures > 0) Notice("${inbox.failures} failed push attempts since gateway start")
            OutlinedTextField(query, { query = it }, label = { Text("Search activity") }, singleLine = true,
                modifier = Modifier.fillMaxWidth())
            if (inbox?.policy != null) Row {
                TextButton(onClick = { editing = true }, enabled = state.live) { Text("Alert preferences") }
                TextButton(onClick = { model.refreshActivity(inbox.events.map { it.id }) },
                    enabled = state.live && inbox.unread > 0) { Text("Mark all read") }
            }
            if (rows.isEmpty() && inbox != null) Text(if (query.isBlank()) "No recent events" else "No matching events")
        }
        items(rows, key = { it.id }) { event ->
            Column(Modifier.fillMaxWidth().clickable(enabled = state.live && event.destination(state) != null) {
                model.openActivity(event)
            }.padding(vertical = 12.dp)) {
                Text((if (event.read) "" else "Unread · ") + event.kind.replace('_', ' ').replaceFirstChar { it.uppercase() },
                    style = MaterialTheme.typography.titleMedium)
                Text(event.title(state))
                Text(DateFormat.getDateTimeInstance().format(Date(event.created * 1000)), color = Muted)
            }
            HorizontalDivider(color = Line)
        }
    }
    if (editing && inbox?.policy != null) {
        AlertOptions(state, inbox.policy, { editing = false }) {
            editing = false
            model.refreshActivity(policy = it)
        }
    }
}

@Composable
private fun AlertOptions(state: AppState, policy: AlertPolicy, dismiss: () -> Unit, save: (AlertPolicy) -> Unit) {
    var draft by remember(policy) { mutableStateOf(policy) }
    val choices = linkedMapOf<List<String>, String>()
    for (target in state.targets) {
        choices[listOf(target.id, "workspace", "")] = target.label
        for (thread in target.sessions.orEmpty()) {
            choices[listOf(target.id, "agent", thread.agentName)] = "${target.label} · ${thread.agentName}"
            choices[listOf(target.id, "thread", thread.id)] = "${target.label} · ${thread.title}"
        }
    }
    for (key in policy.muted) choices.putIfAbsent(key, "Unavailable workspace or session")
    AlertDialog(onDismissRequest = dismiss, title = { Text("Alert preferences") }, text = {
        LazyColumn {
            item {
                Row {
                    Text("Requests and failures only", Modifier.weight(1f))
                    Switch(draft.attention, { draft = draft.copy(attention = it) })
                }
                Text("Quiet hours in UTC. Equal hours disable quiet time.")
                Row {
                    HourChoice("From", draft.start) { draft = draft.copy(start = it) }
                    HourChoice("Until", draft.end) { draft = draft.copy(end = it) }
                }
                Text("Mute alerts", style = MaterialTheme.typography.titleMedium)
            }
            items(choices.keys.toList()) { key ->
                Row {
                    Text(choices.getValue(key), Modifier.weight(1f))
                    Checkbox(key in draft.muted, { checked ->
                        draft = draft.copy(muted = if (checked) draft.muted + setOf(key) else draft.muted - setOf(key))
                    })
                }
            }
        }
    }, confirmButton = {
        TextButton(onClick = { save(draft) }, enabled = state.live && draft.muted.size <= 128) { Text("Save") }
    }, dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } })
}

@Composable
private fun HourChoice(label: String, value: Int, choose: (Int) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { expanded = true }) { Text("$label $value:00") }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            repeat(24) { hour ->
                DropdownMenuItem(text = { Text("$hour:00") }, onClick = { choose(hour); expanded = false })
            }
        }
    }
}
