package dev.moooyo.tx5companion

import android.app.Application
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Toast
import dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService
import dev.moooyo.tx5companion.api.HealthResponse
import dev.moooyo.tx5companion.apps.AppDockManager
import dev.moooyo.tx5companion.auth.PairingManager
import dev.moooyo.tx5companion.auth.SharedPreferencesTokenStore
import dev.moooyo.tx5companion.media.CompanionNotificationListener
import dev.moooyo.tx5companion.media.MediaStateMonitor
import dev.moooyo.tx5companion.system.BluetoothAudioManager
import dev.moooyo.tx5companion.system.CecPowerManager
import kotlinx.coroutines.flow.MutableStateFlow
import java.net.Inet4Address
import java.net.NetworkInterface

class CompanionApp : Application() {

    lateinit var pairingManager: PairingManager
        private set

    lateinit var mediaStateMonitor: MediaStateMonitor
        private set

    lateinit var appDockManager: AppDockManager
        private set

    lateinit var cecPowerManager: CecPowerManager
        private set

    lateinit var bluetoothAudioManager: BluetoothAudioManager
        private set

    val serviceRunning = MutableStateFlow(false)

    private val mainHandler = Handler(Looper.getMainLooper())
    private val cachedVersionName: String by lazy {
        try {
            packageManager.getPackageInfo(packageName, 0).versionName ?: "1.0.0"
        } catch (_: Exception) {
            "1.0.0"
        }
    }
    private val cachedDeviceName: String by lazy { Build.MODEL.ifBlank { "TX5" } }
    private val notificationListenerComponent: ComponentName by lazy {
        ComponentName(this, CompanionNotificationListener::class.java)
    }
    private val accessibilityComponentFlattened: String by lazy {
        ComponentName(this, Tx5AccessibilityService::class.java).flattenToString()
    }
    private val accessibilityComponentShort: String by lazy {
        ComponentName(this, Tx5AccessibilityService::class.java).flattenToShortString()
    }

    override fun onCreate() {
        super.onCreate()
        pairingManager = PairingManager(
            tokenStore = SharedPreferencesTokenStore(this),
            deviceNameProvider = { cachedDeviceName },
            onCodeGenerated = { challenge ->
                mainHandler.post {
                    Toast.makeText(
                        this,
                        "Tx5Companion Pairing Code: ${challenge.code}",
                        Toast.LENGTH_LONG
                    ).show()
                }
            }
        )
        mediaStateMonitor = MediaStateMonitor(this)
        appDockManager = AppDockManager(this)
        cecPowerManager = CecPowerManager(this)
        bluetoothAudioManager = BluetoothAudioManager(
            context = this,
            activeMediaPackageProvider = { mediaStateMonitor.stateFlow.value.packageName },
            accessibilityEnabledProvider = { isAccessibilityEnabled() }
        )
    }

    fun isNotificationListenerEnabled(): Boolean {
        return try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.isNotificationListenerAccessGranted(notificationListenerComponent)
        } catch (_: Exception) {
            false
        }
    }

    fun isAccessibilityEnabled(): Boolean {
        // Fast path: live bound service instance avoids expensive system-wide ResolveInfo IPC on every health check.
        if (Tx5AccessibilityService.activeService() != null) {
            return true
        }
        return try {
            val enabled = Settings.Secure.getString(
                contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            enabled.split(':').any {
                it == accessibilityComponentFlattened || it == accessibilityComponentShort
            }
        } catch (_: Exception) {
            false
        }
    }

    fun buildHealthResponse(): HealthResponse {
        return HealthResponse(
            ok = true,
            version = cachedVersionName,
            deviceName = cachedDeviceName,
            apiLevel = Build.VERSION.SDK_INT,
            notificationListenerEnabled = isNotificationListenerEnabled(),
            accessibilityEnabled = isAccessibilityEnabled()
        )
    }

    fun getLocalIpv4Address(): String {
        return try {
            var fallback: String? = null
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return "0.0.0.0"
            for (iface in interfaces) {
                if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                for (addr in iface.inetAddresses) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val host = addr.hostAddress ?: continue
                        if (addr.isSiteLocalAddress) {
                            return host
                        }
                        if (fallback == null) {
                            fallback = host
                        }
                    }
                }
            }
            fallback ?: "0.0.0.0"
        } catch (_: Exception) {
            "0.0.0.0"
        }
    }

    companion object {
        const val SERVER_PORT = 8766
    }
}
