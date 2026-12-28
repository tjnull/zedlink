package dev.zedlink.app

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CompactOutputTest {
    @Test fun onlyAlignedMetadataCanIdentifyToolOutput() {
        val rows = JSONArray().put(JSONObject().put("kind", "tool")
            .put("call_id", "one").put("output_available", true))
        val meta = NativeEntryMeta.page(rows, 1).single()
        assertEquals("one", meta?.callId)
        assertEquals(true, meta?.outputAvailable)
        assertNull(NativeEntryMeta.page(rows, 2).first())
    }
}
