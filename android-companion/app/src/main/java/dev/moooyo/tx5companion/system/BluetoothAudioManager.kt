package dev.moooyo.tx5companion.system

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothA2dp
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.provider.Settings
import android.util.Log
import dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService
import dev.moooyo.tx5companion.api.AudioOutputActionResponse
import dev.moooyo.tx5companion.api.AudioOutputState
import dev.moooyo.tx5companion.api.BluetoothAudioDeviceInfo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

internal object BluetoothAudioClassifier {
    private val AUDIO_UUID_PREFIXES = listOf(
        "0000110b", // A2DP Sink
        "0000110d", // Advanced Audio Distribution
        "00001108", // Headset
        "0000111e", // Handsfree
        "0000184e"  // LE Audio (Audio Stream Control)
    )

    fun isAudioDevice(
        majorDeviceClass: Int,
        hasAudioService: Boolean,
        hasRenderService: Boolean,
        uuidStrings: List<String>,
        isConnectedA2dp: Boolean
    ): Boolean {
        if (isConnectedA2dp) return true
        if (majorDeviceClass == BluetoothClass.Device.Major.AUDIO_VIDEO) return true
        if (hasAudioService) return true
        if (uuidStrings.any { raw ->
                val lower = raw.lowercase()
                AUDIO_UUID_PREFIXES.any { lower.startsWith(it) }
            }
        ) {
            return true
        }
        // Render service alone can include printers/displays; only trust when major class isn't peripheral/remote.
        if (hasRenderService && majorDeviceClass != BluetoothClass.Device.Major.PERIPHERAL) {
            return true
        }
        return false
    }

    fun shouldAutoMuteOnDisconnect(
        wasBluetoothActive: Boolean,
        isBluetoothActiveNow: Boolean,
        muteOnDisconnectEnabled: Boolean
    ): Boolean {
        return wasBluetoothActive && !isBluetoothActiveNow && muteOnDisconnectEnabled
    }
}

