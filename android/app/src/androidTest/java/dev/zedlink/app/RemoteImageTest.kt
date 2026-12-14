package dev.zedlink.app

import android.graphics.Bitmap
import android.util.Base64
import java.io.ByteArrayOutputStream
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RemoteImageTest {
    @Test fun entriesUseOpaqueIdsAndScope() {
        val ids = JSONArray().put("18446744073709551615").put("1").put("1").put("bad")
        val rows = JSONArray().put(JSONObject().put("kind", "tool").put("image_ids", ids))
        assertEquals(listOf("18446744073709551615", "1"), NativeEntryMeta.page(rows, 1).single()?.imageIds)
        assertNull(NativeEntryMeta.page(rows, 2).first())
        assertNotEquals(ImageSource(listOf("first"), 0, "1"), ImageSource(listOf("second"), 0, "1"))
        assertTrue(supportsImagePath("folder/my image.JPEG"))
        assertFalse(supportsImagePath("active.svg"))
    }

    @Test fun preservesPngAndRejectsInvalidPayloads() {
        val buffer = ByteArrayOutputStream()
        Bitmap.createBitmap(2, 3, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, buffer)
        val value = JSONObject().put("mime_type", "image/png")
            .put("data", Base64.encodeToString(buffer.toByteArray(), Base64.NO_WRAP))
        val image = decodeImagePayload(value)
        assertArrayEquals(buffer.toByteArray(), image.bytes)
        assertEquals(3, image.bitmap.height)
        assertThrows(IllegalArgumentException::class.java) { decodeImagePayload(value.put("mime_type", "image/svg+xml")) }
        assertThrows(IllegalArgumentException::class.java) {
            decodeImagePayload(value.put("mime_type", "image/jpeg").put("data", "YmFk"))
        }
    }
}
