package dev.zedlink.app

import org.junit.Assert.*
import org.junit.Test

class SessionActivityTest {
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