class BluetoothAudioManager(
    private val context: Context,
    private val activeMediaPackageProvider: () -> String?,
    private val accessibilityEnabledProvider: () -> Boolean
) {
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val bluetoothManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private var workerThread: HandlerThread? = null
    @Volatile
    private var workerHandler: Handler? = null
    private val refreshLock = Any()
    private var pendingRefreshRunnable: Runnable? = null
    private var pendingNightGuard = false
    private val actionMutex = Mutex()

    @Volatile
    private var a2dpProxy: BluetoothA2dp? = null

    @Volatile
    private var started = false

    @Volatile
    private var wasBluetoothActive = false

    @Volatile
    private var lastActiveBluetoothName: String? = null

    @Volatile
    private var lastDisconnectDeviceName: String? = null

    @Volatile
    private var lastDisconnectAutoMuted: Boolean = false

    @Volatile
    private var lastDisconnectTimestampMs: Long = 0L

    private val batteryCache = ConcurrentHashMap<String, Int>()

    private val _stateFlow = MutableStateFlow(AudioOutputState())
    val stateFlow: StateFlow<AudioOutputState> = _stateFlow.asStateFlow()

    var muteOnDisconnect: Boolean
        get() = prefs.getBoolean(KEY_MUTE_ON_DISCONNECT, true)
        set(value) {
            prefs.edit().putBoolean(KEY_MUTE_ON_DISCONNECT, value).apply()
            refreshState(triggerNightGuard = false)
        }

    private val profileListener = object : BluetoothProfile.ServiceListener {
        override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
            if (profile == BluetoothProfile.A2DP) {
                a2dpProxy = proxy as? BluetoothA2dp
                scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
            }
        }

        override fun onServiceDisconnected(profile: Int) {
            if (profile == BluetoothProfile.A2DP) {
                a2dpProxy = null
                scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
            }
        }
    }

    private val audioDeviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
            if (addedDevices.any { isBluetoothAudioType(it.type) }) {
                scheduleRefresh(triggerNightGuard = true, delayMs = REFRESH_DEBOUNCE_MS)
            }
        }

        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
            if (removedDevices.any { isBluetoothAudioType(it.type) }) {
                scheduleRefresh(triggerNightGuard = true, delayMs = REFRESH_DEBOUNCE_MS)
            }
        }
    }

    private val bluetoothReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            if (action == ACTION_BATTERY_LEVEL_CHANGED) {
                val device = extractBluetoothDevice(intent)
                val level = intent.getIntExtra(EXTRA_BATTERY_LEVEL, -1)
                val address = device?.address
                if (!address.isNullOrBlank()) {
                    if (level in 0..100) {
                        batteryCache[address] = level
                    } else {
                        batteryCache.remove(address)
                    }
                }
            }
            val shouldGuard = action == BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED ||
                action == ACTION_A2DP_ACTIVE_DEVICE_CHANGED ||
                action == BluetoothAdapter.ACTION_STATE_CHANGED
            scheduleRefresh(triggerNightGuard = shouldGuard, delayMs = REFRESH_DEBOUNCE_MS)
        }
    }

    fun start() {
        if (started) return
        started = true

        val thread = HandlerThread("Tx5BluetoothAudio").apply { start() }
        workerThread = thread
        val handler = Handler(thread.looper)
        workerHandler = handler

        audioManager.registerAudioDeviceCallback(audioDeviceCallback, handler)

        val filter = IntentFilter().apply {
            addAction(BluetoothA2dp.ACTION_CONNECTION_STATE_CHANGED)
            addAction(ACTION_A2DP_ACTIVE_DEVICE_CHANGED)
            addAction(BluetoothDevice.ACTION_BOND_STATE_CHANGED)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
            addAction(ACTION_BATTERY_LEVEL_CHANGED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(bluetoothReceiver, filter, null, handler, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(bluetoothReceiver, filter, null, handler)
        }

        runCatching {
            bluetoothManager?.adapter?.getProfileProxy(context, profileListener, BluetoothProfile.A2DP)
        }.onFailure { e ->
            Log.w(TAG, "Failed to bind BluetoothA2dp proxy", e)
        }

        scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
    }

    fun stop() {
        if (!started) return
        started = false

        synchronized(refreshLock) {
            pendingRefreshRunnable?.let { workerHandler?.removeCallbacks(it) }
            pendingRefreshRunnable = null
            pendingNightGuard = false
        }

        runCatching { audioManager.unregisterAudioDeviceCallback(audioDeviceCallback) }
        runCatching { context.unregisterReceiver(bluetoothReceiver) }
        a2dpProxy?.let { proxy ->
            runCatching { bluetoothManager?.adapter?.closeProfileProxy(BluetoothProfile.A2DP, proxy) }
        }
        a2dpProxy = null
        workerHandler = null
        workerThread?.quitSafely()
        workerThread = null
    }

    private fun scheduleRefresh(triggerNightGuard: Boolean, delayMs: Long) {
        val handler = workerHandler ?: return
        synchronized(refreshLock) {
            if (triggerNightGuard) pendingNightGuard = true
            pendingRefreshRunnable?.let { handler.removeCallbacks(it) }
            val runnable = Runnable {
                val guard = synchronized(refreshLock) {
                    pendingRefreshRunnable = null
                    val flag = pendingNightGuard
                    pendingNightGuard = false
                    flag
                }
                refreshState(triggerNightGuard = guard)
            }
            pendingRefreshRunnable = runnable
            if (delayMs > 0L) {
                handler.postDelayed(runnable, delayMs)
            } else {
                handler.post(runnable)
            }
        }
    }

    fun currentStateSnapshot(): AudioOutputState {
        if (started && workerHandler != null) {
            return _stateFlow.value
        }
        return refreshState(triggerNightGuard = false)
    }

    @SuppressLint("MissingPermission")
    fun refreshState(triggerNightGuard: Boolean): AudioOutputState {
        val adapter = bluetoothManager?.adapter
        val permissionGranted = hasBluetoothConnectPermission()
        val btEnabled = runCatching { adapter?.isEnabled == true }.getOrDefault(false)

        val activeMediaOutputs: List<AudioDeviceInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            runCatching {
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()
                audioManager.getAudioDevicesForAttributes(attrs)
            }.getOrDefault(emptyList())
        } else {
            runCatching {
                audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
            }.getOrDefault(emptyList())
        }

        val activeBtOutput = activeMediaOutputs.firstOrNull { isBluetoothAudioType(it.type) }

        val connectedA2dpDevices: List<BluetoothDevice> = if (permissionGranted && btEnabled) {
            runCatching { a2dpProxy?.connectedDevices.orEmpty() }.getOrDefault(emptyList())
        } else {
            emptyList()
        }
        val connectedAddresses = connectedA2dpDevices.map { it.address }.toSet()

        val bondedDevices: Set<BluetoothDevice> = if (permissionGranted && btEnabled) {
            runCatching { adapter?.bondedDevices.orEmpty() }.getOrDefault(emptySet())
        } else {
            emptySet()
        }

        // Determine active BT address & name strictly from active media routing (so switching back to HDMI
        // while headphones stay connected accurately reports HDMI as active).
        val activeAddressFromAudio = activeBtOutput?.address?.takeIf { it.isNotBlank() && it != "00:00:00:00:00:00" }
        val activeDevice: BluetoothDevice? = when {
            activeAddressFromAudio != null ->
                connectedA2dpDevices.firstOrNull { it.address.equals(activeAddressFromAudio, ignoreCase = true) }
                    ?: bondedDevices.firstOrNull { it.address.equals(activeAddressFromAudio, ignoreCase = true) }
            activeBtOutput != null -> connectedA2dpDevices.firstOrNull()
            else -> null
        }

        val isBtActiveNow = activeBtOutput != null
        val activeDeviceName = when {
            activeDevice != null && permissionGranted -> safeDeviceName(activeDevice)
            activeBtOutput != null -> activeBtOutput.productName?.toString()?.takeIf { it.isNotBlank() } ?: "Bluetooth Audio"
            else -> null
        }
        val activeDeviceAddress = activeDevice?.address ?: activeAddressFromAudio

        // Night-mode guard: when Bluetooth headphones disconnect, optionally mute TV HDMI speakers immediately.
        if (triggerNightGuard && wasBluetoothActive && !isBtActiveNow) {
            val shouldMute = BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = true,
                isBluetoothActiveNow = false,
                muteOnDisconnectEnabled = muteOnDisconnect
            )
            if (shouldMute) {
                runCatching {
                    audioManager.adjustStreamVolume(
                        AudioManager.STREAM_MUSIC,
                        AudioManager.ADJUST_MUTE,
                        0
                    )
                }.onFailure { e ->
                    Log.w(TAG, "Failed to auto-mute TV on BT disconnect", e)
                }
            }
            lastDisconnectDeviceName = lastActiveBluetoothName ?: "Bluetooth"
            lastDisconnectAutoMuted = shouldMute
            lastDisconnectTimestampMs = System.currentTimeMillis()
            Log.i(TAG, "Bluetooth audio disconnected ($lastDisconnectDeviceName), autoMuted=$shouldMute")
        }

        wasBluetoothActive = isBtActiveNow
        if (isBtActiveNow && !activeDeviceName.isNullOrBlank()) {
            lastActiveBluetoothName = activeDeviceName
        }

        val devices = ArrayList<BluetoothAudioDeviceInfo>()
        if (permissionGranted && btEnabled) {
            val seen = HashSet<String>()
            val allCandidates = (connectedA2dpDevices + bondedDevices)
            for (device in allCandidates) {
                val addr = device.address ?: continue
                if (!seen.add(addr)) continue
                val isConnected = addr in connectedAddresses ||
                    (activeDeviceAddress != null && addr.equals(activeDeviceAddress, ignoreCase = true))
                val btClass = runCatching { device.bluetoothClass }.getOrNull()
                val uuids = runCatching { device.uuids?.map { it.uuid.toString() }.orEmpty() }.getOrDefault(emptyList())
                val isAudio = BluetoothAudioClassifier.isAudioDevice(
                    majorDeviceClass = btClass?.majorDeviceClass ?: 0,
                    hasAudioService = btClass?.hasService(BluetoothClass.Service.AUDIO) == true,
                    hasRenderService = btClass?.hasService(BluetoothClass.Service.RENDER) == true,
                    uuidStrings = uuids,
                    isConnectedA2dp = isConnected
                )
                if (!isAudio) continue

                val battery = if (isConnected) readBatteryLevel(device) else null
                val isActive = isBtActiveNow && activeDeviceAddress != null && addr.equals(activeDeviceAddress, ignoreCase = true)
                devices.add(
                    BluetoothAudioDeviceInfo(
                        address = addr,
                        name = safeDeviceName(device),
                        connected = isConnected,
                        active = isActive,
                        batteryLevel = battery
                    )
                )
            }
            devices.sortWith(
                compareByDescending<BluetoothAudioDeviceInfo> { it.active }
                    .thenByDescending { it.connected }
                    .thenBy { it.name.lowercase() }
            )
        }

        val activeBattery = devices.firstOrNull { it.active }?.batteryLevel
            ?: activeDevice?.let { if (permissionGranted) readBatteryLevel(it) else null }

        val snapshot = AudioOutputState(
            activeRoute = if (isBtActiveNow) AudioOutputState.ROUTE_BLUETOOTH else AudioOutputState.ROUTE_HDMI,
            activeDeviceAddress = if (isBtActiveNow) activeDeviceAddress else null,
            activeDeviceName = if (isBtActiveNow) activeDeviceName else null,
            activeDeviceBattery = if (isBtActiveNow) activeBattery else null,
            bluetoothEnabled = btEnabled,
            permissionGranted = permissionGranted,
            accessibilityEnabled = accessibilityEnabledProvider(),
            muteOnDisconnect = muteOnDisconnect,
            devices = devices,
            lastDisconnectDeviceName = lastDisconnectDeviceName,
            lastDisconnectAutoMuted = lastDisconnectAutoMuted,
            lastDisconnectTimestampMs = lastDisconnectTimestampMs
        )

        if (_stateFlow.value != snapshot) {
            _stateFlow.value = snapshot
        }
        return snapshot
    }

    fun openMediaOutputDialog(): Boolean {
        val pkg = activeMediaPackageProvider()?.takeIf { it.isNotBlank() } ?: context.packageName
        return runCatching {
            val intent = Intent(ACTION_LAUNCH_MEDIA_OUTPUT_DIALOG).apply {
                setPackage(SYSTEM_UI_PACKAGE)
                putExtra("package_name", pkg)
            }
            context.sendBroadcast(intent)
            true
        }.onFailure { e ->
            Log.w(TAG, "Failed to broadcast LAUNCH_MEDIA_OUTPUT_DIALOG", e)
        }.getOrDefault(false)
    }

    fun dismissMediaOutputDialog() {
        runCatching {
            val intent = Intent(ACTION_DISMISS_MEDIA_OUTPUT_DIALOG).apply {
                setPackage(SYSTEM_UI_PACKAGE)
            }
            context.sendBroadcast(intent)
        }
    }

    fun openBluetoothPairing(): Boolean {
        val tvPairing = Intent(ACTION_TV_CONNECT_INPUT).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val startedTvPairing = runCatching {
            context.startActivity(tvPairing)
            true
        }.getOrDefault(false)
        if (startedTvPairing) return true
        return openBluetoothSettings()
    }

    fun openBluetoothSettings(): Boolean {
        return runCatching {
            val intent = Intent(Settings.ACTION_BLUETOOTH_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        }.onFailure { e ->
            Log.w(TAG, "Failed to open Bluetooth settings", e)
        }.getOrDefault(false)
    }

    suspend fun handleAction(
        action: String,
        address: String?,
        deviceName: String?,
        muteOnDisconnectFlag: Boolean?
    ): AudioOutputActionResponse = actionMutex.withLock {
        when (action.lowercase()) {
            "open_output_dialog" -> {
                val ok = openMediaOutputDialog()
                AudioOutputActionResponse(ok = true, handled = ok, state = currentStateSnapshot())
            }
            "open_pairing" -> {
                val ok = openBluetoothPairing()
                AudioOutputActionResponse(ok = true, handled = ok, state = currentStateSnapshot())
            }
            "open_settings" -> {
                val ok = openBluetoothSettings()
                AudioOutputActionResponse(ok = true, handled = ok, state = currentStateSnapshot())
            }
            "set_night_guard" -> {
                if (muteOnDisconnectFlag != null) {
                    muteOnDisconnect = muteOnDisconnectFlag
                }
                AudioOutputActionResponse(ok = true, handled = true, state = currentStateSnapshot())
            }
            "switch_hdmi" -> {
                val handled = withContext(Dispatchers.IO) {
                    switchOutputViaAccessibility(targetDeviceName = null, mode = AccessibilitySwitchMode.SWITCH_HDMI)
                }
                val updated = refreshState(triggerNightGuard = false)
                AudioOutputActionResponse(
                    ok = true,
                    handled = handled,
                    message = if (handled) null else "Opened TV audio output dialog",
                    state = updated
                )
            }
            "connect" -> {
                val resolvedName = resolveTargetName(address, deviceName)
                if (resolvedName.isNullOrBlank()) {
                    return@withLock AudioOutputActionResponse(
                        ok = false,
                        handled = false,
                        message = "Device name required",
                        state = currentStateSnapshot()
                    )
                }
                val handled = withContext(Dispatchers.IO) {
                    switchOutputViaAccessibility(targetDeviceName = resolvedName, mode = AccessibilitySwitchMode.CONNECT_BT)
                }
                val updated = refreshState(triggerNightGuard = false)
                AudioOutputActionResponse(
                    ok = true,
                    handled = handled,
                    message = if (handled) null else "Opened Bluetooth settings on TV",
                    state = updated
                )
            }
            "disconnect" -> {
                val resolvedName = resolveTargetName(address, deviceName)
                if (resolvedName.isNullOrBlank()) {
                    return@withLock AudioOutputActionResponse(
                        ok = false,
                        handled = false,
                        message = "Device name required",
                        state = currentStateSnapshot()
                    )
                }
                val handled = withContext(Dispatchers.IO) {
                    switchOutputViaAccessibility(targetDeviceName = resolvedName, mode = AccessibilitySwitchMode.DISCONNECT_BT)
                }
                val updated = refreshState(triggerNightGuard = false)
                AudioOutputActionResponse(
                    ok = true,
                    handled = handled,
                    message = if (handled) null else "Opened Bluetooth settings on TV",
                    state = updated
                )
            }
            else -> AudioOutputActionResponse(
                ok = false,
                handled = false,
                message = "Unknown audio output action: $action",
                state = currentStateSnapshot()
            )
        }
    }

    private enum class AccessibilitySwitchMode {
        SWITCH_HDMI,
        CONNECT_BT,
        DISCONNECT_BT
    }

    private fun switchOutputViaAccessibility(
        targetDeviceName: String?,
        mode: AccessibilitySwitchMode
    ): Boolean {
        val service = Tx5AccessibilityService.activeService()
        if (service == null) {
            // Accessibility service disabled: fall back to opening native TV UI so user can pick with D-pad.
            when (mode) {
                AccessibilitySwitchMode.SWITCH_HDMI -> openMediaOutputDialog()
                AccessibilitySwitchMode.CONNECT_BT, AccessibilitySwitchMode.DISCONNECT_BT -> openBluetoothSettings()
            }
            return false
        }

        return when (mode) {
            AccessibilitySwitchMode.SWITCH_HDMI -> {
                openMediaOutputDialog()
                val clicked = service.clickSystemUiMediaOutputItem(HDMI_LABELS, timeoutMs = 1800L)
                if (clicked) {
                    Thread.sleep(280L)
                    dismissMediaOutputDialog()
                    Thread.sleep(350L)
                }
                clicked
            }

            AccessibilitySwitchMode.CONNECT_BT -> {
                val name = targetDeviceName ?: return false
                // Fast path: non-intrusive SystemUI Media Output overlay right over the playing video.
                openMediaOutputDialog()
                val clickedInOverlay = service.clickSystemUiMediaOutputItem(listOf(name), timeoutMs = 1400L)
                if (clickedInOverlay) {
                    Thread.sleep(300L)
                    dismissMediaOutputDialog()
                    Thread.sleep(500L)
                    return true
                }
                dismissMediaOutputDialog()
                Thread.sleep(150L)

                // Fallback for disconnected paired device: automate Android Bluetooth Settings cleanly.
                openBluetoothSettings()
                val handled = service.toggleBluetoothDeviceInSettings(deviceName = name, connect = true)
                Thread.sleep(500L)
                handled
            }

            AccessibilitySwitchMode.DISCONNECT_BT -> {
                val name = targetDeviceName ?: return false
                openBluetoothSettings()
                val handled = service.toggleBluetoothDeviceInSettings(deviceName = name, connect = false)
                Thread.sleep(500L)
                handled
            }
        }
    }

    private fun resolveTargetName(address: String?, explicitName: String?): String? {
        if (!explicitName.isNullOrBlank()) return explicitName.trim()
        if (!address.isNullOrBlank()) {
            return _stateFlow.value.devices.firstOrNull {
                it.address.equals(address, ignoreCase = true)
            }?.name
        }
        return null
    }

    private fun hasBluetoothConnectPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
    }

    @SuppressLint("MissingPermission")
    private fun safeDeviceName(device: BluetoothDevice): String {
        val alias = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { device.alias }.getOrNull()
        } else {
            null
        }
        val name = alias?.takeIf { it.isNotBlank() }
            ?: runCatching { device.name }.getOrNull()?.takeIf { it.isNotBlank() }
        return name ?: device.address ?: "Bluetooth Audio"
    }

    private fun readBatteryLevel(device: BluetoothDevice): Int? {
        batteryCache[device.address]?.let { if (it in 0..100) return it }
        val reflected = runCatching {
            val method = BluetoothDevice::class.java.getMethod("getBatteryLevel")
            (method.invoke(device) as? Int)?.takeIf { it in 0..100 }
        }.getOrNull()
        if (reflected != null) {
            batteryCache[device.address] = reflected
        }
        return reflected
    }

    @Suppress("DEPRECATION")
    private fun extractBluetoothDevice(intent: Intent): BluetoothDevice? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
        } else {
            intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
        }
    }

    private fun isBluetoothAudioType(type: Int): Boolean {
        return type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && (
                type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                    type == AudioDeviceInfo.TYPE_BLE_SPEAKER
                )) ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                type == AudioDeviceInfo.TYPE_BLE_BROADCAST)
    }

    companion object {
        private const val TAG = "Tx5BluetoothAudio"
        private const val REFRESH_DEBOUNCE_MS = 150L
        private const val PREFS_NAME = "tx5_bluetooth_audio_prefs"
        private const val KEY_MUTE_ON_DISCONNECT = "mute_on_disconnect"

        private const val SYSTEM_UI_PACKAGE = "com.android.systemui"
        private const val ACTION_LAUNCH_MEDIA_OUTPUT_DIALOG = "com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG"
        private const val ACTION_DISMISS_MEDIA_OUTPUT_DIALOG = "com.android.systemui.action.DISMISS_MEDIA_OUTPUT_DIALOG"
        private const val ACTION_TV_CONNECT_INPUT = "com.google.android.intent.action.CONNECT_INPUT"
        private const val ACTION_A2DP_ACTIVE_DEVICE_CHANGED = "android.bluetooth.a2dp.profile.action.ACTIVE_DEVICE_CHANGED"
        private const val ACTION_BATTERY_LEVEL_CHANGED = "android.bluetooth.device.action.BATTERY_LEVEL_CHANGED"
        private const val EXTRA_BATTERY_LEVEL = "android.bluetooth.device.extra.BATTERY_LEVEL"

        private val HDMI_LABELS = listOf("外部设备", "External device", "HDMI", "电视", "TV")
    }
}
