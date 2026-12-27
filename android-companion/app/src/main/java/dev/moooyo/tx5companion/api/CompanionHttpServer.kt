package dev.moooyo.tx5companion.api

import android.util.Log
import dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService
import dev.moooyo.tx5companion.apps.AppDockManager
import dev.moooyo.tx5companion.auth.PairingManager
import dev.moooyo.tx5companion.media.MediaStateMonitor
import dev.moooyo.tx5companion.system.BluetoothAudioManager
import dev.moooyo.tx5companion.system.CecPowerManager
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.serialization.kotlinx.json.json
import io.ktor.server.application.ApplicationCall
import io.ktor.server.application.install
import io.ktor.server.cio.CIO
import io.ktor.server.cio.CIOApplicationEngine
import io.ktor.server.engine.EmbeddedServer
import io.ktor.server.engine.embeddedServer
import io.ktor.server.plugins.contentnegotiation.ContentNegotiation
import io.ktor.server.request.receiveText
import io.ktor.server.response.header
import io.ktor.server.response.respond
import io.ktor.server.response.respondBytes
import io.ktor.server.routing.get
import io.ktor.server.routing.post
import io.ktor.server.routing.routing
import io.ktor.server.websocket.WebSockets
import io.ktor.server.websocket.webSocket
import io.ktor.websocket.CloseReason
import io.ktor.websocket.Frame
import io.ktor.websocket.close
import io.ktor.websocket.readText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.decodeFromString

