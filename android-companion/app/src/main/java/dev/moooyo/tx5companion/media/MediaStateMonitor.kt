package dev.moooyo.tx5companion.media

import android.content.ComponentName
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.AudioPlaybackConfiguration
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import dev.moooyo.tx5companion.accessibility.AccessibilitySignals
import dev.moooyo.tx5companion.api.MediaCustomAction
import dev.moooyo.tx5companion.api.MediaQueueItem
import dev.moooyo.tx5companion.api.NowPlayingState
import dev.moooyo.tx5companion.api.VolumeStatusResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap

data class SeekRelativeResult(
    val handled: Boolean,
    val targetPositionMs: Long? = null
)

class MediaStateMonitor(
    private val context: Context
) {
    private val mediaSessionManager =
        context.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val listenerComponent =
        ComponentName(context, CompanionNotificationListener::class.java)
    private val mainHandler = Handler(Looper.getMainLooper())

    val artworkCache = ArtworkCache()

    private class TrackedController(
        val controller: MediaController,
        val callback: MediaController.Callback,
        @Volatile var metadata: MediaMetadata?,
        @Volatile var playbackState: PlaybackState?,
        @Volatile var queue: List<MediaSession.QueueItem>?,
        @Volatile var metadataVersion: Long = 1L,
        var parsedMetadataVersion: Long = 0L,
        @Volatile var cachedTitle: String? = null,
        @Volatile var cachedSubtitle: String? = null,
        @Volatile var cachedDurationMs: Long = 0L,
        @Volatile var cachedArtworkHash: String? = null,
        @Volatile var liveCandidateSinceElapsedMs: Long = 0L,
        @Volatile var liveConfirmed: Boolean = false
    )

    private val lock = Any()
    private val trackedControllers = LinkedHashMap<MediaController, TrackedController>()
    private val appLabelCache = ConcurrentHashMap<String, String>()
    private var pendingLiveConfirmRunnable: Runnable? = null

    @Volatile
    private var audioPlaybackActive: Boolean = false

    @Volatile
    private var sessionListenerRegistered: Boolean = false

    @Volatile
    private var started: Boolean = false

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var accessibilityCollectJob: Job? = null
    private var recomputeWorkerJob: Job? = null
    private val recomputeSignal = Channel<Unit>(Channel.CONFLATED)

    private val _stateFlow = MutableStateFlow(
        NowPlayingState(
            tier = NowPlayingState.TIER_IDLE,
            timestampMs = System.currentTimeMillis()
        )
    )
    val stateFlow: StateFlow<NowPlayingState> = _stateFlow.asStateFlow()

    private val activeSessionsListener = MediaSessionManager.OnActiveSessionsChangedListener { controllers ->
        syncControllers(controllers ?: emptyList())
        requestRecompute()
    }

    private val audioPlaybackCallback = object : AudioManager.AudioPlaybackCallback() {
        override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>?) {
            audioPlaybackActive = isMediaAudioActive(configs)
            requestRecompute()
        }
    }

    fun start() {
        if (started) return
        started = true

        audioPlaybackActive = isMediaAudioActive(audioManager.activePlaybackConfigurations)
        audioManager.registerAudioPlaybackCallback(audioPlaybackCallback, mainHandler)

        tryAttachSessionListener()

        recomputeWorkerJob = scope.launch {
            for (signal in recomputeSignal) {
                recomputeAndEmit()
            }
        }

        accessibilityCollectJob = scope.launch {
            combine(
                AccessibilitySignals.currentForegroundPackage,
                AccessibilitySignals.fallbackTitle
            ) { pkg, title -> Pair(pkg, title) }
                .collect {
                    requestRecompute()
                }
        }

        requestRecompute()
    }

    fun stop() {
        if (!started) return
        started = false

        accessibilityCollectJob?.cancel()
        accessibilityCollectJob = null
        recomputeWorkerJob?.cancel()
        recomputeWorkerJob = null
        scheduleLiveConfirmationCheck(delayMs = null)

        try {
            audioManager.unregisterAudioPlaybackCallback(audioPlaybackCallback)
        } catch (_: Exception) {
        }

        if (sessionListenerRegistered) {
            try {
                mediaSessionManager.removeOnActiveSessionsChangedListener(activeSessionsListener)
            } catch (_: Exception) {
            }
            sessionListenerRegistered = false
        }

        synchronized(lock) {
            for ((controller, tracked) in trackedControllers) {
                try {
                    controller.unregisterCallback(tracked.callback)
                } catch (_: Exception) {
                }
            }
            trackedControllers.clear()
        }
    }

    fun refreshSessions() {
        if (!started) return
        tryAttachSessionListener()
        requestRecompute()
    }

    /**
     * Returns a fresh snapshot with positionMs extrapolated to the current instant.
     */
    fun currentStateSnapshot(): NowPlayingState {
        return computeCurrentState()
    }

    fun seekTo(positionMs: Long): Boolean {
        val tracked = findPrimaryTracked() ?: return false
        val state = tracked.playbackState ?: return false
        val canSeek = (state.actions and PlaybackState.ACTION_SEEK_TO) != 0L
        if (!canSeek) return false

        ensureMetadataParsed(tracked)
        val durationMs = tracked.cachedDurationMs
        val target = if (durationMs > 0L) {
            positionMs.coerceIn(0L, durationMs)
        } else {
            positionMs.coerceAtLeast(0L)
        }

        tracked.controller.transportControls.seekTo(target)
        return true
    }

    fun seekRelative(deltaMs: Long): SeekRelativeResult {
        val tracked = findPrimaryTracked() ?: return SeekRelativeResult(handled = false)
        val state = tracked.playbackState ?: return SeekRelativeResult(handled = false)
        val canSeek = (state.actions and PlaybackState.ACTION_SEEK_TO) != 0L
        if (!canSeek) return SeekRelativeResult(handled = false)

        ensureMetadataParsed(tracked)
        val durationMs = tracked.cachedDurationMs
        val currentPos = StateResolver.extrapolatePositionMs(
            basePositionMs = state.position,
            lastUpdateElapsedMs = state.lastPositionUpdateTime,
            nowElapsedMs = SystemClock.elapsedRealtime(),
            playbackSpeed = state.playbackSpeed,
            durationMs = durationMs,
            isPlaying = state.state == PlaybackState.STATE_PLAYING
        )
        val rawTarget = (currentPos + deltaMs).coerceAtLeast(0L)
        val target = if (durationMs > 0L) rawTarget.coerceAtMost(durationMs) else rawTarget

        tracked.controller.transportControls.seekTo(target)
        return SeekRelativeResult(handled = true, targetPositionMs = target)
    }

    fun dispatchAction(action: String): Boolean {
        val tracked = findPrimaryTracked() ?: return false
        val controls = tracked.controller.transportControls
        val playbackStatus = tracked.playbackState?.state
        val isPlaying = playbackStatus == PlaybackState.STATE_PLAYING ||
            playbackStatus == PlaybackState.STATE_BUFFERING

        return when (action) {
            "play" -> {
                controls.play()
                true
            }
            "pause" -> {
                controls.pause()
                true
            }
            "toggle" -> {
                if (isPlaying) controls.pause() else controls.play()
                true
            }
            "next" -> {
                controls.skipToNext()
                true
            }
            "previous" -> {
                controls.skipToPrevious()
                true
            }
            "fastForward" -> {
                controls.fastForward()
                true
            }
            "rewind" -> {
                controls.rewind()
                true
            }
            "stop" -> {
                controls.stop()
                true
            }
            else -> false
        }
    }

    fun setPlaybackSpeed(speed: Float): Boolean {
        if (!speed.isFinite() || speed <= 0f) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val tracked = findPrimaryTracked() ?: return false
        val state = tracked.playbackState ?: return false
        val canSetSpeed = (state.actions and PlaybackState.ACTION_SET_PLAYBACK_SPEED) != 0L
        if (!canSetSpeed) return false

        tracked.controller.transportControls.setPlaybackSpeed(speed)
        return true
    }

    fun skipToQueueItem(queueId: Long): Boolean {
        val tracked = findPrimaryTracked() ?: return false
        val actions = tracked.playbackState?.actions ?: 0L
        val canSkip = (actions and PlaybackState.ACTION_SKIP_TO_QUEUE_ITEM) != 0L
        val hasQueueItem = tracked.queue?.any { it.queueId == queueId } == true
        if (!canSkip && !hasQueueItem) return false

        tracked.controller.transportControls.skipToQueueItem(queueId)
        return true
    }

    fun sendCustomAction(action: String): Boolean {
        val trimmed = action.trim()
        if (trimmed.isEmpty()) return false
        val tracked = findPrimaryTracked() ?: return false
        val available = tracked.playbackState?.customActions.orEmpty()
        if (available.none { it.action == trimmed }) return false

        tracked.controller.transportControls.sendCustomAction(trimmed, null)
        return true
    }

    fun getVolumeStatus(): VolumeStatusResponse {
        val volume = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        val maxVolume = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val muted = audioManager.isStreamMute(AudioManager.STREAM_MUSIC) || (volume == 0 && maxVolume > 0)
        return VolumeStatusResponse(
            ok = true,
            volume = volume,
            maxVolume = maxVolume,
            muted = muted
        )
    }

    fun adjustVolume(action: String): VolumeStatusResponse? {
        val direction = when (action) {
            "up" -> AudioManager.ADJUST_RAISE
            "down" -> AudioManager.ADJUST_LOWER
            "mute_toggle" -> AudioManager.ADJUST_TOGGLE_MUTE
            else -> return null
        }
        audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, 0)
        return getVolumeStatus()
    }

    /**
     * Directly sets STREAM_MUSIC volume via AudioManager, completely bypassing virtual-remote
     * uinput / InputDispatcher / vendor PhoneWindowManager hooks that stall 100-270ms per key.
     */
    fun setVolume(targetVolume: Int, showUi: Boolean = true): VolumeStatusResponse {
        val maxVolume = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val clamped = targetVolume.coerceIn(0, maxVolume)
        if (clamped > 0 && audioManager.isStreamMute(AudioManager.STREAM_MUSIC)) {
            audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_UNMUTE, 0)
        }
        val flags = if (showUi) AudioManager.FLAG_SHOW_UI else 0
        audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, clamped, flags)
        return getVolumeStatus()
    }

    private fun tryAttachSessionListener() {
        try {
            if (!sessionListenerRegistered) {
                mediaSessionManager.addOnActiveSessionsChangedListener(
                    activeSessionsListener,
                    listenerComponent,
                    mainHandler
                )
                sessionListenerRegistered = true
            }
            val currentSessions = mediaSessionManager.getActiveSessions(listenerComponent)
            syncControllers(currentSessions)
        } catch (se: SecurityException) {
            sessionListenerRegistered = false
            Log.d(TAG, "NotificationListener access not granted yet; MediaSession inactive")
        } catch (e: Exception) {
            Log.w(TAG, "Failed to attach MediaSession listener", e)
        }
    }

    private fun syncControllers(newControllers: List<MediaController>) {
        synchronized(lock) {
            val newSet = newControllers.toSet()

            val iterator = trackedControllers.entries.iterator()
            while (iterator.hasNext()) {
                val (controller, tracked) = iterator.next()
                if (controller !in newSet) {
                    try {
                        controller.unregisterCallback(tracked.callback)
                    } catch (_: Exception) {
                    }
                    iterator.remove()
                }
            }

            for (controller in newControllers) {
                if (controller !in trackedControllers) {
                    lateinit var tracked: TrackedController
                    val callback = object : MediaController.Callback() {
                        override fun onPlaybackStateChanged(state: PlaybackState?) {
                            tracked.playbackState = state
                            requestRecompute()
                        }

                        override fun onMetadataChanged(metadata: MediaMetadata?) {
                            tracked.metadata = metadata
                            tracked.metadataVersion += 1L
                            requestRecompute()
                        }

                        override fun onQueueChanged(queue: MutableList<MediaSession.QueueItem>?) {
                            tracked.queue = queue?.toList()
                            requestRecompute()
                        }

                        override fun onSessionDestroyed() {
                            synchronized(lock) {
                                trackedControllers.remove(controller)
                            }
                            requestRecompute()
                        }
                    }
                    tracked = TrackedController(
                        controller = controller,
                        callback = callback,
                        metadata = runCatching { controller.metadata }.getOrNull(),
                        playbackState = runCatching { controller.playbackState }.getOrNull(),
                        queue = runCatching { controller.queue?.toList() }.getOrNull()
                    )
                    try {
                        controller.registerCallback(callback, mainHandler)
                        trackedControllers[controller] = tracked
                    } catch (e: Exception) {
                        Log.w(TAG, "Failed to register callback for ${controller.packageName}", e)
                    }
                }
            }
        }
    }

    private fun requestRecompute() {
        recomputeSignal.trySend(Unit)
    }

    private fun findPrimaryTracked(): TrackedController? {
        val foregroundPkg = AccessibilitySignals.currentForegroundPackage.value
        val trackedList = synchronized(lock) { trackedControllers.values.toList() }
        if (trackedList.isEmpty()) return null

        // Use cached playback state without Binder IPC or artwork JPEG encoding so control actions stay fast.
        val snapshots = trackedList.map { it to toSessionSnapshot(it, includeHeavyMetadata = false) }
        val selected = StateResolver.selectPrimarySession(
            sessions = snapshots.map { it.second },
            foregroundPackage = foregroundPkg
        ) ?: return null

        return snapshots.firstOrNull { it.second == selected }?.first
    }

    private fun recomputeAndEmit() {
        val next = computeCurrentState()
        val previous = _stateFlow.value
        if (!StateResolver.isSemanticallyEquivalent(previous, next)) {
            _stateFlow.value = next
        }
    }

    private fun computeCurrentState(): NowPlayingState {
        val nowWallMs = System.currentTimeMillis()
        val nowElapsedMs = SystemClock.elapsedRealtime()
        val trackedList = synchronized(lock) { trackedControllers.values.toList() }
        val foregroundPkg = AccessibilitySignals.currentForegroundPackage.value

        // Select the primary controller from lightweight cached state first, then only resolve
        // metadata / artwork / queue for that single winning session.
        val lightweightPairs = trackedList.map { it to toSessionSnapshot(it, includeHeavyMetadata = false) }
        val selectedLight = StateResolver.selectPrimarySession(
            sessions = lightweightPairs.map { it.second },
            foregroundPackage = foregroundPkg
        )
        val primaryTracked = selectedLight?.let { sel ->
            lightweightPairs.firstOrNull { it.second == sel }?.first
        }
        val snapshots: List<SessionSnapshot>
        val liveConfirmDelayMs: Long?
        if (primaryTracked != null) {
            val primarySnapshot = toSessionSnapshot(primaryTracked, includeHeavyMetadata = true)
            liveConfirmDelayMs = updateLiveTracking(
                tracked = primaryTracked,
                status = primarySnapshot.playbackState,
                durationMs = primarySnapshot.durationMs,
                nowElapsedMs = nowElapsedMs
            )
            snapshots = listOf(
                primarySnapshot.copy(
                    liveCandidateSinceElapsedMs = primaryTracked.liveCandidateSinceElapsedMs,
                    isLiveConfirmed = primaryTracked.liveConfirmed
                )
            )
        } else {
            liveConfirmDelayMs = null
            snapshots = lightweightPairs.map { it.second }
        }
        scheduleLiveConfirmationCheck(liveConfirmDelayMs)

        val foregroundAppName = foregroundPkg?.let { resolveAppLabel(it) }
        val fallbackTitle = AccessibilitySignals.fallbackTitle.value

        val resolved = StateResolver.resolve(
            sessions = snapshots,
            audioPlaybackActive = audioPlaybackActive || audioManager.isMusicActive,
            foregroundPackage = foregroundPkg,
            foregroundAppName = foregroundAppName,
            fallbackTitle = fallbackTitle,
            nowWallMs = nowWallMs,
            nowElapsedMs = nowElapsedMs,
            selfPackageName = context.packageName
        )

        if (resolved.artworkHash == null) {
            artworkCache.clearLatest()
        }
        return resolved
    }

    private fun updateLiveTracking(
        tracked: TrackedController,
        status: PlaybackStatus,
        durationMs: Long,
        nowElapsedMs: Long
    ): Long? {
        synchronized(tracked) {
            if (durationMs > 0L || status == PlaybackStatus.STOPPED || status == PlaybackStatus.NONE) {
                tracked.liveCandidateSinceElapsedMs = 0L
                tracked.liveConfirmed = false
                return null
            }
            if (tracked.liveConfirmed) {
                return null
            }
            if (status != PlaybackStatus.PLAYING) {
                tracked.liveCandidateSinceElapsedMs = 0L
                return null
            }
            if (tracked.liveCandidateSinceElapsedMs == 0L) {
                tracked.liveCandidateSinceElapsedMs = nowElapsedMs
                return StateResolver.LIVE_CONFIRMATION_DELAY_MS
            }
            val elapsed = nowElapsedMs - tracked.liveCandidateSinceElapsedMs
            if (elapsed >= StateResolver.LIVE_CONFIRMATION_DELAY_MS) {
                tracked.liveConfirmed = true
                return null
            }
            return (StateResolver.LIVE_CONFIRMATION_DELAY_MS - elapsed).coerceAtLeast(1L)
        }
    }

    private fun scheduleLiveConfirmationCheck(delayMs: Long?) {
        synchronized(lock) {
            pendingLiveConfirmRunnable?.let { mainHandler.removeCallbacks(it) }
            pendingLiveConfirmRunnable = null
            if (delayMs == null || !started) return

            val runnable = Runnable {
                synchronized(lock) {
                    pendingLiveConfirmRunnable = null
                }
                requestRecompute()
            }
            pendingLiveConfirmRunnable = runnable
            mainHandler.postDelayed(runnable, delayMs)
        }
    }

    private fun toSessionSnapshot(
        tracked: TrackedController,
        includeHeavyMetadata: Boolean
    ): SessionSnapshot {
        val pkg = tracked.controller.packageName
        val state = tracked.playbackState

        val title: String?
        val subtitle: String?
        val durationMs: Long
        val artworkHash: String?
        if (includeHeavyMetadata) {
            ensureMetadataParsed(tracked)
            title = tracked.cachedTitle
            subtitle = tracked.cachedSubtitle
            durationMs = tracked.cachedDurationMs
            artworkHash = tracked.cachedArtworkHash
        } else {
            title = null
            subtitle = null
            durationMs = 0L
            artworkHash = null
        }

        val status = when (state?.state) {
            PlaybackState.STATE_PLAYING,
            PlaybackState.STATE_FAST_FORWARDING,
            PlaybackState.STATE_REWINDING -> PlaybackStatus.PLAYING
            PlaybackState.STATE_BUFFERING -> PlaybackStatus.BUFFERING
            PlaybackState.STATE_PAUSED -> PlaybackStatus.PAUSED
            PlaybackState.STATE_STOPPED -> PlaybackStatus.STOPPED
            else -> PlaybackStatus.NONE
        }

        val actions = state?.actions ?: 0L
        val canSeek = (actions and PlaybackState.ACTION_SEEK_TO) != 0L
        val canPause = (actions and (PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE)) != 0L
        val canSkipNext = (actions and PlaybackState.ACTION_SKIP_TO_NEXT) != 0L
        val canSkipPrevious = (actions and PlaybackState.ACTION_SKIP_TO_PREVIOUS) != 0L
        val canSetPlaybackSpeed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            (actions and PlaybackState.ACTION_SET_PLAYBACK_SPEED) != 0L
        } else {
            false
        }
        val bufferedPositionMs = state?.bufferedPosition?.coerceAtLeast(0L) ?: 0L
        val upcomingQueue = if (includeHeavyMetadata) {
            extractUpcomingQueue(
                rawQueue = tracked.queue,
                activeQueueItemId = state?.activeQueueItemId ?: MediaSession.QueueItem.UNKNOWN_ID.toLong()
            )
        } else {
            emptyList()
        }
        val customActions = if (includeHeavyMetadata) {
            extractCustomActions(state)
        } else {
            emptyList()
        }

        return SessionSnapshot(
            packageName = pkg,
            appName = if (includeHeavyMetadata) resolveAppLabel(pkg) else null,
            title = title,
            subtitle = subtitle,
            artworkHash = artworkHash,
            playbackState = status,
            basePositionMs = state?.position ?: 0L,
            bufferedPositionMs = bufferedPositionMs,
            lastPositionUpdateElapsedMs = state?.lastPositionUpdateTime ?: 0L,
            durationMs = durationMs,
            playbackSpeed = state?.playbackSpeed ?: 1.0f,
            canSeek = canSeek,
            canPause = canPause,
            canSkipNext = canSkipNext,
            canSkipPrevious = canSkipPrevious,
            canSetPlaybackSpeed = canSetPlaybackSpeed,
            queue = upcomingQueue,
            customActions = customActions
        )
    }

    private fun ensureMetadataParsed(tracked: TrackedController) {
        val targetVersion = tracked.metadataVersion
        val existingHash = tracked.cachedArtworkHash
        val artworkEvicted = existingHash != null && artworkCache.get(existingHash) == null
        if (tracked.parsedMetadataVersion == targetVersion && !artworkEvicted) return

        synchronized(tracked) {
            val latestVersion = tracked.metadataVersion
            val currentHash = tracked.cachedArtworkHash
            val stillEvicted = currentHash != null && artworkCache.get(currentHash) == null
            if (tracked.parsedMetadataVersion == latestVersion && !stillEvicted) return

            val metadata = tracked.metadata
            val previousTitle = tracked.cachedTitle
            val nextTitle = metadata?.let {
                it.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)
                    ?: it.getString(MediaMetadata.METADATA_KEY_TITLE)
            }?.trim()?.takeIf { it.isNotEmpty() }
            tracked.cachedTitle = nextTitle

            tracked.cachedSubtitle = metadata?.let {
                it.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE)
                    ?: it.getString(MediaMetadata.METADATA_KEY_ARTIST)
                    ?: it.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
                    ?: it.getString(MediaMetadata.METADATA_KEY_ALBUM)
            }?.trim()?.takeIf { it.isNotEmpty() }

            val nextDurationMs = metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION)?.coerceAtLeast(0L) ?: 0L
            tracked.cachedDurationMs = nextDurationMs
            if (nextDurationMs > 0L || (nextTitle != null && previousTitle != null && nextTitle != previousTitle)) {
                tracked.liveCandidateSinceElapsedMs = 0L
                tracked.liveConfirmed = false
            }
            tracked.cachedArtworkHash = extractArtworkHash(metadata)
            tracked.parsedMetadataVersion = latestVersion
        }
    }

    private fun extractUpcomingQueue(
        rawQueue: List<MediaSession.QueueItem>?,
        activeQueueItemId: Long
    ): List<MediaQueueItem> {
        if (rawQueue.isNullOrEmpty()) return emptyList()

        val startIndex = if (activeQueueItemId != MediaSession.QueueItem.UNKNOWN_ID.toLong()) {
            val activeIndex = rawQueue.indexOfFirst { it.queueId == activeQueueItemId }
            if (activeIndex >= 0) activeIndex + 1 else 0
        } else {
            0
        }
        if (startIndex >= rawQueue.size) return emptyList()

        val items = ArrayList<MediaQueueItem>(StateResolver.MAX_QUEUE_ITEMS)
        for (i in startIndex until rawQueue.size) {
            if (items.size >= StateResolver.MAX_QUEUE_ITEMS) break
            val item = rawQueue[i]
            val desc = item.description
            val title = desc?.title?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: continue
            val subtitle = (desc.subtitle ?: desc.description)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            items.add(
                MediaQueueItem(
                    queueId = item.queueId,
                    title = title,
                    subtitle = subtitle
                )
            )
        }
        return items
    }

    private fun extractCustomActions(state: PlaybackState?): List<MediaCustomAction> {
        val raw = state?.customActions
        if (raw.isNullOrEmpty()) return emptyList()

        val items = ArrayList<MediaCustomAction>(StateResolver.MAX_CUSTOM_ACTIONS)
        for (entry in raw) {
            if (items.size >= StateResolver.MAX_CUSTOM_ACTIONS) break
            val id = entry.action?.trim().orEmpty()
            val label = entry.name?.toString()?.trim().orEmpty()
            if (id.isEmpty() || label.isEmpty()) continue
            val active = entry.extras?.getBoolean("active", false) ?: false
            items.add(MediaCustomAction(id = id, label = label, active = active))
        }
        return items
    }

    private fun extractArtworkHash(metadata: MediaMetadata?): String? {
        if (metadata == null) return null
        val bitmap = metadata.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: metadata.getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: metadata.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
            ?: return null

        return artworkCache.putBitmap(bitmap)
    }

    private fun isMediaAudioActive(configs: List<AudioPlaybackConfiguration>?): Boolean {
        if (configs.isNullOrEmpty()) return false
        return configs.any { cfg ->
            cfg.audioAttributes.usage in MEDIA_AUDIO_USAGES
        }
    }

    private fun resolveAppLabel(packageName: String): String {
        return appLabelCache.getOrPut(packageName) {
            try {
                val appInfo = context.packageManager.getApplicationInfo(packageName, 0)
                context.packageManager.getApplicationLabel(appInfo).toString().ifBlank { packageName }
            } catch (_: Exception) {
                packageName
            }
        }
    }

    companion object {
        private const val TAG = "Tx5MediaMonitor"
        private val MEDIA_AUDIO_USAGES = setOf(
            AudioAttributes.USAGE_MEDIA,
            AudioAttributes.USAGE_GAME,
            AudioAttributes.USAGE_UNKNOWN
        )
    }
}
