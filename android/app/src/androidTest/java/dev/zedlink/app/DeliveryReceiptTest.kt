package dev.zedlink.app

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DeliveryReceiptTest {
    @Test fun recordedIsNotAccepted() {
        val result = JSONObject().put("native_request_id", "phone:request").put("thread_id", "one")
            .put("outcome", "unknown").put("known", true).put("entry_index", 0)
        assertNull(confirmedSubmission(result, "one", "request", false))
        assertNull(confirmedSubmission(result, "one", "request", true))
        result.put("submission_completed", true)
        assertEquals("Desktop Zed finished this request.", confirmedSubmission(result, "one", "request", true))
        result.put("submission_completed", false).put("desktop_turn_active", true)
        assertEquals("Desktop Zed dispatched this turn.", confirmedSubmission(result, "one", "request", true))
        result.put("desktop_turn_active", false).put("submission_accepted", true)
        assertNull(confirmedSubmission(result, "two", "request", true))
        assertNull(confirmedSubmission(result, "one", "other", true))
        assertEquals("Accepted by desktop Zed.", confirmedSubmission(result, "one", "request", true))
    }

    @Test fun queueNeedsAHandle() {
        val result = JSONObject().put("native_request_id", "phone:request").put("outcome", "queued")
        assertNull(confirmedSubmission(result, "one", "request", false))
        result.put("queue_entry_id", 0)
        assertEquals("Queued in desktop Zed.", confirmedSubmission(result, "one", "request", false))
        result.put("outcome", "removed")
        assertEquals("Removed from the desktop queue.", confirmedSubmission(result, "one", "request", false))
    }
}
