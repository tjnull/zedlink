package dev.zedlink.app

import org.junit.Assert.*
import org.junit.Test

class SessionActivityTest {
    @Test fun machineSwitchRejectsClosedOrReplacedEditors() {
        val thread = NativeThread("same", "Work", "Idle", null)
        val target = ZedTarget("default", "Project", true, "editor", "one", listOf(thread))
        fun matches(row: ZedTarget) = row.matchesSession("default", "editor", "one", "same", row.sessions.orEmpty())
        assertTrue(matches(target))
        assertFalse(matches(target.copy(epoch = "two")))
        assertFalse(matches(target.copy(available = false)))
        assertFalse(matches(target.copy(stale = true)))
        assertFalse(matches(target.copy(instance = "another")))
        assertFalse(matches(target.copy(sessions = emptyList())))
        assertEquals("project.save", WorkspaceAction.EDIT.method)
        assertEquals("changes.git", WorkspaceAction.COMMIT.method)
        assertEquals("changes.sync", WorkspaceAction.PUSH.method)
    }

    @Test fun localFoldersAreScopedAndLeaveTheAgentVisibleInRunning() {
        val project = ZedTarget("one", "Project", true)
        val row = SessionRow(project, NativeThread("a", "Work", "Generating", 1), true, false)
        assertNotEquals(row.localKey("gateway"), row.copy(target = project.copy(id = "two")).localKey("gateway"))
        assertNotEquals(row.localKey("gateway"), row.localKey("another"))
        assertTrue(row.visibleIn("Current", archived = false, removed = false))
        assertFalse(row.visibleIn("Current", archived = true, removed = false))
        assertTrue(row.visibleIn("Running", archived = true, removed = false))
        assertTrue(row.visibleIn("Archived", archived = true, removed = false))
        for (filter in listOf("Archived", "Current", "Shared", "Running", "Pinned")) {
            assertFalse(row.visibleIn(filter, archived = false, removed = true))
        }
        assertTrue(row.visibleIn("Removed", archived = false, removed = true))
    }

    @Test fun projectPickerMatchesNamesAndIdsAndKeepsDistinctDestinations() {
        val one = ZedTarget("project-one", "Example", true)
        val two = one.copy(id = "project-two")
        val offline = one.copy(id = "stale", label = "AAA", stale = true)
        val projects = listOf(offline, two, one)
        assertEquals(listOf(one, two, offline), projects.matchingProjects(""))
        assertEquals(listOf(one, two), projects.matchingProjects("EXamp"))
        assertEquals(listOf(two), projects.matchingProjects("TWO"))
        assertNotEquals(one.projectName(projects), two.projectName(projects))
    }

    @Test fun localPageLinksAreLimitedToLiteralLoopbackAddresses() {
        assertEquals(listOf("http://localhost:5173/app", "https://127.0.0.1:8443/", "http://[::1]:8080/"),
            localPageLinks("[Page](http://localhost:5173/app) localhost:5173/app https://127.0.0.1:8443/ http://[::1]:8080/."))
        assertTrue(localPageLinks("localhost http://localhost.example/ https://user@localhost:8080/ http://localhost:99999 file://localhost/a").isEmpty())
    }

    @Test fun photoOnlyDraftRequiresAnUpdatedBridge() {
        val image = PromptImageAttachment(name = "image.jpg", mimeType = "image/jpeg", data = byteArrayOf(1))
        val old = AppState(attachments = listOf(image))
        val updated = old.copy(capabilities = setOf("thread.attachments", "thread.attachments.image_only"))
        assertTrue(old.captionNeeded)
        assertFalse(old.copy(draft = "Review").captionNeeded)
        assertFalse(updated.captionNeeded)
        assertTrue(updated.copy(contextPaths = setOf("notes.md")).captionNeeded)
    }

