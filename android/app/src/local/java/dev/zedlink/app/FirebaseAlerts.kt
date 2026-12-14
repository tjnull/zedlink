package dev.zedlink.app

internal object FirebaseAlerts {
    const val available = false
    suspend fun registration(): String = error("Firebase is not configured in this build.")
}
