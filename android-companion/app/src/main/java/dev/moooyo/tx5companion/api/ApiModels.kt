package dev.moooyo.tx5companion.api

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

@OptIn(ExperimentalSerializationApi::class)
val CompanionJson: Json = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    explicitNulls = false
}

@Serializable
data class PairStartRequest(
    val clientName: String = "Remote Client"
)

@Serializable
data class PairStartResponse(
    val challengeId: String,
    val expiresInSec: Int
)

@Serializable
data class PairConfirmRequest(
    val challengeId: String,
    val code: String,
    val clientName: String = "Remote Client"
)

@Serializable
data class PairConfirmResponse(
    val token: String,
    val deviceName: String
)

@Serializable
data class ErrorResponse(
    val error: String
)

@Serializable
data class HealthResponse(
    val ok: Boolean,
    val version: String,
    val deviceName: String,
    val apiLevel: Int,
    val notificationListenerEnabled: Boolean,
    val accessibilityEnabled: Boolean
)

@Serializable
data class AppEntry(
    val packageName: String,
    val label: String,
    val iconUrl: String,
    val isPreferred: Boolean
)

@Serializable
data class AppsResponse(
    val apps: List<AppEntry>
)

@Serializable
data class LaunchAppRequest(
    val packageName: String
)

@Serializable
data class OkResponse(
    val ok: Boolean
)

@Serializable
data class SeekRequest(
    val positionMs: Long
)

@Serializable
data class SeekRelativeRequest(
    val deltaMs: Long
)

@Serializable
data class MediaActionRequest(
    val action: String
)

@Serializable
data class PlaybackSpeedRequest(
    val speed: Float
)

@Serializable
data class QueueSkipRequest(
    val queueId: Long
)

@Serializable
data class CustomActionRequest(
    val action: String
)

@Serializable
data class VolumeActionRequest(
    val action: String,
    val volume: Int? = null,
    val showUi: Boolean? = null
)

@Serializable
data class VolumeStatusResponse(
    val ok: Boolean = true,
    val volume: Int,
    val maxVolume: Int,
    val muted: Boolean
)

@Serializable
data class HandledResponse(
    val ok: Boolean,
    val handled: Boolean
)

@Serializable
data class SeekRelativeResponse(
    val ok: Boolean,
    val handled: Boolean,
    val targetPositionMs: Long? = null
)

@Serializable
data class MediaQueueItem(
    val queueId: Long,
    val title: String,
    val subtitle: String? = null
)

@Serializable
data class MediaCustomAction(
    val id: String,
    val label: String,
    val active: Boolean = false
)

@Serializable
data class NowPlayingState(
    val tier: String,
    val packageName: String? = null,
    val appName: String? = null,
    val title: String? = null,
    val subtitle: String? = null,
    val artworkHash: String? = null,
    val isPlaying: Boolean = false,
    val positionMs: Long = 0L,
    val bufferedPositionMs: Long = 0L,
    val durationMs: Long = 0L,
    val isLive: Boolean = false,
    val playbackSpeed: Float = 1.0f,
    val canSeek: Boolean = false,
    val canPause: Boolean = false,
    val canSkipNext: Boolean = false,
    val canSkipPrevious: Boolean = false,
    val canSetPlaybackSpeed: Boolean = false,
    val queue: List<MediaQueueItem> = emptyList(),
    val customActions: List<MediaCustomAction> = emptyList(),
    val timestampMs: Long = 0L
) {
    companion object {
        const val TIER_SESSION = "session"
        const val TIER_AUDIO_FALLBACK = "audio_fallback"
        const val TIER_IDLE = "idle"
    }
}

@Serializable
data class WsNowPlayingEvent(
    val type: String = "now_playing",
    val payload: NowPlayingState
)

@Serializable
data class WsPongEvent(
    val type: String = "pong",
    val timestampMs: Long
)

@Serializable
data class WsVolumeEvent(
    val type: String = "volume",
    val volume: Int,
    val maxVolume: Int,
    val muted: Boolean
)

@Serializable
data class RemotePairingPinResponse(
    val pin: String? = null
)

@Serializable
data class PowerModeRequest(
    val mode: String
)

@Serializable
data class PowerModeStatusResponse(
    val ok: Boolean = true,
    val mode: String,
    val cecAutoDeviceOff: Boolean,
    val cecOneTouchPlay: Boolean,
    val canModify: Boolean
)

@Serializable
data class BluetoothAudioDeviceInfo(
    val address: String,
    val name: String,
    val connected: Boolean = false,
    val active: Boolean = false,
    val batteryLevel: Int? = null
)

@Serializable
data class AudioOutputState(
    val activeRoute: String = ROUTE_HDMI,
    val activeDeviceAddress: String? = null,
    val activeDeviceName: String? = null,
    val activeDeviceBattery: Int? = null,
    val bluetoothEnabled: Boolean = false,
    val permissionGranted: Boolean = false,
    val accessibilityEnabled: Boolean = false,
    val muteOnDisconnect: Boolean = true,
    val preferredDeviceAddress: String? = null,
    val preferredDeviceName: String? = null,
    val autoReconnectEnabled: Boolean = true,
    val autoDisconnectOnSleep: Boolean = true,
    val devices: List<BluetoothAudioDeviceInfo> = emptyList(),
    val lastDisconnectDeviceName: String? = null,
    val lastDisconnectAutoMuted: Boolean = false,
    val lastDisconnectTimestampMs: Long = 0L
) {
    companion object {
        const val ROUTE_HDMI = "hdmi"
        const val ROUTE_BLUETOOTH = "bluetooth"
    }
}

@Serializable
data class AudioOutputActionRequest(
    val action: String,
    val address: String? = null,
    val deviceName: String? = null,
    val muteOnDisconnect: Boolean? = null,
    val autoReconnectEnabled: Boolean? = null,
    val autoDisconnectOnSleep: Boolean? = null
)

@Serializable
data class AudioOutputActionResponse(
    val ok: Boolean = true,
    val handled: Boolean = true,
    val message: String? = null,
    val state: AudioOutputState
)

@Serializable
data class WsAudioOutputEvent(
    val type: String = "audio_output",
    val audioOutput: AudioOutputState
)

@Serializable
data class WsClientCommand(
    val type: String,
    val positionMs: Long? = null,
    val deltaMs: Long? = null,
    val action: String? = null,
    val speed: Float? = null,
    val queueId: Long? = null,
    val packageName: String? = null,
    val volume: Int? = null,
    val showUi: Boolean? = null
)
