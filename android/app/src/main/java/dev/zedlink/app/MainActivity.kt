package dev.zedlink.app

import android.os.Bundle
import android.os.CancellationSignal
import android.view.WindowManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.material3.Button
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import android.os.Build
import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.journeyapps.barcodescanner.ScanIntentResult
import android.content.Intent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels

class MainActivity : ComponentActivity() {
    private val model: ZedLinkViewModel by viewModels()

    private val preferences by lazy { getSharedPreferences("access", MODE_PRIVATE) }
    internal var requireUnlock by mutableStateOf(false)
        private set
    private var locked by mutableStateOf(true)
    private var attempt by mutableStateOf<CancellationSignal?>(null)
    internal var authenticationMessage by mutableStateOf("")
        private set

    private fun protectWindow() {
        val flags = WindowManager.LayoutParams.FLAG_SECURE
        if (requireUnlock) window.addFlags(flags) else window.clearFlags(flags)
    }

    fun authenticate(setting: Boolean? = null) {
        if (Build.VERSION.SDK_INT < 30 || attempt != null || (locked && setting != null)) return
        val signal = CancellationSignal()
        authenticationMessage = ""
        attempt = signal
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                if (attempt !== signal) return
                attempt = null
                if (setting != null) {
                    requireUnlock = setting
                    preferences.edit().putBoolean("owner", setting).apply()
                    protectWindow()
                }
                if (locked) {
                    locked = false
                    handleNotification(intent)
                }
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                if (attempt !== signal) return
                attempt = null
                authenticationMessage = errString.toString()
            }
        }
        runCatching {
            BiometricPrompt.Builder(this)
                .setTitle(if (setting == null) "Unlock ZedLink" else "Change ZedLink app lock")
                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL)
                .build().authenticate(signal, mainExecutor, callback)
        }.onFailure {
            attempt = null
            authenticationMessage = "Set up a device screen lock to use app lock."
        }
    }

    override fun onStop() {
        val signal = attempt
        attempt = null
        signal?.cancel()
        if (requireUnlock) locked = true
        super.onStop()
    }

    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        model.notificationPermissionResult(allowed)
    }
    // Unconditional registration keeps the result available after activity/process recreation.
    private val pairingScanner = registerForActivityResult(ScanContract(), ::acceptPairingScanResult)
    internal fun acceptPairingScanResult(result: ScanIntentResult) {
        model.pairingScanInFlight = false
        val contents = result.contents
        if (contents != null) model.importPairingLink(contents)
        else model.reportPairingScanIssue(
            if (result.originalIntent?.getBooleanExtra(com.google.zxing.client.android.Intents.Scan.MISSING_CAMERA_PERMISSION, false) == true)
                "Camera permission was denied. Allow camera access in Android Settings or paste the pairing link."
            else "No QR was received. Scan again or paste the workstation pairing link.")
    }
    private val cameraPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        if (model.pairingScanInFlight) {
            if (allowed) launchPairingScanner()
            else model.reportPairingScanIssue("Camera permission was denied. Allow camera access in Android Settings or paste the pairing link.")
        }
    }
    fun scanPairingQR() {
        if (model.pairingScanInFlight) return
        model.clearPairingScanIssue()
        model.pairingScanInFlight = true
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) launchPairingScanner()
        else runCatching { cameraPermission.launch(Manifest.permission.CAMERA) }
            .onFailure { model.reportPairingScanIssue("Camera permission could not be requested. Paste the pairing link instead.") }
    }
    private fun launchPairingScanner() {
        runCatching {
            pairingScanner.launch(ScanOptions().setCaptureActivity(PairingCaptureActivity::class.java)
                .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                .setBeepEnabled(false).setBarcodeImageEnabled(false).setOrientationLocked(true)
                .setPrompt("Scan the workstation pairing QR"))
        }.onFailure { model.reportPairingScanIssue("The QR camera could not be opened. Paste the pairing link instead.") }
    }
    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("zedlink.pairingScanInFlight", model.pairingScanInFlight)
        super.onSaveInstanceState(outState)
    }
    fun enableApprovalNotifications() {
        if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        else model.notificationPermissionResult(true)
    }
    private fun handleNotification(intent: Intent) {
        intent.getStringExtra("zedlink_event")?.let { model.reviewPush(intent.getStringExtra("zedlink_gateway"), it) }
        intent.removeExtra("zedlink_gateway")
        intent.removeExtra("zedlink_event")
        val receipt = model.approvalNotifications.consume(intent)
        if (receipt == null && intent.hasExtra("zedlink_notification_receipt")) model.expiredNotification()
        receipt?.let { (data, action) ->
            val locked = getSystemService(android.app.KeyguardManager::class.java).isDeviceLocked
            model.handleApprovalNotification(data, if (locked) "review" else action)
        }
        val link = when (intent.action) {
            Intent.ACTION_VIEW -> intent.dataString
            Intent.ACTION_SEND -> if (intent.type == "text/plain") intent.getStringExtra(Intent.EXTRA_TEXT) else null
            else -> null
        }
        link?.let { model.importPairingLink(it) }
        // One-use draft imports and receipts must not replay when the activity is recreated.
        intent.data = null
        intent.clipData = null
        intent.removeExtra(Intent.EXTRA_TEXT)
        intent.removeExtra("zedlink_notification_receipt")
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (!locked) handleNotification(intent)
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState?.getBoolean("zedlink.pairingScanInFlight") == true) model.pairingScanInFlight = true
        requireUnlock = preferences.getBoolean("owner", false)
        locked = requireUnlock
        protectWindow()
        setContent {
            if (!locked) ZedLinkApp(model)
            else Surface(Modifier.fillMaxSize()) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    Text("ZedLink is locked")
                    Button(onClick = { authenticate() }, enabled = attempt == null) { Text("Unlock") }
                    if (authenticationMessage.isNotBlank()) Text(authenticationMessage)
                }
            }
        }
        if (!locked) handleNotification(intent)
    }
}
