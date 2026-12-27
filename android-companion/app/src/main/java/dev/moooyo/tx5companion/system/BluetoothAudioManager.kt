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
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService
import dev.moooyo.tx5companion.api.AudioOutputActionResponse
import dev.moooyo.tx5companion.api.AudioOutputState
import dev.moooyo.tx5companion.api.BluetoothAudioDeviceInfo
import dev.moooyo.tx5companion.api.NowPlayingState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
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
        muteOnDisconnectEnabled: Boolean,
        isIntentionalDisconnect: Boolean = false
    ): Boolean {
        if (isIntentionalDisconnect) return false
        return wasBluetoothActive && !isBluetoothActiveNow && muteOnDisconnectEnabled
    }
}

internal object BluetoothAutoPolicy {
    const val RECONNECT_COOLDOWN_MS = 60_000L

    fun shouldAutoReconnect(
        autoReconnectEnabled: Boolean,
        hasPreferredDevice: Boolean,
        isPreferredAlreadyActive: Boolean,
        isScreenInteractive: Boolean,
        manualDisconnectOverride: Boolean,
        nowElapsedMs: Long,
        lastAttemptElapsedMs: Long,
        ignoreCooldown: Boolean = false
    ): Boolean {
        if (!autoReconnectEnabled || !hasPreferredDevice || isPreferredAlreadyActive) return false
        if (!isScreenInteractive || manualDisconnectOverride) return false
        if (!ignoreCooldown && lastAttemptElapsedMs > 0L && (nowElapsedMs - lastAttemptElapsedMs) < RECONNECT_COOLDOWN_MS) {
            return false
        }
        return true
    }
}

