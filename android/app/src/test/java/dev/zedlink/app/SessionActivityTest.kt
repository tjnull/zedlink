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
