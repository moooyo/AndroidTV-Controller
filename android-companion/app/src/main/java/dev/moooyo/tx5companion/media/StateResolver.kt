package dev.moooyo.tx5companion.media

import dev.moooyo.tx5companion.api.MediaQueueItem
import dev.moooyo.tx5companion.api.NowPlayingState

data class SessionSnapshot(
    val packageName: String,
    val appName: String?,
    val title: String?,
    val subtitle: String?,
    val artworkHash: String?,
    val playbackState: PlaybackStatus,
    val basePositionMs: Long,
    val bufferedPositionMs: Long = 0L,
    val lastPositionUpdateElapsedMs: Long,
    val durationMs: Long,
    val playbackSpeed: Float,
    val canSeek: Boolean,
    val canPause: Boolean,
    val canSkipNext: Boolean,
    val canSkipPrevious: Boolean,
    val canSetPlaybackSpeed: Boolean = false,
    val queue: List<MediaQueueItem> = emptyList()
)

enum class PlaybackStatus {
    PLAYING,
    PAUSED,
    BUFFERING,
    STOPPED,
    NONE
}

/**
 * Pure state aggregation logic combining MediaSession, AudioPlaybackConfiguration,
 * and AccessibilityService signals into the wire-format NowPlayingState.
 */
object StateResolver {

    const val MAX_QUEUE_ITEMS: Int = 12
    const val POSITION_DRIFT_TOLERANCE_MS: Long = 1_500L
    const val PAUSED_POSITION_TOLERANCE_MS: Long = 500L
    const val BUFFERED_POSITION_TOLERANCE_MS: Long = 2_000L

    /**
     * Determines whether two [NowPlayingState] snapshots represent the same user-visible state,
     * ignoring wall-clock [NowPlayingState.timestampMs] ticks, normal continuous playback progression,
     * and tiny buffer jitter. Prevents redundant WebSocket JSON serialization and broadcasts.
     */
    fun isSemanticallyEquivalent(previous: NowPlayingState, next: NowPlayingState): Boolean {
        if (previous.tier != next.tier ||
            previous.packageName != next.packageName ||
            previous.appName != next.appName ||
            previous.title != next.title ||
            previous.subtitle != next.subtitle ||
            previous.artworkHash != next.artworkHash ||
            previous.isPlaying != next.isPlaying ||
            previous.durationMs != next.durationMs ||
            previous.isLive != next.isLive ||
            kotlin.math.abs(previous.playbackSpeed - next.playbackSpeed) > 0.01f ||
            previous.canSeek != next.canSeek ||
            previous.canPause != next.canPause ||
            previous.canSkipNext != next.canSkipNext ||
            previous.canSkipPrevious != next.canSkipPrevious ||
            previous.canSetPlaybackSpeed != next.canSetPlaybackSpeed ||
            previous.imeFocused != next.imeFocused ||
            previous.imeText != next.imeText ||
            previous.queue != next.queue
        ) {
            return false
        }

        if (kotlin.math.abs(next.bufferedPositionMs - previous.bufferedPositionMs) >= BUFFERED_POSITION_TOLERANCE_MS) {
            return false
        }

        if (next.tier != NowPlayingState.TIER_SESSION || next.isLive) {
            return true
        }

        return if (next.isPlaying) {
            val elapsedWallMs = (next.timestampMs - previous.timestampMs).coerceAtLeast(0L)
            val speed = if (previous.playbackSpeed > 0f) previous.playbackSpeed else 1.0f
            val projectedRaw = previous.positionMs + (elapsedWallMs * speed).toLong()
            val projected = if (next.durationMs > 0L) {
                projectedRaw.coerceIn(0L, next.durationMs)
            } else {
                projectedRaw.coerceAtLeast(0L)
            }
            kotlin.math.abs(next.positionMs - projected) < POSITION_DRIFT_TOLERANCE_MS
        } else {
            kotlin.math.abs(next.positionMs - previous.positionMs) < PAUSED_POSITION_TOLERANCE_MS
        }
    }

    val IDLE_LAUNCHER_PACKAGES: Set<String> = setOf(
        "app.orchard.tv",
        "com.google.android.tvlauncher",
        "com.android.tv.launcher",
        "com.google.android.apps.tv.launcherx",
        "com.android.launcher",
        "com.android.launcher3",
        "com.spocky.projengmenu"
    )

    fun isIdleLauncher(packageName: String?): Boolean {
        return packageName != null && packageName in IDLE_LAUNCHER_PACKAGES
    }

    fun selectPrimarySession(
        sessions: List<SessionSnapshot>,
        foregroundPackage: String?
    ): SessionSnapshot? {
        if (sessions.isEmpty()) return null

        // 1. Prefer actively playing/buffering session (matching foreground first if multiple)
        val activeSessions = sessions.filter {
            it.playbackState == PlaybackStatus.PLAYING || it.playbackState == PlaybackStatus.BUFFERING
        }
        if (activeSessions.isNotEmpty()) {
            return activeSessions.firstOrNull { it.packageName == foregroundPackage }
                ?: activeSessions.first()
        }

        // 2. Otherwise prefer a paused session matching the foreground app
        val pausedSessions = sessions.filter { it.playbackState == PlaybackStatus.PAUSED }
        if (pausedSessions.isNotEmpty()) {
            if (foregroundPackage != null) {
                val fgPaused = pausedSessions.firstOrNull { it.packageName == foregroundPackage }
                if (fgPaused != null) return fgPaused
            }
            if (!isIdleLauncher(foregroundPackage)) {
                return pausedSessions.first()
            }
        }

        return null
    }

