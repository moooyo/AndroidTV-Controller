# Tx5Companion Local API Specification (v1)

## Discovery
- **mDNS Service Type:** `_tx5companion._tcp.`
- **Default Port:** `8766`
- **TXT Records:**
  - `version=1`
  - `device=<Build.MODEL>` (e.g. `TX5`)
  - `auth=bearer`

## Authentication
All endpoints except `/api/health`, `/api/pair/start`, and `/api/pair/confirm` require:
- HTTP header: `Authorization: Bearer <token>`
- WebSocket: `Authorization: Bearer <token>` header or `?token=<token>` query parameter

### Pairing Flow
1. `POST /api/pair/start`
   - Body (optional): `{ "clientName": "Orchard Remote" }`
   - Action: Generates a 6-digit numeric code valid for 60 seconds and displays it on the TV screen via an overlay/toast (and refreshes the QR code when `MainActivity` is visible).
   - Response `200`:
     ```json
     {
       "challengeId": "uuid",
       "expiresInSec": 60
     }
     ```
2. QR Code Pairing (on TV `MainActivity`):
   - While `MainActivity` is open, `Tx5Companion` automatically keeps an active 5-minute pairing challenge ready (without showing a Toast) and renders a QR code encoding:
     ```text
     orchardremote://pair?host=<ip>&port=8766&name=<model>&challengeId=<id>&code=<code>
     ```
   - Scanning the QR code lets the remote skip `POST /api/pair/start` and directly call `POST /api/pair/confirm` with `challengeId` and `code`.
3. `POST /api/pair/confirm`
   - Body: `{ "challengeId": "uuid", "code": "123456", "clientName": "Orchard Remote" }`
   - Response `200`:
     ```json
     {
       "token": "hex-secret-token",
       "deviceName": "TX5"
     }
     ```
   - Response `401`: `{ "error": "invalid_or_expired_code" }`

## HTTP Endpoints

### `GET /api/health` (Public)
```json
{
  "ok": true,
  "version": "1.0.0",
  "deviceName": "TX5",
  "apiLevel": 34,
  "notificationListenerEnabled": true,
  "accessibilityEnabled": true
}
```

### `GET /api/state` (Auth)
Returns the current `NowPlayingState` snapshot (same schema as WebSocket `now_playing` payload).

### `GET /api/media/artwork` (Auth)
Query: `?hash=<sha>` (cache-busting key). Returns `image/jpeg` or `404` when no artwork is available.

### `GET /api/apps` (Auth)
Returns installed Leanback launcher apps sorted with pinned media apps first (excluding TV launcher packages such as `app.orchard.tv`, `com.google.android.tvlauncher`, `com.android.tv.launcher`, and `com.google.android.apps.tv.launcherx`):
```json
{
  "apps": [
    {
      "packageName": "com.google.android.youtube.tv",
      "label": "YouTube",
      "iconUrl": "/api/apps/com.google.android.youtube.tv/icon",
      "isPreferred": true
    }
  ]
}
```

### `GET /api/apps/{packageName}/icon` (Auth)
Returns a 1:1 square `image/png` (`256x256`) app icon (prioritizing the square application icon over TV banners, centered with aspect ratio preserved).

### `POST /api/apps/launch` (Auth)
Body: `{ "packageName": "com.google.android.youtube.tv" }`
Response: `{ "ok": true }`

### `POST /api/media/seek` (Auth)
Body: `{ "positionMs": 120000 }`
Response: `{ "ok": true, "handled": true }`

### `POST /api/media/seek-relative` (Auth)
Body: `{ "deltaMs": -10000 }`
Response: `{ "ok": true, "handled": true, "targetPositionMs": 110000 }` (or `"handled": false` when no seekable `MediaSession` exists, signaling the iOS client to fall back to Remote v2 key injection).

### `POST /api/media/action` (Auth)
Body: `{ "action": "play" | "pause" | "toggle" | "next" | "previous" | "fastForward" | "rewind" | "stop" }`
Response: `{ "ok": true, "handled": true }`

### `POST /api/media/speed` (Auth)
Body: `{ "speed": 1.5 }`
Response: `{ "ok": true, "handled": true }` (or `"handled": false` when no active `MediaSession` supports `ACTION_SET_PLAYBACK_SPEED`).

### `POST /api/media/queue-skip` (Auth)
Body: `{ "queueId": 123 }`
Response: `{ "ok": true, "handled": true }` (or `"handled": false` when no active `MediaSession` can skip to that queue item).

### `GET /api/system/volume` (Auth)
Returns the current Android TV `STREAM_MUSIC` volume snapshot:
```json
{
  "ok": true,
  "volume": 14,
  "maxVolume": 25,
  "muted": false
}
```

### `POST /api/system/volume` (Auth)
Body: `{ "action": "up" | "down" | "mute_toggle" }`
Action: Adjusts Android TV `AudioManager.STREAM_MUSIC` via `ADJUST_RAISE`, `ADJUST_LOWER`, or `ADJUST_TOGGLE_MUTE`.
Response `200`:
```json
{
  "ok": true,
  "volume": 14,
  "maxVolume": 25,
  "muted": false
}
```
Response `400`: `{ "error": "invalid_request" }` or `{ "error": "invalid_volume_action" }`.

