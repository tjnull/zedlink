package dev.zedlink.app

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.util.UUID
import java.io.ByteArrayOutputStream
import okhttp3.*

class GatewayException(message: String, val code: String? = null) : IOException(message)

class GatewayClient(private val profile: ConnectionProfile, private val token: String?, private val targetId: String? = null) {
    private val origin = profile.endpoint.trimEnd('/')

    suspend fun gatewayId(): String {
        val info = request("/v1/gateway")
        val id = info.optString("gateway_id")
        if (info.opt("version") != 1 || runCatching { UUID.fromString(id).toString() }.getOrNull()?.equals(id, true) != true) {
            throw GatewayException("Check the gateway address and protocol version. The response did not identify a ZedLink gateway.")
        }
        return id
    }

    suspend fun verifyIdentity() {
        if (!gatewayId().equals(profile.gatewayId, ignoreCase = true)) throw GatewayException("Gateway identity changed. Pair this address again.")
    }

    suspend fun pair(code: String, deviceName: String): Pair<String, String> {
        verifyIdentity()
        val body = JSONObject().put("code", code).put("device_name", deviceName)
        val result = request("/v1/pair", body)
        if (!result.optString("gateway_id").equals(profile.gatewayId, ignoreCase = true)) throw GatewayException("Pairing identity did not match.")
        val nextToken = result.optString("token")
        if (!nextToken.matches(Regex("[0-9a-f]{64}"))) throw GatewayException("Gateway returned an invalid credential.")
        return result.getString("device_id") to nextToken
    }

    suspend fun updatePush(enabled: Boolean, registration: String?) {
        verifyIdentity()
        val response = request("/v1/notifications/fcm", JSONObject().put("enabled", enabled).put("token", registration), authorized = true)
        if (response.getBoolean("enabled") != enabled) throw GatewayException("Push registration was not confirmed.")
    }

    suspend fun rpc(method: String, params: JSONObject = JSONObject(), requestId: String = UUID.randomUUID().toString()): JSONObject {
        verifyIdentity()
        val body = JSONObject()
            .put("version", 1)
            .put("request_id", requestId)
            .put("method", method)
            .put("params", params)
        if (method != "instance.list" && !method.startsWith("notifications.") && targetId != null) body.put("target_id", targetId)
        val envelope = request("/v1/rpc", body, authorized = true)
        if (envelope.optInt("version") != 1 || envelope.optString("request_id") != requestId) {
            throw GatewayException("Gateway response did not match this request.")
        }
        envelope.optJSONObject("error")?.let { throw GatewayException(apiMessage(it.optString("code")), it.optString("code")) }
        return envelope.optJSONObject("result") ?: throw GatewayException("Gateway response was incomplete.")
    }