    fun extrapolatePositionMs(
        basePositionMs: Long,
        lastUpdateElapsedMs: Long,
        nowElapsedMs: Long,
        playbackSpeed: Float,
        durationMs: Long,
        isPlaying: Boolean
    ): Long {
        val safeBase = basePositionMs.coerceAtLeast(0L)
        val pos = if (isPlaying && lastUpdateElapsedMs > 0L) {
            val elapsedMs = (nowElapsedMs - lastUpdateElapsedMs).coerceAtLeast(0L)
            val speed = if (playbackSpeed > 0f) playbackSpeed else 1.0f
            safeBase + (elapsedMs * speed).toLong()
        } else {
            safeBase
        }
        return if (durationMs > 0L) pos.coerceIn(0L, durationMs) else pos.coerceAtLeast(0L)
    }

    fun resolve(
        sessions: List<SessionSnapshot>,
        audioPlaybackActive: Boolean,
        foregroundPackage: String?,
        foregroundAppName: String?,
        fallbackTitle: String?,
        imeFocused: Boolean,
        imeText: String? = null,
        nowWallMs: Long,
        nowElapsedMs: Long,
        selfPackageName: String = "dev.moooyo.tx5companion"
    ): NowPlayingState {
        val primarySession = selectPrimarySession(sessions, foregroundPackage)
        if (primarySession != null) {
            val isPlaying = primarySession.playbackState == PlaybackStatus.PLAYING ||
                primarySession.playbackState == PlaybackStatus.BUFFERING
            val speed = if (primarySession.playbackSpeed > 0f) primarySession.playbackSpeed else 1.0f
            val durationMs = primarySession.durationMs.coerceAtLeast(0L)
            val isLive = primarySession.durationMs <= 0L
            val positionMs = extrapolatePositionMs(
                basePositionMs = primarySession.basePositionMs,
                lastUpdateElapsedMs = primarySession.lastPositionUpdateElapsedMs,
                nowElapsedMs = nowElapsedMs,
                playbackSpeed = speed,
                durationMs = primarySession.durationMs,
                isPlaying = primarySession.playbackState == PlaybackStatus.PLAYING
            )
            val rawBuffered = primarySession.bufferedPositionMs.coerceAtLeast(0L)
            val bufferedPositionMs = if (durationMs > 0L) rawBuffered.coerceAtMost(durationMs) else rawBuffered
            return NowPlayingState(
                tier = NowPlayingState.TIER_SESSION,
                packageName = primarySession.packageName,
                appName = primarySession.appName,
                title = primarySession.title,
                subtitle = primarySession.subtitle,
                artworkHash = primarySession.artworkHash,
                isPlaying = isPlaying,
                positionMs = positionMs,
                bufferedPositionMs = bufferedPositionMs,
                durationMs = durationMs,
                isLive = isLive,
                playbackSpeed = speed,
                canSeek = primarySession.canSeek,
                canPause = primarySession.canPause,
                canSkipNext = primarySession.canSkipNext,
                canSkipPrevious = primarySession.canSkipPrevious,
                canSetPlaybackSpeed = primarySession.canSetPlaybackSpeed,
                queue = primarySession.queue.take(MAX_QUEUE_ITEMS),
                imeFocused = imeFocused,
                imeText = if (imeFocused) imeText else null,
                timestampMs = nowWallMs
            )
        }

        val isForegroundIdle = isIdleLauncher(foregroundPackage) || foregroundPackage == selfPackageName
        if (audioPlaybackActive && !isForegroundIdle) {
            val resolvedTitle = if (TitleExtractor.supportsFallbackTitle(foregroundPackage)) {
                fallbackTitle
            } else {
                null
            }
            val isLiveFallback = foregroundPackage == TitleExtractor.PURELIVE_PACKAGE_NAME
            return NowPlayingState(
                tier = NowPlayingState.TIER_AUDIO_FALLBACK,
                packageName = foregroundPackage,
                appName = foregroundAppName,
                title = resolvedTitle,
                subtitle = null,
                artworkHash = null,
                isPlaying = true,
                positionMs = 0L,
                durationMs = 0L,
                isLive = isLiveFallback,
                playbackSpeed = 1.0f,
                canSeek = false,
                canPause = false,
                canSkipNext = false,
                canSkipPrevious = false,
                imeFocused = imeFocused,
                imeText = if (imeFocused) imeText else null,
                timestampMs = nowWallMs
            )
        }

        return NowPlayingState(
            tier = NowPlayingState.TIER_IDLE,
            packageName = foregroundPackage,
            appName = foregroundAppName,
            title = null,
            subtitle = null,
            artworkHash = null,
            isPlaying = false,
            positionMs = 0L,
            durationMs = 0L,
            playbackSpeed = 1.0f,
            canSeek = false,
            canPause = false,
            canSkipNext = false,
            canSkipPrevious = false,
            imeFocused = imeFocused,
            timestampMs = nowWallMs
        )
    }
}
