package dev.moooyo.tx5companion

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import dev.moooyo.tx5companion.api.NowPlayingState
import dev.moooyo.tx5companion.auth.ActiveChallenge
import dev.moooyo.tx5companion.auth.PairingManager
import dev.moooyo.tx5companion.auth.QrCodeRenderer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

class MainActivity : Activity() {

    private lateinit var serviceBadge: TextView
    private lateinit var endpointText: TextView
    private lateinit var notifBadge: TextView
    private lateinit var accessibilityBadge: TextView
    private lateinit var nowPlayingText: TextView
    private lateinit var pairingHeaderText: TextView
    private lateinit var qrImageView: ImageView
    private lateinit var pairingCodeText: TextView
    private lateinit var pairingExpiryText: TextView

    private var uiScope: CoroutineScope? = null
    private var renderedQrUri: String? = null
    private var renderedQrBitmap: Bitmap? = null
    private var cachedLocalIp: String = "0.0.0.0"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CompanionService.start(this)
        setContentView(buildContentView())
    }

    override fun onStart() {
        super.onStart()
        val app = application as CompanionApp
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        uiScope = scope

        // Ensure a QR pairing challenge is ready immediately when the TV screen opens
        val initialChallenge = app.pairingManager.ensureQrChallenge()
        updatePairingCard(initialChallenge)

        scope.launch {
            app.serviceRunning.collect { running ->
                updateStatusHeader(running)
            }
        }

        scope.launch {
            app.mediaStateMonitor.stateFlow.collect { state ->
                updateNowPlaying(state)
            }
        }

        scope.launch {
            app.pairingManager.activeChallenge.collect { challenge ->
                val active = challenge ?: app.pairingManager.ensureQrChallenge()
                updatePairingCard(active)
            }
        }

        // Refresh network IP and system permission checks off the main thread every 5s
        scope.launch {
            while (isActive) {
                val snapshot = withContext(Dispatchers.IO) {
                    Triple(
                        app.getLocalIpv4Address(),
                        app.isNotificationListenerEnabled(),
                        app.isAccessibilityEnabled()
                    )
                }
                cachedLocalIp = snapshot.first
                updateStatusHeader(app.serviceRunning.value)
                updatePermissionBadges(snapshot.second, snapshot.third)
                updatePairingCard(app.pairingManager.ensureQrChallenge())
                delay(5000L)
            }
        }

        // Lightweight 1s UI-only countdown & challenge rotation tick
        scope.launch {
            while (isActive) {
                app.pairingManager.clearExpiredChallenge()
                val active = app.pairingManager.ensureQrChallenge()
                updatePairingCard(active)
                delay(1000L)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        val app = application as CompanionApp
        app.mediaStateMonitor.refreshSessions()
        uiScope?.launch {
            val snapshot = withContext(Dispatchers.IO) {
                Triple(
                    app.getLocalIpv4Address(),
                    app.isNotificationListenerEnabled(),
                    app.isAccessibilityEnabled()
                )
            }
            cachedLocalIp = snapshot.first
            updateStatusHeader(app.serviceRunning.value)
            updatePermissionBadges(snapshot.second, snapshot.third)
            updatePairingCard(app.pairingManager.ensureQrChallenge())
        }
    }

    override fun onStop() {
        uiScope?.cancel()
        uiScope = null
        releaseQrBitmap()
        super.onStop()
        // CompanionService stays alive in the foreground service; finish the pairing UI when
        // backgrounded so Android releases its 7MB EGL/GL hardware-accelerated surface immediately.
        if (!isChangingConfigurations && !isFinishing) {
            finish()
        }
    }

    override fun onDestroy() {
        releaseQrBitmap()
        super.onDestroy()
    }

    private fun releaseQrBitmap() {
        if (::qrImageView.isInitialized) {
            qrImageView.setImageBitmap(null)
        }
        renderedQrBitmap?.recycle()
        renderedQrBitmap = null
        renderedQrUri = null
    }

    private fun buildContentView(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(Color.parseColor("#0E1116"))
            setPadding(dp(48), dp(36), dp(48), dp(36))
            gravity = Gravity.CENTER_VERTICAL
        }

        // Left column: service status, endpoint, permissions, now playing
        val leftColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                0,
                LinearLayout.LayoutParams.WRAP_CONTENT,
                1f
            ).apply {
                marginEnd = dp(36)
            }
        }

        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val titleView = TextView(this).apply {
            text = "Tx5Companion"
            setTextColor(Color.parseColor("#E6EDF3"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 30f)
            typeface = Typeface.DEFAULT_BOLD
        }
        headerRow.addView(titleView)

        serviceBadge = createBadgeView("Starting...", enabled = false).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                marginStart = dp(16)
            }
        }
        headerRow.addView(serviceBadge)
        leftColumn.addView(headerRow)

        endpointText = TextView(this).apply {
            text = "Listening on --:${CompanionApp.SERVER_PORT}"
            setTextColor(Color.parseColor("#8B949E"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            setPadding(0, dp(8), 0, dp(24))
        }
        leftColumn.addView(endpointText)

        // Permissions card
        val permissionsCard = createCardLayout()
        val permTitle = TextView(this).apply {
            text = "Permissions & Discovery"
            setTextColor(Color.parseColor("#8B949E"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(0, 0, 0, dp(12))
        }
        permissionsCard.addView(permTitle)

        val badgeColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        notifBadge = createBadgeView("Notification Listener: Checking", enabled = false).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }
        accessibilityBadge = createBadgeView("Accessibility: Checking", enabled = false).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(10)
            }
        }
        badgeColumn.addView(notifBadge)
        badgeColumn.addView(accessibilityBadge)
        permissionsCard.addView(badgeColumn)
        leftColumn.addView(permissionsCard)

        // Now Playing card
        val nowPlayingCard = createCardLayout().apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(16)
            }
        }
        val nowPlayingLabel = TextView(this).apply {
            text = "Now Playing"
            setTextColor(Color.parseColor("#8B949E"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(0, 0, 0, dp(8))
        }
        nowPlayingCard.addView(nowPlayingLabel)

        nowPlayingText = TextView(this).apply {
            text = "Idle"
            setTextColor(Color.parseColor("#C9D1D9"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
        }
        nowPlayingCard.addView(nowPlayingText)
        leftColumn.addView(nowPlayingCard)

        root.addView(leftColumn)

        // Right column: QR code card + fallback 6-digit code + expiry countdown
        val rightColumn = createCardLayout().apply {
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(28), dp(24), dp(28), dp(24))
            layoutParams = LinearLayout.LayoutParams(
                dp(320),
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        }

        pairingHeaderText = TextView(this).apply {
            text = "Scan to Pair"
            setTextColor(Color.parseColor("#58A6FF"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
        }
        rightColumn.addView(pairingHeaderText)

        val qrCardContainer = FrameLayout(this).apply {
            setPadding(dp(14), dp(14), dp(14), dp(14))
            background = GradientDrawable().apply {
                setColor(Color.WHITE)
                cornerRadius = dp(16).toFloat()
            }
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                topMargin = dp(16)
            }
        }

        qrImageView = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = "Pairing QR Code"
            layoutParams = FrameLayout.LayoutParams(dp(210), dp(210))
        }
        qrCardContainer.addView(qrImageView)
        rightColumn.addView(qrCardContainer)

        val fallbackLabel = TextView(this).apply {
            text = "Or enter pairing code"
            setTextColor(Color.parseColor("#8B949E"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            setPadding(0, dp(16), 0, dp(4))
        }
        rightColumn.addView(fallbackLabel)

        pairingCodeText = TextView(this).apply {
            text = "------"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 38f)
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            letterSpacing = 0.22f
            gravity = Gravity.CENTER
        }
        rightColumn.addView(pairingCodeText)

        pairingExpiryText = TextView(this).apply {
            text = "Preparing code..."
            setTextColor(Color.parseColor("#8B949E"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            setPadding(0, dp(6), 0, 0)
        }
        rightColumn.addView(pairingExpiryText)

        root.addView(rightColumn)

        return root
    }

    private fun updateStatusHeader(running: Boolean) {
        updateBadge(serviceBadge, if (running) "Running" else "Starting", running)
        val model = Build.MODEL.ifBlank { "TX5" }
        val text = "$cachedLocalIp:${CompanionApp.SERVER_PORT}  |  mDNS: _tx5companion._tcp ($model)"
        if (endpointText.text != text) {
            endpointText.text = text
        }
    }

    private fun updatePermissionBadges(notifEnabled: Boolean, a11yEnabled: Boolean) {
        updateBadge(
            notifBadge,
            "Notification Listener: ${if (notifEnabled) "Enabled" else "Disabled"}",
            notifEnabled
        )
        updateBadge(
            accessibilityBadge,
            "Accessibility: ${if (a11yEnabled) "Enabled" else "Disabled"}",
            a11yEnabled
        )
    }

    private fun updateNowPlaying(state: NowPlayingState) {
        val appLabel = state.appName ?: state.packageName ?: "none"
        val title = state.title?.let { " - $it" } ?: ""
        val playTag = if (state.isPlaying) "playing" else "paused/idle"
        nowPlayingText.text = "[${state.tier}] $appLabel$title ($playTag)"
    }

    private fun updatePairingCard(challenge: ActiveChallenge) {
        val ip = cachedLocalIp
        val model = Build.MODEL.ifBlank { "TX5" }
        val pairingUri = QrCodeRenderer.buildPairingUri(
            host = ip,
            port = CompanionApp.SERVER_PORT,
            name = model,
            challengeId = challenge.challengeId,
            code = challenge.code
        )

        if (pairingUri != renderedQrUri) {
            val newBitmap = runCatching {
                QrCodeRenderer.render(
                    content = pairingUri,
                    sizePx = QrCodeRenderer.DEFAULT_SIZE_PX,
                    quietZone = QrCodeRenderer.DEFAULT_QUIET_ZONE
                )
            }.getOrNull()

            if (newBitmap != null) {
                val previous = renderedQrBitmap
                qrImageView.setImageBitmap(newBitmap)
                renderedQrBitmap = newBitmap
                renderedQrUri = pairingUri
                previous?.recycle()
            }
        }

        pairingHeaderText.text = if (challenge.clientName == PairingManager.QR_CLIENT_NAME) {
            "Scan to Pair"
        } else {
            "Pairing: ${challenge.clientName}"
        }
        pairingCodeText.text = challenge.code

        val remainingSec = ((challenge.expiresAtMs - System.currentTimeMillis() + 999L) / 1000L)
            .coerceAtLeast(0L)
        pairingExpiryText.text = if (remainingSec >= 60L) {
            val mins = remainingSec / 60L
            val secs = remainingSec % 60L
            String.format(Locale.US, "Refreshes in %d:%02d", mins, secs)
        } else {
            "Expires in ${remainingSec}s"
        }
    }

    private fun createCardLayout(): LinearLayout {
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(20), dp(24), dp(20))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#161B22"))
                cornerRadius = dp(12).toFloat()
                setStroke(dp(1), Color.parseColor("#30363D"))
            }
        }
    }

    private fun createBadgeView(label: String, enabled: Boolean): TextView {
        return TextView(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = Typeface.DEFAULT_BOLD
            setPadding(dp(14), dp(6), dp(14), dp(6))
            background = GradientDrawable().apply {
                cornerRadius = dp(20).toFloat()
            }
            updateBadge(this, label, enabled)
        }
    }

    private fun updateBadge(view: TextView, label: String, enabled: Boolean) {
        if (view.text == label && view.tag == enabled) return
        view.tag = enabled
        view.text = label
        val bgColor = if (enabled) "#1B3B2B" else "#3B1F24"
        val fgColor = if (enabled) "#3FB950" else "#F85149"
        view.setTextColor(Color.parseColor(fgColor))
        val bg = view.background as? GradientDrawable ?: GradientDrawable().also {
            it.cornerRadius = dp(20).toFloat()
            view.background = it
        }
        bg.setColor(Color.parseColor(bgColor))
    }

    private fun dp(value: Int): Int {
        return TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()
    }
}