### `POST /api/system/text` (Auth)
Body: `{ "text": "interstellar", "submitEnter": false }` (`submitEnter` is optional, default `false`).
Action: Accessibility text-injection fallback that locates the focused editable `AccessibilityNodeInfo` (across the active window and interactive application windows) and injects text via `ACTION_SET_TEXT` (optionally triggering `ACTION_IME_ENTER` on API 30+ when `submitEnter` is `true`).
Response `200`:
```json
{
  "ok": true,
  "handled": true
}
```
Response `400`: `{ "error": "invalid_request" }`.

### `GET /api/system/power-mode` (Auth)
Returns the current HDMI-CEC standby mode on the box:
```json
{
  "ok": true,
  "mode": "tv_cec",
  "cecAutoDeviceOff": true,
  "cecOneTouchPlay": true,
  "canModify": true
}
```

### `POST /api/system/power-mode` (Auth)
Body: `{ "mode": "tv_cec" | "box_only" }`
Action: Configures whether sleeping the box also sends HDMI-CEC `<Standby>` to put the connected TV on standby (`tv_cec` enables `hdmi_control_auto_device_off_enabled=1` and `hdmi_control_one_touch_play_enabled=1`; `box_only` sets `hdmi_control_auto_device_off_enabled=0`). Requires `WRITE_SECURE_SETTINGS` granted once via ADB (`adb shell pm grant dev.moooyo.tx5companion android.permission.WRITE_SECURE_SETTINGS`).
Response `200`: Same payload as `GET /api/system/power-mode`.
Response `400`: `{ "error": "invalid_request" }` or `{ "error": "invalid_power_mode" }`.

## WebSocket Endpoint (`GET /ws`)

### Server -> Client Events
```json
{
  "type": "now_playing",
  "payload": {
    "tier": "session",
    "packageName": "com.google.android.youtube.tv",
    "appName": "YouTube",
    "title": "Video Title",
    "subtitle": "Channel Name",
    "artworkHash": "a1b2c3d4",
    "isPlaying": true,
    "positionMs": 45200,
    "bufferedPositionMs": 92000,
    "durationMs": 600000,
    "isLive": false,
    "playbackSpeed": 1.0,
    "canSeek": true,
    "canPause": true,
    "canSkipNext": true,
    "canSkipPrevious": true,
    "canSetPlaybackSpeed": true,
    "queue": [
      {
        "queueId": 123,
        "title": "Next Video Title",
        "subtitle": "Channel Name"
      }
    ],
    "imeFocused": false,
    "timestampMs": 1734681234567
  }
}
```
- `tier`:
  - `"session"`: Active Android `MediaSession` (YouTube TV, Plezy, etc.). Supports real progress bar and `seekTo` when `canSeek && durationMs > 0`.
  - `"audio_fallback"`: No `MediaSession`, but active `AudioPlaybackConfiguration` (`AudioTrack` / `OpenSL ES` started) in a foreground media app (e.g. BV `dev.aaa1115910.bv2`, PureLive `com.mystyle.purelive.tv`). Title is best-effort populated by `Tx5AccessibilityService`. PureLive resolves with `isLive: true` and `canSeek: false`.
  - `"idle"`: No active playback (e.g. Launcher `app.orchard.tv`). iOS collapses Now Playing and expands touchpad + App Dock.
- Additional `NowPlayingState` fields:
  - `bufferedPositionMs` (`Long`, default `0`): Buffered media position in milliseconds reported by `PlaybackState.bufferedPosition`.
  - `isLive` (`Boolean`, default `false`): `true` when an active `"session"` has `durationMs <= 0`, or when `"audio_fallback"` is resolved for PureLive (`com.mystyle.purelive.tv`).
  - `canSetPlaybackSpeed` (`Boolean`, default `false`): Checks `PlaybackState.ACTION_SET_PLAYBACK_SPEED` on API 29+.
  - `queue` (`List<MediaQueueItem>`, default `[]`): Up to 12 upcoming items from `MediaController.queue`, each `{ "queueId": Long, "title": String, "subtitle": String? }`.
  - `imeFocused` (`Boolean`, default `false`): `true` whenever either an editable node holds input focus or an `AccessibilityWindowInfo.TYPE_INPUT_METHOD` virtual keyboard window is visible.

### Client -> Server Commands
```json
{ "type": "seek", "positionMs": 120000 }
{ "type": "seek_relative", "deltaMs": -10000 }
{ "type": "media_action", "action": "toggle" }
{ "type": "set_speed", "speed": 1.5 }
{ "type": "skip_queue_item", "queueId": 123 }
{ "type": "launch_app", "packageName": "com.edde746.plezy" }
{ "type": "ping" }
```
Server replies to `ping` with `{ "type": "pong", "timestampMs": 1734681234567 }`.
