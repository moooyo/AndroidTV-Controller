package dev.moooyo.tx5companion

import dev.moooyo.tx5companion.api.CompanionJson
import dev.moooyo.tx5companion.api.MediaCustomAction
import dev.moooyo.tx5companion.api.MediaQueueItem
import dev.moooyo.tx5companion.api.NowPlayingState
import dev.moooyo.tx5companion.api.VolumeActionRequest
import dev.moooyo.tx5companion.api.VolumeStatusResponse
import dev.moooyo.tx5companion.api.WsClientCommand
import dev.moooyo.tx5companion.api.WsNowPlayingEvent
import dev.moooyo.tx5companion.media.PlaybackStatus
import dev.moooyo.tx5companion.media.SessionSnapshot
import dev.moooyo.tx5companion.media.StateResolver
import dev.moooyo.tx5companion.media.TitleExtractor
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StateResolverTest {

    private fun youtubeSession(
        status: PlaybackStatus = PlaybackStatus.PLAYING,
        basePositionMs: Long = 40_000L,
        bufferedPositionMs: Long = 90_000L,
        lastUpdateElapsedMs: Long = 100_000L,
        durationMs: Long = 600_000L,
        speed: Float = 1.0f,
        canSetPlaybackSpeed: Boolean = true,
        queue: List<MediaQueueItem> = listOf(
            MediaQueueItem(queueId = 101L, title = "Up Next 1", subtitle = "Channel A"),
            MediaQueueItem(queueId = 102L, title = "Up Next 2", subtitle = null)
        ),
        customActions: List<MediaCustomAction> = listOf(
            MediaCustomAction(id = "toggle_danmaku", label = "弹幕", active = true)
        ),
        liveCandidateSinceElapsedMs: Long = 0L,
        isLiveConfirmed: Boolean = false
    ) = SessionSnapshot(
        packageName = "com.google.android.youtube.tv",
        appName = "YouTube",
        title = "Demo Video",
        subtitle = "Demo Channel",
        artworkHash = "a1b2c3d4e5f60708",
        playbackState = status,
        basePositionMs = basePositionMs,
        bufferedPositionMs = bufferedPositionMs,
        lastPositionUpdateElapsedMs = lastUpdateElapsedMs,
        durationMs = durationMs,
        playbackSpeed = speed,
        canSeek = true,
        canPause = true,
        canSkipNext = true,
        canSkipPrevious = true,
        canSetPlaybackSpeed = canSetPlaybackSpeed,
        queue = queue,
        customActions = customActions,
        liveCandidateSinceElapsedMs = liveCandidateSinceElapsedMs,
        isLiveConfirmed = isLiveConfirmed
    )

    @Test
    fun activeMediaSessionResolvesToSessionTierWithExtrapolatedPosition() {
        val state = StateResolver.resolve(
            sessions = listOf(youtubeSession(basePositionMs = 40_000L, bufferedPositionMs = 95_000L, lastUpdateElapsedMs = 100_000L)),
            audioPlaybackActive = true,
            foregroundPackage = "com.google.android.youtube.tv",
            foregroundAppName = "YouTube",
            fallbackTitle = null,
            nowWallMs = 1_734_681_234_567L,
            nowElapsedMs = 105_200L
        )

        assertEquals(NowPlayingState.TIER_SESSION, state.tier)
        assertEquals("com.google.android.youtube.tv", state.packageName)
        assertEquals("YouTube", state.appName)
        assertEquals("Demo Video", state.title)
        assertEquals("Demo Channel", state.subtitle)
        assertEquals("a1b2c3d4e5f60708", state.artworkHash)
        assertTrue(state.isPlaying)
        assertEquals(45_200L, state.positionMs)
        assertEquals(95_000L, state.bufferedPositionMs)
        assertEquals(600_000L, state.durationMs)
        assertFalse(state.isLive)
        assertTrue(state.canSeek)
        assertTrue(state.canPause)
        assertTrue(state.canSetPlaybackSpeed)
        assertEquals(2, state.queue.size)
        assertEquals(101L, state.queue[0].queueId)
        assertEquals("Up Next 1", state.queue[0].title)
        assertEquals("Channel A", state.queue[0].subtitle)
        assertEquals(listOf(MediaCustomAction("toggle_danmaku", "弹幕", active = true)), state.customActions)
        assertEquals(1_734_681_234_567L, state.timestampMs)
    }

    @Test
    fun liveSessionSetsIsLiveAfterConfirmationWindowEvenWhenSeekableDvr() {
        val oversizedQueue = (1..18).map { i ->
            MediaQueueItem(queueId = i.toLong(), title = "Episode $i", subtitle = "Show")
        }
        val state = StateResolver.resolve(
            sessions = listOf(
                youtubeSession(
                    durationMs = 0L,
                    bufferedPositionMs = -1L,
                    canSetPlaybackSpeed = false,
                    queue = oversizedQueue,
                    liveCandidateSinceElapsedMs = 98_000L // 2.0s elapsed >= 1.8s confirmation window; canSeek = true (DVR)
                )
            ),
            audioPlaybackActive = true,
            foregroundPackage = "com.google.android.youtube.tv",
            foregroundAppName = "YouTube",
            fallbackTitle = null,
            nowWallMs = 5_000L,
            nowElapsedMs = 100_000L
        )

        assertEquals(NowPlayingState.TIER_SESSION, state.tier)
        assertTrue(state.isLive)
        assertEquals(0L, state.durationMs)
        assertEquals(0L, state.bufferedPositionMs)
        assertFalse(state.canSetPlaybackSpeed)
        assertEquals(12, state.queue.size)
        assertEquals(1L, state.queue.first().queueId)
        assertEquals(12L, state.queue.last().queueId)
    }

    @Test
    fun startupBufferingAndShortZeroDurationPlayingDoNotFlashLive() {
        val buffering = StateResolver.resolve(
            sessions = listOf(
                youtubeSession(
                    status = PlaybackStatus.BUFFERING,
                    durationMs = 0L,
                    liveCandidateSinceElapsedMs = 95_000L
                )
            ),
            audioPlaybackActive = false,
            foregroundPackage = "com.google.android.youtube.tv",
            foregroundAppName = "YouTube",
            fallbackTitle = null,
            nowWallMs = 5_000L,
            nowElapsedMs = 100_000L
        )
        assertEquals(NowPlayingState.TIER_SESSION, buffering.tier)
        assertFalse(buffering.isLive)

        val earlyPlaying = StateResolver.resolve(
            sessions = listOf(
                youtubeSession(
                    status = PlaybackStatus.PLAYING,
                    durationMs = 0L,
                    liveCandidateSinceElapsedMs = 99_200L // only 800ms elapsed (< 1.8s)
                )
            ),
            audioPlaybackActive = true,
            foregroundPackage = "com.google.android.youtube.tv",
            foregroundAppName = "YouTube",
            fallbackTitle = null,
            nowWallMs = 5_500L,
            nowElapsedMs = 100_000L
        )
        assertEquals(NowPlayingState.TIER_SESSION, earlyPlaying.tier)
        assertFalse(earlyPlaying.isLive)

        // Already-confirmed live stream stays LIVE while briefly paused or buffering.
        val pausedConfirmedLive = StateResolver.resolve(
            sessions = listOf(
                youtubeSession(
                    status = PlaybackStatus.PAUSED,
                    durationMs = 0L,
                    isLiveConfirmed = true
                )
            ),
            audioPlaybackActive = false,
            foregroundPackage = "com.google.android.youtube.tv",
            foregroundAppName = "YouTube",
            fallbackTitle = null,
            nowWallMs = 6_000L,
            nowElapsedMs = 105_000L
        )
        assertTrue(pausedConfirmedLive.isLive)

        // Once positive duration arrives, isLive always clears even if previously marked.
        val resolvedVod = StateResolver.resolve(
            sessions = listOf(
                youtubeSession(
                    status = PlaybackStatus.PLAYING,
                    durationMs = 600_000L,
                    isLiveConfirmed = true
                )
            ),
            audioPlaybackActive = true,
            foregroundPackage = "com.google.android.youtube.tv",
            foregroundAppName = "YouTube",
            fallbackTitle = null,
            nowWallMs = 6_500L,
            nowElapsedMs = 106_000L
        )
        assertFalse(resolvedVod.isLive)
    }

    @Test
    fun pausedSessionCollapsesToIdleOnLauncherHome() {
        val state = StateResolver.resolve(
            sessions = listOf(youtubeSession(status = PlaybackStatus.PAUSED)),
            audioPlaybackActive = false,
            foregroundPackage = "app.orchard.tv",
            foregroundAppName = "Orchard Launcher",
            fallbackTitle = null,
            nowWallMs = 2_000L,
            nowElapsedMs = 110_000L
        )

        assertEquals(NowPlayingState.TIER_IDLE, state.tier)
        assertFalse(state.isPlaying)
        assertNull(state.title)
    }

    @Test
    fun backgroundPausedSessionIsSuppressedWhenSwitchedToAnotherApp() {
        val state = StateResolver.resolve(
            sessions = listOf(youtubeSession(status = PlaybackStatus.PAUSED)),
            audioPlaybackActive = false,
            foregroundPackage = "com.edde746.plezy",
            foregroundAppName = "Plezy",
            fallbackTitle = null,
            nowWallMs = 2_100L,
            nowElapsedMs = 111_000L
        )

        assertEquals(NowPlayingState.TIER_IDLE, state.tier)
        assertFalse(state.isPlaying)
        assertNull(state.title)
    }

    @Test
    fun backgroundPlayingSessionIsSuppressedWithoutAudioFallbackWhenSwitchedToAnotherApp() {
        val state = StateResolver.resolve(
            sessions = listOf(youtubeSession(status = PlaybackStatus.PLAYING)),
            audioPlaybackActive = true,
            foregroundPackage = "com.edde746.plezy",
            foregroundAppName = "Plezy",
            fallbackTitle = null,
            nowWallMs = 2_200L,
            nowElapsedMs = 112_000L
        )

        assertEquals(NowPlayingState.TIER_IDLE, state.tier)
        assertFalse(state.isPlaying)
        assertNull(state.title)
    }

    @Test
    fun backgroundPlayingSessionCollapsesToIdleOnLauncherHome() {
        val state = StateResolver.resolve(
            sessions = listOf(youtubeSession(status = PlaybackStatus.PLAYING)),
            audioPlaybackActive = true,
            foregroundPackage = "app.orchard.tv",
            foregroundAppName = "Orchard Launcher",
            fallbackTitle = null,
            nowWallMs = 2_300L,
            nowElapsedMs = 113_000L
        )

        assertEquals(NowPlayingState.TIER_IDLE, state.tier)
        assertFalse(state.isPlaying)
        assertNull(state.title)
    }

    @Test
    fun bvAudioWithoutMediaSessionResolvesToAudioFallback() {
        val state = StateResolver.resolve(
            sessions = emptyList(),
            audioPlaybackActive = true,
            foregroundPackage = TitleExtractor.BV_PACKAGE_NAME,
            foregroundAppName = "BV",
            fallbackTitle = "Bilibili 4K Documentary Episode 1",
            nowWallMs = 3_000L,
            nowElapsedMs = 120_000L
        )

        assertEquals(NowPlayingState.TIER_AUDIO_FALLBACK, state.tier)
        assertEquals(TitleExtractor.BV_PACKAGE_NAME, state.packageName)
        assertEquals("BV", state.appName)
        assertEquals("Bilibili 4K Documentary Episode 1", state.title)
        assertTrue(state.isPlaying)
        assertFalse(state.canSeek)
        assertFalse(state.isLive)
        assertFalse(state.canSetPlaybackSpeed)
        assertEquals(0L, state.bufferedPositionMs)
        assertTrue(state.queue.isEmpty())
    }

    @Test
    fun pureLiveAudioWithoutMediaSessionResolvesToLiveAudioFallback() {
        val state = StateResolver.resolve(
            sessions = emptyList(),
            audioPlaybackActive = true,
            foregroundPackage = TitleExtractor.PURELIVE_PACKAGE_NAME,
            foregroundAppName = "PureLive",
            fallbackTitle = "2026 LPL 春季赛官方直播间",
            nowWallMs = 3_500L,
            nowElapsedMs = 125_000L
        )

        assertEquals(NowPlayingState.TIER_AUDIO_FALLBACK, state.tier)
        assertEquals(TitleExtractor.PURELIVE_PACKAGE_NAME, state.packageName)
        assertEquals("PureLive", state.appName)
        assertEquals("2026 LPL 春季赛官方直播间", state.title)
        assertTrue(state.isPlaying)
        assertTrue(state.isLive)
        assertFalse(state.canSeek)
        assertFalse(state.canSetPlaybackSpeed)
        assertEquals(0L, state.durationMs)
        assertEquals(0L, state.bufferedPositionMs)
        assertTrue(state.queue.isEmpty())
    }

    @Test
    fun audioFallbackSuppressedOnIdleLauncher() {
        val state = StateResolver.resolve(
            sessions = emptyList(),
            audioPlaybackActive = true,
            foregroundPackage = "com.google.android.tvlauncher",
            foregroundAppName = "Android TV Home",
            fallbackTitle = "Some Title",
            nowWallMs = 4_000L,
            nowElapsedMs = 130_000L
        )

        assertEquals(NowPlayingState.TIER_IDLE, state.tier)
        assertFalse(state.isPlaying)
        assertNull(state.title)
        assertFalse(state.isLive)
        assertEquals(0L, state.bufferedPositionMs)
        assertFalse(state.canSetPlaybackSpeed)
        assertTrue(state.queue.isEmpty())
    }

    @Test
    fun nowPlayingAndWsEventJsonSerializationMatchesSpec() {
        val payload = NowPlayingState(
            tier = NowPlayingState.TIER_SESSION,
            packageName = "com.google.android.youtube.tv",
            appName = "YouTube",
            title = "Video Title",
            subtitle = "Channel Name",
            artworkHash = "a1b2c3d4",
            isPlaying = true,
            positionMs = 45_200L,
            bufferedPositionMs = 92_000L,
            durationMs = 600_000L,
            isLive = false,
            playbackSpeed = 1.0f,
            canSeek = true,
            canPause = true,
            canSkipNext = true,
            canSkipPrevious = true,
            canSetPlaybackSpeed = true,
            queue = listOf(
                MediaQueueItem(queueId = 123L, title = "Next Video Title", subtitle = "Channel Name")
            ),
            timestampMs = 1_734_681_234_567L
        )

        val event = WsNowPlayingEvent(payload = payload)
        val encoded = CompanionJson.encodeToString(event)

        assertTrue(encoded.contains("\"type\":\"now_playing\""))
        assertTrue(encoded.contains("\"tier\":\"session\""))
        assertTrue(encoded.contains("\"positionMs\":45200"))
        assertTrue(encoded.contains("\"bufferedPositionMs\":92000"))
        assertTrue(encoded.contains("\"isLive\":false"))
        assertTrue(encoded.contains("\"canSetPlaybackSpeed\":true"))
        assertTrue(encoded.contains("\"queueId\":123"))

        val decoded = CompanionJson.decodeFromString<WsNowPlayingEvent>(encoded)
        assertEquals("now_playing", decoded.type)
        assertEquals(payload, decoded.payload)

        val speedCmd = CompanionJson.decodeFromString<WsClientCommand>("""{"type":"set_speed","speed":1.5}""")
        assertEquals("set_speed", speedCmd.type)
        assertEquals(1.5f, speedCmd.speed)

        val skipCmd = CompanionJson.decodeFromString<WsClientCommand>("""{"type":"skip_queue_item","queueId":123}""")
        assertEquals("skip_queue_item", skipCmd.type)
        assertEquals(123L, skipCmd.queueId)

        val volReq = CompanionJson.decodeFromString<VolumeActionRequest>("""{"action":"mute_toggle"}""")
        assertEquals("mute_toggle", volReq.action)

        val volStatus = VolumeStatusResponse(ok = true, volume = 14, maxVolume = 25, muted = false)
        val encodedVol = CompanionJson.encodeToString(volStatus)
        assertTrue(encodedVol.contains("\"ok\":true"))
        assertTrue(encodedVol.contains("\"volume\":14"))
        assertTrue(encodedVol.contains("\"maxVolume\":25"))
        assertTrue(encodedVol.contains("\"muted\":false"))
        assertEquals(volStatus, CompanionJson.decodeFromString<VolumeStatusResponse>(encodedVol))
    }

    @Test
    fun semanticEquivalenceSuppressesTimestampAndContinuousPlaybackChurn() {
        val base = NowPlayingState(
            tier = NowPlayingState.TIER_SESSION,
            packageName = "com.google.android.youtube.tv",
            appName = "YouTube",
            title = "Demo Video",
            isPlaying = true,
            positionMs = 40_000L,
            bufferedPositionMs = 90_000L,
            durationMs = 600_000L,
            playbackSpeed = 1.0f,
            canSeek = true,
            canPause = true,
            timestampMs = 1_000_000L
        )

        // 2 seconds later at 1.0x speed, normal continuous progress (~42s) + minor buffer jitter -> equivalent
        val continuous = base.copy(
            positionMs = 42_100L,
            bufferedPositionMs = 91_000L,
            timestampMs = 1_002_000L
        )
        assertTrue(StateResolver.isSemanticallyEquivalent(base, continuous))

        // Explicit seek jump (+15s) -> not equivalent
        val seeked = base.copy(
            positionMs = 57_000L,
            timestampMs = 1_002_000L
        )
        assertFalse(StateResolver.isSemanticallyEquivalent(base, seeked))

        // Title change -> not equivalent
        val titleChanged = base.copy(
            title = "Next Video",
            timestampMs = 1_000_100L
        )
        assertFalse(StateResolver.isSemanticallyEquivalent(base, titleChanged))

        // Idle state differing only in timestampMs -> equivalent
        val idleA = NowPlayingState(tier = NowPlayingState.TIER_IDLE, timestampMs = 10_000L)
        val idleB = NowPlayingState(tier = NowPlayingState.TIER_IDLE, timestampMs = 15_000L)
        assertTrue(StateResolver.isSemanticallyEquivalent(idleA, idleB))
    }
}