    fun eventStream(threadId: String, afterSequence: Int, onEvent: (JSONObject) -> Unit, onFailure: (Throwable) -> Unit): WebSocket {
        val credential = token ?: throw GatewayException("Pair this device first.")
        val base = URI(origin)
        val target = targetId?.let { "&target_id=${java.net.URLEncoder.encode(it, "UTF-8")}" }.orEmpty()
        val url = "wss://${base.rawAuthority}/v1/events?thread_id=${java.net.URLEncoder.encode(threadId, "UTF-8")}&after_sequence=$afterSequence$target"
        val request = Request.Builder().url(url).header("Sec-WebSocket-Protocol", "zedlink-v1, zedlink-token-$credential").build()
        val completed = java.util.concurrent.atomic.AtomicBoolean(false)
        fun failed(error: Throwable) { if (completed.compareAndSet(false, true)) onFailure(error) }
        return socketClient.newWebSocket(request, object : WebSocketListener() {
            override fun onMessage(webSocket: WebSocket, text: String) {
                runCatching {
                    val envelope = JSONObject(text)
                    envelope.optJSONObject("error")?.let { throw GatewayException(apiMessage(it.optString("code")), it.optString("code")) }
                    envelope.optJSONObject("result") ?: throw GatewayException("Gateway returned an invalid live update.")
                }.onSuccess(onEvent).onFailure(::failed)
            }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(code, null) }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { failed(GatewayException("Live connection closed. Reconnecting.")) }
            override fun onFailure(webSocket: WebSocket, throwable: Throwable, response: Response?) = failed(throwable)
        })
    }

    private suspend fun request(path: String, body: JSONObject? = null, authorized: Boolean = false): JSONObject = withContext(Dispatchers.IO) {
        ConnectionLinks.endpoint(origin)
        val url = URL(origin + path)
        if (url.protocol != "https") throw GatewayException("ZedLink requires a trusted HTTPS address.")
        // A 2 MiB image can exceed the normal response cap after base64 encoding.
        val limit = when (body?.optString("method")) {
            "thread.image", "project.image" -> 3 * 1024 * 1024
            else -> 1_048_576
        }
        val connection = (url.openConnection() as HttpURLConnection).apply {
            instanceFollowRedirects = false
            connectTimeout = 10_000
            readTimeout = 20_000
            requestMethod = if (body == null) "GET" else "POST"
            setRequestProperty("Accept", "application/json")
            if (body != null) setRequestProperty("Content-Type", "application/json")
            if (authorized) {
                val credential = token ?: throw GatewayException("Pair this device first.")
                setRequestProperty("Authorization", "Bearer $credential")
            }
            doOutput = body != null
        }
        var phase = "connect"
        var submissionStarted = false
        try {
            // Keep connect/write inside the cleanup boundary, including timeouts.
            connection.connect()
            if (body != null) {
                phase = "send"
                connection.outputStream.use {
                    submissionStarted = true
                    it.write(body.toString().toByteArray(Charsets.UTF_8))
                }
            }
            phase = "response"
            val status = connection.responseCode
            if (path == "/v1/gateway" && (status in 300..399 || status == 401 || status == 403 ||
                    connection.contentType?.startsWith("text/html", ignoreCase = true) == true)) {
                throw GatewayException("Gateway discovery was blocked or redirected. Check the address and proxy policy. If Cloudflare Access requires sign-in, use ZedLink in your browser.")
            }
            if (status in 300..399) throw GatewayException("Gateway redirects are not allowed.")
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val bytes = stream?.use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (output.size() <= limit) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            } ?: ByteArray(0)
            if (bytes.size > limit) throw GatewayException("Gateway response was too large.")
            val objectValue = runCatching { JSONObject(bytes.toString(Charsets.UTF_8)) }
                .getOrElse { throw GatewayException("Gateway returned an invalid response.") }
            if (status !in 200..299) {
                val code = objectValue.optJSONObject("error")?.optString("code") ?: objectValue.optString("error", "HTTP $status")
                throw GatewayException(apiMessage(code), code)
            }
            objectValue
        } catch (error: java.net.SocketTimeoutException) {
            val operation = when (path) { "/v1/gateway" -> "discovery"; "/v1/pair" -> "pairing"; else -> "request" }
            throw GatewayTimeoutException(operation, phase, submissionStarted).apply { initCause(error) }
        } finally { connection.disconnect() }
    }

    companion object {
        // Live updates authenticate in the WebSocket subprotocol header.
        private val socketClient = OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .build()

        fun profileFromPairingLink(text: String): Pair<ConnectionProfile, String?> = ConnectionLinks.parse(text)

        private fun apiMessage(code: String): String = when (code) {
            "UNAUTHENTICATED" -> "Device access expired or was revoked. Check pairing on the workstation."
            "DEVICE_TARGET_DENIED" -> "This project is outside this device’s access. Choose an authorized project."
            "DEVICE_ACCESS_CHANGED", "DEVICE_READ_ONLY" -> "Device access changed. Refresh before continuing."
            "PAGE_NOT_SHARED" -> "Share this exact page with tools/share_localhost.py on the desktop, then retry."
            "PREVIEW_ACCESS_DENIED" -> "Check project access in Zed and confirm the thread is still shared."
            "INVALID_PREVIEW_URL" -> "Choose a localhost web address without credentials."
            "RENDER_BUSY" -> "Another preview is loading. Try again in a moment."
            "THREAD_NOT_EXPOSED" -> "This thread is no longer exposed in desktop Zed."
            "INSTANCE_UNAVAILABLE" -> "Desktop Zed is unavailable."
            "RESYNC_REQUIRED" -> "Native event history changed; refreshing the conversation."
            "UNSUPPORTED_CAPABILITY" -> "This operation is unavailable in the current Zed build."
            "UNSUPPORTED_FILE" -> "This file is binary or is not UTF-8 text. Open it in desktop Zed."
            "FILE_UNAVAILABLE" -> "This file is missing or excluded from remote project access."
            "FILE_TOO_LARGE" -> "This file exceeds the supported size limit."
            else -> code.ifBlank { "Gateway request failed." }
        }
    }
}
