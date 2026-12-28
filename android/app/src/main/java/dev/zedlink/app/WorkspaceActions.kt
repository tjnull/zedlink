package dev.zedlink.app

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.util.UUID

internal enum class WorkspaceAction(val title: String, val entry: String? = null) {
    EDIT("Save to Zed", "File content"), COMMIT("Commit staged changes", "Commit message"),
    BRANCH("Create and switch branch", "New branch name"), SWITCH("Switch branch", "Existing branch name"),
    STASH("Stash tracked changes"), APPLY("Apply newest stash"), PULL("Pull and merge from origin"), PUSH("Push to origin");
    val method get() = when (this) {
        EDIT -> "project.save"
        PUSH, PULL -> "changes.sync"
        else -> "changes.git"
    }
}

internal data class WorkspaceOperation(
    val action: WorkspaceAction, val scope: List<String?>, val revision: String, val target: String,
    val original: String, val id: String = UUID.randomUUID().toString(),
)

@Composable internal fun WorkspaceActions(state: AppState, model: ZedLinkViewModel, file: Boolean = false) {
    val choices = WorkspaceAction.entries.filter { (it == WorkspaceAction.EDIT) == file && it.method in state.capabilities }
    if (!state.live || state.readOnly || choices.isEmpty()) return
    val revision = (if (file) state.previewRevision else state.changesRevision) ?: return
    if (file && (!state.previewReadable || state.previewTruncated)) return
    val scope = projectAccessScope(state)
    var menu by remember { mutableStateOf(false) }
    var selected by remember(scope) { mutableStateOf<WorkspaceOperation?>(null) }
    fun begin(action: WorkspaceAction) {
        menu = false
        selected = WorkspaceOperation(action, scope, revision, if (file) state.previewTitle else state.changesBranch,
            if (file) state.previewContent else "")
    }
    Box {
        TextButton(onClick = { if (file) begin(WorkspaceAction.EDIT) else menu = true }) { Text(if (file) "Edit file" else "Git actions") }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            choices.forEach { action -> DropdownMenuItem(text = { Text(action.title) }, onClick = { begin(action) }) }
        }
    }
    selected?.let { item ->
        val action = item.action
        var draft by remember(item) { mutableStateOf(item.original) }
        var busy by remember(item) { mutableStateOf(false) }
        var error by remember(item) { mutableStateOf("") }
        val worker = rememberCoroutineScope()
        AlertDialog(
            onDismissRequest = { if (!busy && draft == item.original) selected = null },
            properties = DialogProperties(dismissOnClickOutside = false),
            title = { Text(action.title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(state.profile?.name.orEmpty() + " / " + item.target)
                    action.entry?.let { label ->
                        OutlinedTextField(draft, { draft = it }, enabled = !busy && error.isEmpty(),
                            label = { Text(label) }, minLines = if (file) 7 else 1, maxLines = if (file) 16 else 3,
                            textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace),
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false))
                    }
                    if (busy) LinearProgressIndicator()
                    if (error.isNotEmpty()) Text(error)
                }
            },
            confirmButton = {
                TextButton(enabled = !busy && error.isEmpty() && (action.entry == null || draft != item.original) &&
                    draft.toByteArray().size <= 262144, onClick = {
                    busy = true
                    worker.launch {
                        try { model.performWorkspaceOperation(item, draft); selected = null }
                        catch (cancelled: CancellationException) { throw cancelled }
                        catch (_: Exception) { error = "Could not confirm the result. Check Zed before trying again." }
                        finally { busy = false }
                    }
                }) { Text("Confirm") }
            },
            dismissButton = { TextButton(enabled = !busy, onClick = { selected = null }) { Text("Close") } },
        )
    }
}