class BluetoothAudioManager(
    private val context: Context,
    private val mediaStateFlow: StateFlow<NowPlayingState>,
    private val accessibilityEnabledProvider: () -> Boolean
) {
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val bluetoothManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private var workerThread: HandlerThread? = null
    @Volatile
    private var workerHandler: Handler? = null
    private val refreshLock = Any()
    private var pendingRefreshRunnable: Runnable? = null
    private var pendingNightGuard = false
    private val actionMutex = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var mediaCollectJob: Job? = null
    private var autoReconnectJob: Job? = null

    @Volatile
    private var a2dpProxy: BluetoothA2dp? = null

    @Volatile
    private var started = false

    @Volatile
    private var wasBluetoothActive = false

    @Volatile
    private var wasMediaPlaying = false

    @Volatile
    private var manualDisconnectOverride = false

    @Volatile
    private var lastAutoReconnectAttemptElapsedMs = 0L

    @Volatile
    private var suppressNightGuardUntilElapsedMs = 0L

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
            scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
        }

    var autoReconnectEnabled: Boolean
        get() = prefs.getBoolean(KEY_AUTO_RECONNECT, true)
        set(value) {
            prefs.edit().putBoolean(KEY_AUTO_RECONNECT, value).apply()
            if (value) {
                manualDisconnectOverride = false
            }
            scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
        }

    var autoDisconnectOnSleep: Boolean
        get() = prefs.getBoolean(KEY_AUTO_DISCONNECT_ON_SLEEP, true)
        set(value) {
            prefs.edit().putBoolean(KEY_AUTO_DISCONNECT_ON_SLEEP, value).apply()
            scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
        }

    private var preferredDeviceAddress: String?
        get() = prefs.getString(KEY_PREFERRED_ADDRESS, null)?.takeIf { it.isNotBlank() }
        set(value) {
            prefs.edit().apply {
                if (value.isNullOrBlank()) {
                    remove(KEY_PREFERRED_ADDRESS)
                    remove(KEY_PREFERRED_NAME)
                    putBoolean(KEY_PREFERRED_CLEARED, true)
                } else {
                    putString(KEY_PREFERRED_ADDRESS, value)
                    putBoolean(KEY_PREFERRED_CLEARED, false)
                }
            }.apply()
        }

    private var preferredDeviceName: String?
        get() = prefs.getString(KEY_PREFERRED_NAME, null)?.takeIf { it.isNotBlank() }
        set(value) {
            prefs.edit().apply {
                if (value.isNullOrBlank()) remove(KEY_PREFERRED_NAME) else putString(KEY_PREFERRED_NAME, value)
            }.apply()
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

    private val systemReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            when (action) {
                Intent.ACTION_SCREEN_ON -> {
                    Log.i(TAG, "TV screen woke up — clearing manual BT override and checking auto-reconnect")
                    manualDisconnectOverride = false
                    scheduleAutoReconnect(reason = "screen_on", delayMs = WAKE_RECONNECT_DELAY_MS, ignoreCooldown = true)
                    return
                }
                Intent.ACTION_SCREEN_OFF -> {
                    Log.i(TAG, "TV screen turned off — attempting silent Bluetooth release if enabled")
                    autoReconnectJob?.cancel()
                    manualDisconnectOverride = false
                    if (autoDisconnectOnSleep) {
                        handleScreenOffSilentDisconnect()
                    }
                    return
                }
                ACTION_BATTERY_LEVEL_CHANGED -> {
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
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(systemReceiver, filter, null, handler, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(systemReceiver, filter, null, handler)
        }

        runCatching {
            bluetoothManager?.adapter?.getProfileProxy(context, profileListener, BluetoothProfile.A2DP)
        }.onFailure { e ->
            Log.w(TAG, "Failed to bind BluetoothA2dp proxy", e)
        }

        // Observe MediaStateMonitor playback starts so a speaker that disconnected during idle
        // automatically reconnects the moment you start watching a video or live stream.
        wasMediaPlaying = mediaStateFlow.value.isPlaying
        mediaCollectJob = scope.launch {
            mediaStateFlow.collect { state ->
                val playingNow = state.isPlaying && state.tier != NowPlayingState.TIER_IDLE
                val startedPlaying = !wasMediaPlaying && playingNow
                wasMediaPlaying = playingNow
                if (startedPlaying) {
                    scheduleAutoReconnect(reason = "playback_start", delayMs = PLAYBACK_RECONNECT_DELAY_MS, ignoreCooldown = false)
                }
            }
        }

        scheduleRefresh(triggerNightGuard = false, delayMs = 0L)
    }

    fun stop() {
        if (!started) return
        started = false

        mediaCollectJob?.cancel()
        mediaCollectJob = null
        autoReconnectJob?.cancel()
        autoReconnectJob = null

        synchronized(refreshLock) {
            pendingRefreshRunnable?.let { workerHandler?.removeCallbacks(it) }
            pendingRefreshRunnable = null
            pendingNightGuard = false
        }

        runCatching { audioManager.unregisterAudioDeviceCallback(audioDeviceCallback) }
        runCatching { context.unregisterReceiver(systemReceiver) }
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

    private fun scheduleAutoReconnect(reason: String, delayMs: Long, ignoreCooldown: Boolean) {
        autoReconnectJob?.cancel()
        autoReconnectJob = scope.launch {
            if (delayMs > 0L) delay(delayMs)
            val snapshot = refreshState(triggerNightGuard = false)
            val prefAddr = snapshot.preferredDeviceAddress
            val prefName = snapshot.preferredDeviceName
            val prefDevice = snapshot.devices.firstOrNull {
                prefAddr != null && it.address.equals(prefAddr, ignoreCase = true)
            }
            val nowElapsed = SystemClock.elapsedRealtime()
            val shouldRun = BluetoothAutoPolicy.shouldAutoReconnect(
                autoReconnectEnabled = snapshot.autoReconnectEnabled,
                hasPreferredDevice = prefDevice != null && !prefName.isNullOrBlank(),
                isPreferredAlreadyActive = prefDevice?.active == true,
                isScreenInteractive = powerManager?.isInteractive != false,
                manualDisconnectOverride = manualDisconnectOverride,
                nowElapsedMs = nowElapsed,
                lastAttemptElapsedMs = lastAutoReconnectAttemptElapsedMs,
                ignoreCooldown = ignoreCooldown
            )
            if (!shouldRun || prefDevice == null || prefName.isNullOrBlank()) return@launch

            actionMutex.withLock {
                // Re-check inside lock so we never collide with an explicit user disconnect.
                val latest = refreshState(triggerNightGuard = false)
                val latestPref = latest.devices.firstOrNull { it.address.equals(prefDevice.address, ignoreCase = true) }
                if (latestPref?.active == true || manualDisconnectOverride || powerManager?.isInteractive == false) {
                    return@withLock
                }
                lastAutoReconnectAttemptElapsedMs = SystemClock.elapsedRealtime()
                Log.i(TAG, "Auto-reconnecting preferred Bluetooth audio '$prefName' (reason=$reason)")
                val connected = connectDeviceInternal(address = prefDevice.address, deviceName = prefName)
                Log.i(TAG, "Auto-reconnect '$prefName' finished: handled=$connected")
                refreshState(triggerNightGuard = false)
            }
        }
    }

    private fun handleScreenOffSilentDisconnect() {
        scope.launch {
            val snapshot = _stateFlow.value
            val targetAddr = snapshot.activeDeviceAddress ?: snapshot.preferredDeviceAddress ?: return@launch
            if (snapshot.activeRoute != AudioOutputState.ROUTE_BLUETOOTH) return@launch
            suppressNightGuardUntilElapsedMs = SystemClock.elapsedRealtime() + INTENTIONAL_DISCONNECT_GUARD_MS
            val disconnected = tryReflectA2dpDisconnect(targetAddr)
            Log.i(TAG, "Screen-off silent A2DP disconnect ($targetAddr): $disconnected")
            if (disconnected) {
                refreshState(triggerNightGuard = false)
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

        // Determine active BT address & name strictly from active media routing.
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

        // Night-mode guard: mute TV HDMI speakers when BT disconnects unexpectedly (skipped on intentional sleep/manual disconnect).
        if (triggerNightGuard && wasBluetoothActive && !isBtActiveNow) {
            val isIntentional = SystemClock.elapsedRealtime() < suppressNightGuardUntilElapsedMs
            val shouldMute = BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = true,
                isBluetoothActiveNow = false,
                muteOnDisconnectEnabled = muteOnDisconnect,
                isIntentionalDisconnect = isIntentional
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
            if (!isIntentional) {
                lastDisconnectDeviceName = lastActiveBluetoothName ?: "Bluetooth"
                lastDisconnectAutoMuted = shouldMute
                lastDisconnectTimestampMs = System.currentTimeMillis()
                Log.i(TAG, "Bluetooth audio disconnected ($lastDisconnectDeviceName), autoMuted=$shouldMute")
            }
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

        // Auto-select sole paired BT audio device as preferred unless user explicitly cleared it.
        var prefAddr = preferredDeviceAddress
        var prefName = preferredDeviceName
        if (prefAddr == null && !prefs.getBoolean(KEY_PREFERRED_CLEARED, false) && devices.size == 1) {
            prefAddr = devices[0].address
            prefName = devices[0].name
            preferredDeviceAddress = prefAddr
            preferredDeviceName = prefName
        } else if (prefAddr != null) {
            val matched = devices.firstOrNull { it.address.equals(prefAddr, ignoreCase = true) }
            if (matched != null && matched.name != prefName) {
                prefName = matched.name
                preferredDeviceName = prefName
            }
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
            preferredDeviceAddress = prefAddr,
            preferredDeviceName = prefName,
            autoReconnectEnabled = autoReconnectEnabled,
            autoDisconnectOnSleep = autoDisconnectOnSleep,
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
        val pkg = mediaStateFlow.value.packageName?.takeIf { it.isNotBlank() } ?: context.packageName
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
        muteOnDisconnectFlag: Boolean?,
        autoReconnectFlag: Boolean?,
        autoDisconnectOnSleepFlag: Boolean?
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
                AudioOutputActionResponse(ok = true, handled = true, state = refreshState(triggerNightGuard = false))
            }
            "set_preferred" -> {
                if (address.isNullOrBlank()) {
                    preferredDeviceAddress = null
                    preferredDeviceName = null
                } else {
                    val resolvedName = resolveTargetName(address, deviceName) ?: address
                    preferredDeviceAddress = address
                    preferredDeviceName = resolvedName
                    manualDisconnectOverride = false
                }
                AudioOutputActionResponse(ok = true, handled = true, state = refreshState(triggerNightGuard = false))
            }
            "set_auto_policy" -> {
                if (autoReconnectFlag != null) {
                    prefs.edit().putBoolean(KEY_AUTO_RECONNECT, autoReconnectFlag).apply()
                    if (autoReconnectFlag) manualDisconnectOverride = false
                }
                if (autoDisconnectOnSleepFlag != null) {
                    prefs.edit().putBoolean(KEY_AUTO_DISCONNECT_ON_SLEEP, autoDisconnectOnSleepFlag).apply()
                }
                // If user turned on automation with no preferred device selected yet, pick the active or sole device.
                if ((autoReconnectEnabled || autoDisconnectOnSleep) && preferredDeviceAddress == null) {
                    val current = refreshState(triggerNightGuard = false)
                    val candidate = current.devices.firstOrNull { it.active } ?: current.devices.firstOrNull()
                    if (candidate != null) {
                        preferredDeviceAddress = candidate.address
                        preferredDeviceName = candidate.name
                    }
                }
                AudioOutputActionResponse(ok = true, handled = true, state = refreshState(triggerNightGuard = false))
            }
            "prepare_sleep_disconnect" -> {
                val current = refreshState(triggerNightGuard = false)
                if (!current.autoDisconnectOnSleep || current.activeRoute != AudioOutputState.ROUTE_BLUETOOTH) {
                    return@withLock AudioOutputActionResponse(ok = true, handled = false, state = current)
                }
                val targetAddr = current.activeDeviceAddress ?: current.preferredDeviceAddress
                val targetName = current.activeDeviceName ?: current.preferredDeviceName
                if (targetName.isNullOrBlank()) {
                    return@withLock AudioOutputActionResponse(ok = true, handled = false, state = current)
                }
                suppressNightGuardUntilElapsedMs = SystemClock.elapsedRealtime() + INTENTIONAL_DISCONNECT_GUARD_MS
                manualDisconnectOverride = false
                val handled = withContext(Dispatchers.IO) {
                    disconnectDeviceInternal(address = targetAddr, deviceName = targetName)
                }
                val updated = refreshState(triggerNightGuard = false)
                AudioOutputActionResponse(ok = true, handled = handled, state = updated)
            }
            "switch_hdmi" -> {
                manualDisconnectOverride = true
                suppressNightGuardUntilElapsedMs = SystemClock.elapsedRealtime() + INTENTIONAL_DISCONNECT_GUARD_MS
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
                manualDisconnectOverride = false
                val handled = withContext(Dispatchers.IO) {
                    connectDeviceInternal(address = address, deviceName = resolvedName)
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
                manualDisconnectOverride = true
                suppressNightGuardUntilElapsedMs = SystemClock.elapsedRealtime() + INTENTIONAL_DISCONNECT_GUARD_MS
                val handled = withContext(Dispatchers.IO) {
                    disconnectDeviceInternal(address = address, deviceName = resolvedName)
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

    private fun connectDeviceInternal(address: String?, deviceName: String): Boolean {
        if (!address.isNullOrBlank() && tryReflectA2dpConnect(address)) {
            Thread.sleep(500L)
            return true
        }
        val alreadyConnected = _stateFlow.value.devices.any {
            (address != null && it.address.equals(address, ignoreCase = true) ||
                it.name.equals(deviceName, ignoreCase = true)) && it.connected
        }
        return switchOutputViaAccessibility(
            targetDeviceName = deviceName,
            mode = if (alreadyConnected) AccessibilitySwitchMode.ACTIVATE_CONNECTED_BT else AccessibilitySwitchMode.CONNECT_BT
        )
    }

    private fun disconnectDeviceInternal(address: String?, deviceName: String): Boolean {
        if (!address.isNullOrBlank() && tryReflectA2dpDisconnect(address)) {
            Thread.sleep(350L)
            return true
        }
        return switchOutputViaAccessibility(targetDeviceName = deviceName, mode = AccessibilitySwitchMode.DISCONNECT_BT)
    }

    @SuppressLint("MissingPermission")
    private fun tryReflectA2dpConnect(address: String): Boolean {
        val proxy = a2dpProxy ?: return false
        val device = findBondedDevice(address) ?: return false
        return runCatching {
            val method = BluetoothA2dp::class.java.getMethod("connect", BluetoothDevice::class.java)
            (method.invoke(proxy, device) as? Boolean) == true
        }.getOrDefault(false)
    }

    @SuppressLint("MissingPermission")
    private fun tryReflectA2dpDisconnect(address: String): Boolean {
        val proxy = a2dpProxy ?: return false
        val device = findBondedDevice(address) ?: return false
        return runCatching {
            val method = BluetoothA2dp::class.java.getMethod("disconnect", BluetoothDevice::class.java)
            (method.invoke(proxy, device) as? Boolean) == true
        }.getOrDefault(false)
    }

    @SuppressLint("MissingPermission")
    private fun findBondedDevice(address: String): BluetoothDevice? {
        if (!hasBluetoothConnectPermission()) return null
        return runCatching {
            bluetoothManager?.adapter?.bondedDevices?.firstOrNull {
                it.address.equals(address, ignoreCase = true)
            }
        }.getOrNull()
    }

    private enum class AccessibilitySwitchMode {
        SWITCH_HDMI,
        ACTIVATE_CONNECTED_BT,
        CONNECT_BT,
        DISCONNECT_BT
    }

    private fun switchOutputViaAccessibility(
        targetDeviceName: String?,
        mode: AccessibilitySwitchMode
    ): Boolean {
        val service = Tx5AccessibilityService.activeService()
        if (service == null) {
            when (mode) {
                AccessibilitySwitchMode.SWITCH_HDMI, AccessibilitySwitchMode.ACTIVATE_CONNECTED_BT -> openMediaOutputDialog()
                AccessibilitySwitchMode.CONNECT_BT, AccessibilitySwitchMode.DISCONNECT_BT -> openBluetoothSettings()
            }
            return false
        }

        return when (mode) {
            AccessibilitySwitchMode.SWITCH_HDMI -> {
                openMediaOutputDialog()
                val clicked = service.clickSystemUiMediaOutputItem(HDMI_LABELS, timeoutMs = 1800L)
                Thread.sleep(280L)
                service.dismissSystemUiMediaOutputDialog()
                Thread.sleep(300L)
                clicked
            }

            AccessibilitySwitchMode.ACTIVATE_CONNECTED_BT -> {
                val name = targetDeviceName ?: return false
                openMediaOutputDialog()
                val clickedInOverlay = service.clickSystemUiMediaOutputItem(listOf(name), timeoutMs = 1400L)
                Thread.sleep(280L)
                service.dismissSystemUiMediaOutputDialog()
                if (clickedInOverlay) {
                    Thread.sleep(450L)
                    return true
                }
                Thread.sleep(150L)
                openBluetoothSettings()
                val handled = service.toggleBluetoothDeviceInSettings(deviceName = name, connect = true)
                Thread.sleep(450L)
                handled
            }

            AccessibilitySwitchMode.CONNECT_BT -> {
                val name = targetDeviceName ?: return false
                // Disconnected paired devices are not listed in SystemUI's Media Output dialog on TX5;
                // open Connected Devices settings directly for a clean single-click reconnect.
                service.dismissSystemUiMediaOutputDialog()
                openBluetoothSettings()
                val handled = service.toggleBluetoothDeviceInSettings(deviceName = name, connect = true)
                Thread.sleep(450L)
                handled
            }

            AccessibilitySwitchMode.DISCONNECT_BT -> {
                val name = targetDeviceName ?: return false
                service.dismissSystemUiMediaOutputDialog()
                openBluetoothSettings()
                val handled = service.toggleBluetoothDeviceInSettings(deviceName = name, connect = false)
                Thread.sleep(450L)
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
        private const val WAKE_RECONNECT_DELAY_MS = 1_800L
        private const val PLAYBACK_RECONNECT_DELAY_MS = 400L
        private const val INTENTIONAL_DISCONNECT_GUARD_MS = 8_000L

        private const val PREFS_NAME = "tx5_bluetooth_audio_prefs"
        private const val KEY_MUTE_ON_DISCONNECT = "mute_on_disconnect"
        private const val KEY_PREFERRED_ADDRESS = "preferred_device_address"
        private const val KEY_PREFERRED_NAME = "preferred_device_name"
        private const val KEY_PREFERRED_CLEARED = "preferred_device_cleared"
        private const val KEY_AUTO_RECONNECT = "auto_reconnect_enabled"
        private const val KEY_AUTO_DISCONNECT_ON_SLEEP = "auto_disconnect_on_sleep"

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