class CompanionHttpServer(
    private val port: Int,
    private val pairingManager: PairingManager,
    private val mediaStateMonitor: MediaStateMonitor,
    private val appDockManager: AppDockManager,
    private val cecPowerManager: CecPowerManager,
    private val bluetoothAudioManager: BluetoothAudioManager,
    private val healthProvider: () -> HealthResponse
) {
    private var server: EmbeddedServer<CIOApplicationEngine, CIOApplicationEngine.Configuration>? = null

    fun start() {
        if (server != null) return

        val engine = embeddedServer(CIO, port = port, host = "0.0.0.0") {
            install(ContentNegotiation) {
                json(CompanionJson)
            }
            install(WebSockets) {
                pingPeriodMillis = 15_000L
                timeoutMillis = 30_000L
                maxFrameSize = Long.MAX_VALUE
                masking = false
            }

            routing {
                // Public endpoints
                get("/api/health") {
                    val health = withContext(Dispatchers.IO) { healthProvider() }
                    call.respond(health)
                }

                post("/api/pair/start") {
                    val rawBody = runCatching { call.receiveText() }.getOrDefault("")
                    val req = if (rawBody.isNotBlank()) {
                        runCatching {
                            CompanionJson.decodeFromString<PairStartRequest>(rawBody)
                        }.getOrDefault(PairStartRequest())
                    } else {
                        PairStartRequest()
                    }
                    val result = pairingManager.startPairing(req.clientName)
                    call.respond(
                        PairStartResponse(
                            challengeId = result.challengeId,
                            expiresInSec = result.expiresInSec
                        )
                    )
                }

                post("/api/pair/confirm") {
                    val req = runCatching {
                        CompanionJson.decodeFromString<PairConfirmRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }

                    val token = pairingManager.confirmPairing(req.challengeId, req.code)
                    if (token == null) {
                        call.respond(
                            HttpStatusCode.Unauthorized,
                            ErrorResponse("invalid_or_expired_code")
                        )
                        return@post
                    }

                    call.respond(
                        PairConfirmResponse(
                            token = token,
                            deviceName = pairingManager.deviceName
                        )
                    )
                }

                // Authenticated HTTP endpoints
                get("/api/state") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    val snapshot = withContext(Dispatchers.IO) { mediaStateMonitor.currentStateSnapshot() }
                    call.respond(snapshot)
                }

                get("/api/media/artwork") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    val hash = call.request.queryParameters["hash"]
                    val jpeg = mediaStateMonitor.artworkCache.get(hash)
                    if (jpeg == null) {
                        call.respond(HttpStatusCode.NotFound, ErrorResponse("artwork_not_found"))
                        return@get
                    }
                    call.response.header(HttpHeaders.CacheControl, "public, max-age=86400")
                    call.respondBytes(jpeg, ContentType.Image.JPEG)
                }

                get("/api/apps") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    val apps = withContext(Dispatchers.IO) { appDockManager.listApps() }
                    call.respond(AppsResponse(apps = apps))
                }

                get("/api/apps/{packageName}/icon") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    val packageName = call.parameters["packageName"]
                    if (packageName.isNullOrBlank()) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("missing_package_name"))
                        return@get
                    }
                    val png = withContext(Dispatchers.IO) { appDockManager.getIconPng(packageName) }
                    if (png == null) {
                        call.respond(HttpStatusCode.NotFound, ErrorResponse("icon_not_found"))
                        return@get
                    }
                    call.response.header(HttpHeaders.CacheControl, "public, max-age=86400")
                    call.respondBytes(png, ContentType.Image.PNG)
                }

                post("/api/apps/launch") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<LaunchAppRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null || req.packageName.isBlank()) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val launched = appDockManager.launchApp(req.packageName)
                    if (!launched) {
                        call.respond(HttpStatusCode.NotFound, ErrorResponse("app_not_found"))
                        return@post
                    }
                    call.respond(OkResponse(ok = true))
                }

                post("/api/media/seek") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<SeekRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val handled = mediaStateMonitor.seekTo(req.positionMs)
                    call.respond(HandledResponse(ok = true, handled = handled))
                }

                post("/api/media/seek-relative") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<SeekRelativeRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val result = mediaStateMonitor.seekRelative(req.deltaMs)
                    call.respond(
                        SeekRelativeResponse(
                            ok = true,
                            handled = result.handled,
                            targetPositionMs = result.targetPositionMs
                        )
                    )
                }

                post("/api/media/action") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<MediaActionRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val handled = mediaStateMonitor.dispatchAction(req.action)
                    call.respond(HandledResponse(ok = true, handled = handled))
                }

                post("/api/media/speed") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<PlaybackSpeedRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null || !req.speed.isFinite() || req.speed <= 0f) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val handled = mediaStateMonitor.setPlaybackSpeed(req.speed)
                    call.respond(HandledResponse(ok = true, handled = handled))
                }

                post("/api/media/queue-skip") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<QueueSkipRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val handled = mediaStateMonitor.skipToQueueItem(req.queueId)
                    call.respond(HandledResponse(ok = true, handled = handled))
                }

                post("/api/media/custom-action") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<CustomActionRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null || req.action.isBlank()) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val handled = mediaStateMonitor.sendCustomAction(req.action)
                    call.respond(HandledResponse(ok = true, handled = handled))
                }

                get("/api/system/volume") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    call.respond(mediaStateMonitor.getVolumeStatus())
                }

                post("/api/system/volume") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<VolumeActionRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val status = if (req.action == "set" && req.volume != null) {
                        mediaStateMonitor.setVolume(req.volume, showUi = req.showUi ?: true)
                    } else {
                        mediaStateMonitor.adjustVolume(req.action)
                    }
                    if (status == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_volume_action"))
                        return@post
                    }
                    call.respond(status)
                }

                get("/api/system/remote-pin") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    val pin = withContext(Dispatchers.IO) { Tx5AccessibilityService.readRemotePairingPin() }
                    call.respond(RemotePairingPinResponse(pin = pin))
                }

                get("/api/system/power-mode") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    call.respond(cecPowerManager.getStatus())
                }

                post("/api/system/power-mode") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<PowerModeRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val status = cecPowerManager.setMode(req.mode)
                    if (status == null) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_power_mode"))
                        return@post
                    }
                    call.respond(status)
                }

                get("/api/system/audio-output") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@get
                    val snapshot = withContext(Dispatchers.IO) { bluetoothAudioManager.currentStateSnapshot() }
                    call.respond(snapshot)
                }

                post("/api/system/audio-output") {
                    if (!call.requireBearerAuth(pairingManager, allowQueryParam = false)) return@post
                    val req = runCatching {
                        CompanionJson.decodeFromString<AudioOutputActionRequest>(call.receiveText())
                    }.getOrNull()
                    if (req == null || req.action.isBlank()) {
                        call.respond(HttpStatusCode.BadRequest, ErrorResponse("invalid_request"))
                        return@post
                    }
                    val resp = bluetoothAudioManager.handleAction(
                        action = req.action,
                        address = req.address,
                        deviceName = req.deviceName,
                        muteOnDisconnectFlag = req.muteOnDisconnect,
                        autoReconnectFlag = req.autoReconnectEnabled,
                        autoDisconnectOnSleepFlag = req.autoDisconnectOnSleep
                    )
                    call.respond(resp)
                }

                // Authenticated WebSocket endpoint
                webSocket("/ws") {
                    val token = call.extractBearerToken(allowQueryParam = true)
                    if (!pairingManager.isValidToken(token)) {
                        close(CloseReason(CloseReason.Codes.VIOLATED_POLICY, "unauthorized"))
                        return@webSocket
                    }

                    // Send initial snapshots immediately upon connection
                    val initialSnapshot = withContext(Dispatchers.IO) { mediaStateMonitor.currentStateSnapshot() }
                    val initialEvent = WsNowPlayingEvent(payload = initialSnapshot)
                    send(Frame.Text(CompanionJson.encodeToString(WsNowPlayingEvent.serializer(), initialEvent)))

                    val initialAudio = withContext(Dispatchers.IO) { bluetoothAudioManager.currentStateSnapshot() }
                    val initialAudioEvent = WsAudioOutputEvent(audioOutput = initialAudio)
                    send(Frame.Text(CompanionJson.encodeToString(WsAudioOutputEvent.serializer(), initialAudioEvent)))

                    val pushJob = launch {
                        mediaStateMonitor.stateFlow
                            .drop(1)
                            .collect { state ->
                                val event = WsNowPlayingEvent(payload = state)
                                val text = CompanionJson.encodeToString(WsNowPlayingEvent.serializer(), event)
                                send(Frame.Text(text))
                            }
                    }

                    val audioPushJob = launch {
                        bluetoothAudioManager.stateFlow
                            .drop(1)
                            .collect { audioState ->
                                val event = WsAudioOutputEvent(audioOutput = audioState)
                                val text = CompanionJson.encodeToString(WsAudioOutputEvent.serializer(), event)
                                send(Frame.Text(text))
                            }
                    }

                    try {
                        for (frame in incoming) {
                            if (frame is Frame.Text) {
                                handleWsCommand(frame.readText()) { pongText ->
                                    send(Frame.Text(pongText))
                                }
                            }
                        }
                    } catch (e: Exception) {
                        Log.d(TAG, "WebSocket session closed: ${e.message}")
                    } finally {
                        pushJob.cancel()
                        audioPushJob.cancel()
                    }
                }
            }
        }

        engine.start(wait = false)
        server = engine
        Log.i(TAG, "Companion HTTP/WS server started on 0.0.0.0:$port")
    }

    fun stop() {
        val engine = server ?: return
        server = null
        try {
            engine.stop(gracePeriodMillis = 500L, timeoutMillis = 1500L)
        } catch (e: Exception) {
            Log.w(TAG, "Error stopping Ktor server", e)
        }
    }

    private suspend fun handleWsCommand(rawText: String, sendReply: suspend (String) -> Unit) {
        val cmd = runCatching {
            CompanionJson.decodeFromString<WsClientCommand>(rawText)
        }.getOrNull() ?: return

        when (cmd.type) {
            "seek" -> cmd.positionMs?.let { withContext(Dispatchers.IO) { mediaStateMonitor.seekTo(it) } }
            "seek_relative" -> cmd.deltaMs?.let { withContext(Dispatchers.IO) { mediaStateMonitor.seekRelative(it) } }
            "media_action" -> cmd.action?.let { withContext(Dispatchers.IO) { mediaStateMonitor.dispatchAction(it) } }
            "set_speed" -> cmd.speed?.let { withContext(Dispatchers.IO) { mediaStateMonitor.setPlaybackSpeed(it) } }
            "skip_queue_item" -> cmd.queueId?.let { withContext(Dispatchers.IO) { mediaStateMonitor.skipToQueueItem(it) } }
            "custom_action" -> cmd.action?.let { withContext(Dispatchers.IO) { mediaStateMonitor.sendCustomAction(it) } }
            "launch_app" -> cmd.packageName?.let { withContext(Dispatchers.IO) { appDockManager.launchApp(it) } }
            "set_volume" -> cmd.volume?.let { target ->
                val status = withContext(Dispatchers.IO) {
                    mediaStateMonitor.setVolume(target, showUi = cmd.showUi ?: true)
                }
                val event = WsVolumeEvent(
                    volume = status.volume,
                    maxVolume = status.maxVolume,
                    muted = status.muted
                )
                sendReply(CompanionJson.encodeToString(WsVolumeEvent.serializer(), event))
            }
            "ping" -> {
                val pong = WsPongEvent(timestampMs = System.currentTimeMillis())
                sendReply(CompanionJson.encodeToString(WsPongEvent.serializer(), pong))
            }
        }
    }

    companion object {
        private const val TAG = "Tx5HttpServer"
    }
}

private fun ApplicationCall.extractBearerToken(allowQueryParam: Boolean): String? {
    val authHeader = request.headers[HttpHeaders.Authorization]
    if (authHeader != null && authHeader.startsWith("Bearer ", ignoreCase = true)) {
        val token = authHeader.substring(7).trim()
        if (token.isNotEmpty()) return token
    }
    if (allowQueryParam) {
        val queryToken = request.queryParameters["token"]?.trim()
        if (!queryToken.isNullOrEmpty()) return queryToken
    }
    return null
}

private suspend fun ApplicationCall.requireBearerAuth(
    pairingManager: PairingManager,
    allowQueryParam: Boolean
): Boolean {
    val token = extractBearerToken(allowQueryParam)
    if (!pairingManager.isValidToken(token)) {
        respond(HttpStatusCode.Unauthorized, ErrorResponse("unauthorized"))
        return false
    }
    return true
}