    @Test fun currentExcludesOldIdleThreadsAndStaleWorkspaces() {
        val idle = NativeThread("same", "Idle", "Idle", null)
        val active = idle.copy(desktopSelected = true)
        val first = ZedTarget("one", "Project", true, "i", "e")
        val second = first.copy(id = "two", sessions = listOf(idle, idle.copy(id = "tool", phase = "running_tool")))
        val state = AppState(live = true, targetId = "one", instanceId = "i", epoch = "e",
            targets = listOf(first, second, second.copy(id = "old", stale = true)),
            threads = listOf(active, idle.copy(id = "failed", failed = true), idle.copy(id = "ask", inputCount = 1)))
        val rows = state.sharedSessions()
        assertEquals(5, rows.size)
        assertEquals(listOf("same", "ask", "tool"), rows.filter { it.current }.map { it.thread.id })
        assertTrue(state.copy(live = false).sharedSessions().isEmpty())
        assertTrue(state.copy(epoch = "other").sharedSessions().none { it.target.id == "one" })
        assertEquals(SessionActivity.COMPACTING, SessionActivity.from(idle.copy(phase = "compacting")))
        assertEquals(SessionActivity.APPROVAL, SessionActivity.from(idle.copy(phase = "waiting_for_approval")))
    }

    @Test fun overviewRequiresSameLiveInstanceAndExposedThread() {
        val threads = listOf(NativeThread("shared", "Example", "Idle", null))
        val target = ZedTarget("one", "First", true, "first", "epoch", threads)
        assertTrue(target.matchesSession("one", "first", "epoch", "shared", threads))
        assertFalse(target.matchesSession("two", "first", "epoch", "shared", threads))
        assertFalse(target.matchesSession("one", "second", "epoch", "shared", threads))
        assertFalse(target.matchesSession("one", "first", "old", "shared", threads))
        assertFalse(target.matchesSession("one", "first", "epoch", "shared", emptyList()))
        assertNotEquals(draftStorageKey("gateway", "one", "shared"), draftStorageKey("gateway", "two", "shared"))
    }

    @Test fun activityChecksWorkspaceEpochAndMuteScope() {
        val rows = listOf(NativeThread("shared", "Example", "Idle", null, agentName = "Codex"))
        val target = ZedTarget("one", "First", true, "first", "epoch", rows)
        val state = AppState(targets = listOf(target, target.copy(id = "two")), targetId = "one", threads = rows)
        val event = ActivityEvent("id", "one", "first", "epoch", "shared", "completed", 100, false)
        assertEquals(target, event.destination(state))
        assertEquals(null, event.copy(epoch = "old").destination(state))
        assertEquals(null, event.destination(state.copy(targets = listOf(target.copy(stale = true)))))
        val policy = AlertPolicy(false, 0, 0, setOf(listOf("one", "agent", "Codex")))
        assertTrue(policy.silent(state, "shared", false))
        assertFalse(policy.silent(state.copy(targetId = "two"), "shared", false))
        assertTrue(policy.copy(attention = true).silent(state.copy(targetId = "two"), "shared", true))
    }

    @Test fun modelChoicesRequireAdvertisedEditableUniqueValues() {
        val choices = listOf(AgentChoice("high", "High", null), AgentChoice("low", "Low", null))
        val row = AgentSelector("effort", "Effort", "thought_level", "v1", "low", choices, true)
        assertTrue(row.accepts("high"))
        assertFalse(row.accepts("low"))
        assertFalse(row.accepts("absent"))
        assertFalse(row.copy(revision = "").accepts("high"))
        assertFalse(row.copy(choices = choices + choices).accepts("high"))
        assertFalse(row.copy(category = "mode").accepts("high"))
        assertFalse(row.copy(editable = false).accepts("high"))
    }

    @Test fun respectsNativeActivityAttentionAndRetryPrecedence() {
        val thread = NativeThread("fixture", "Demo", "Unknown", null)
        assertEquals(SessionActivity.UNKNOWN, SessionActivity.from(thread))
        assertEquals(SessionActivity.READY, SessionActivity.from(thread.copy(status = "Idle")))
        assertEquals(SessionActivity.FAILED, SessionActivity.from(thread.copy(status = "Idle", failed = true)))
        assertEquals(SessionActivity.GENERATING, SessionActivity.from(thread.copy(status = "Generating", failed = true)))
        assertEquals(SessionActivity.RETRYING, SessionActivity.from(thread.copy(retrying = true)))
        assertEquals(SessionActivity.INPUT, SessionActivity.from(thread.copy(inputCount = 1)))
        assertEquals(SessionActivity.APPROVAL, SessionActivity.from(thread.copy(retrying = true, approvalCount = 2)))
    }
}
