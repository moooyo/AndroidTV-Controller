package dev.moooyo.tx5companion.accessibility

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import dev.moooyo.tx5companion.CompanionApp
import dev.moooyo.tx5companion.CompanionService
import dev.moooyo.tx5companion.media.TitleExtractor
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicReference

object AccessibilitySignals {
    private val _currentForegroundPackage = MutableStateFlow<String?>(null)
    val currentForegroundPackage: StateFlow<String?> = _currentForegroundPackage.asStateFlow()

    private val _fallbackTitle = MutableStateFlow<String?>(null)
    val fallbackTitle: StateFlow<String?> = _fallbackTitle.asStateFlow()

    internal fun updateForegroundPackage(packageName: String?) {
        _currentForegroundPackage.value = packageName
    }

    internal fun updateFallbackTitle(title: String?) {
        _fallbackTitle.value = title
    }

    internal fun resetTransient() {
        _fallbackTitle.value = null
    }
}

class Tx5AccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var lastTitleExtractElapsedMs: Long = 0L
    private var pendingTitleExtractRunnable: Runnable? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        activeInstance.set(WeakReference(this))
        Log.i(TAG, "Tx5AccessibilityService connected")
        if ((application as? CompanionApp)?.serviceRunning?.value != true) {
            runCatching {
                CompanionService.start(applicationContext)
            }.onFailure { e ->
                Log.w(TAG, "Failed to auto-start CompanionService", e)
            }
        }
        refreshForegroundWindowIfNeeded(force = true)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return

        try {
            if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
                handleWindowStateChanged(event)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Ignored accessibility event error", e)
        }
    }

    override fun onInterrupt() {
        cancelPendingTitleExtract()
        AccessibilitySignals.resetTransient()
    }

    override fun onUnbind(intent: Intent?): Boolean {
        cancelPendingTitleExtract()
        clearActiveInstanceIfMatches(this)
        AccessibilitySignals.resetTransient()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        cancelPendingTitleExtract()
        clearActiveInstanceIfMatches(this)
        AccessibilitySignals.resetTransient()
        super.onDestroy()
    }

    private fun handleWindowStateChanged(event: AccessibilityEvent) {
        val pkg = event.packageName?.toString()?.takeIf { it.isNotBlank() } ?: return
        val className = event.className?.toString().orEmpty()

        // Ignore transient system overlays (volume HUD, toasts) and soft keyboard windows so foreground app stays accurate.
        if (isIgnoredOverlayWindow(pkg, className)) {
            return
        }

        val previousPkg = AccessibilitySignals.currentForegroundPackage.value
        if (pkg != previousPkg) {
            cancelPendingTitleExtract()
            AccessibilitySignals.updateForegroundPackage(pkg)
            AccessibilitySignals.updateFallbackTitle(null)
            lastTitleExtractElapsedMs = 0L
        }

        if (TitleExtractor.supportsFallbackTitle(pkg)) {
            maybeExtractFallbackTitle(pkg)
            scheduleDelayedFallbackTitleExtract(pkg, delayMs = 650L, retryIfEmpty = true)
        }
    }

    private fun scheduleDelayedFallbackTitleExtract(pkg: String, delayMs: Long, retryIfEmpty: Boolean) {
        cancelPendingTitleExtract()
        val runnable = Runnable {
            pendingTitleExtractRunnable = null
            if (AccessibilitySignals.currentForegroundPackage.value != pkg) return@Runnable
            maybeExtractFallbackTitle(pkg)
            if (retryIfEmpty && AccessibilitySignals.fallbackTitle.value == null) {
                scheduleDelayedFallbackTitleExtract(pkg, delayMs = 1500L, retryIfEmpty = false)
            }
        }
        pendingTitleExtractRunnable = runnable
        mainHandler.postDelayed(runnable, delayMs)
    }

    private fun cancelPendingTitleExtract() {
        pendingTitleExtractRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingTitleExtractRunnable = null
    }

    private fun refreshForegroundWindowIfNeeded(force: Boolean) {
        if (!force && AccessibilitySignals.currentForegroundPackage.value != null) return
        val detectedPkg = detectCurrentForegroundPackage() ?: return
        val previous = AccessibilitySignals.currentForegroundPackage.value
        if (detectedPkg != previous) {
            AccessibilitySignals.updateForegroundPackage(detectedPkg)
            lastTitleExtractElapsedMs = 0L
            if (!TitleExtractor.supportsFallbackTitle(detectedPkg)) {
                AccessibilitySignals.updateFallbackTitle(null)
            }
        }
        if (TitleExtractor.supportsFallbackTitle(detectedPkg)) {
            maybeExtractFallbackTitle(detectedPkg)
        }
    }

    private fun detectCurrentForegroundPackage(): String? {
        try {
            val activePkg = rootInActiveWindow?.packageName?.toString()?.takeIf { it.isNotBlank() }
            if (activePkg != null && !isIgnoredOverlayWindow(activePkg, "")) {
                return activePkg
            }
        } catch (_: Exception) {
        }
        try {
            for (window in windows) {
                if (window.type != AccessibilityWindowInfo.TYPE_APPLICATION) continue
                val pkg = window.root?.packageName?.toString()?.takeIf { it.isNotBlank() } ?: continue
                if (!isIgnoredOverlayWindow(pkg, "")) {
                    return pkg
                }
            }
        } catch (_: Exception) {
        }
        return null
    }

    private fun maybeExtractFallbackTitle(expectedPackage: String) {
        val now = SystemClock.elapsedRealtime()
        val throttleMs = if (AccessibilitySignals.fallbackTitle.value != null) {
            TITLE_REFRESH_THROTTLE_MS
        } else {
            TITLE_EXTRACT_THROTTLE_MS
        }
        if (now - lastTitleExtractElapsedMs < throttleMs) {
            return
        }
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return

        val rootPkg = root.packageName?.toString()
        if (rootPkg != null && rootPkg != expectedPackage) {
            return
        }

        lastTitleExtractElapsedMs = now
        val collectedTexts = ArrayList<CharSequence>(32)
        collectNodeTexts(root, collectedTexts, depth = 0, visited = intArrayOf(0))

        val title = TitleExtractor.extractBestTitle(collectedTexts)
        if (title != null) {
            AccessibilitySignals.updateFallbackTitle(title)
        }
    }

    private fun collectNodeTexts(
        node: AccessibilityNodeInfo?,
        out: MutableList<CharSequence>,
        depth: Int,
        visited: IntArray
    ) {
        if (node == null || depth > MAX_TRAVERSAL_DEPTH || visited[0] >= MAX_NODES_VISITED) {
            return
        }
        visited[0]++

        val text = node.text
        if (!text.isNullOrBlank()) {
            out.add(text)
        }
        val contentDesc = node.contentDescription
        if (!contentDesc.isNullOrBlank()) {
            out.add(contentDesc)
        }

        val childCount = node.childCount
        for (i in 0 until childCount) {
            if (visited[0] >= MAX_NODES_VISITED) break
            val child = try {
                node.getChild(i)
            } catch (_: Exception) {
                null
            }
            if (child != null) {
                collectNodeTexts(child, out, depth + 1, visited)
            }
        }
    }

    fun clickSystemUiMediaOutputItem(targetLabels: List<String>, timeoutMs: Long = 1600L): Boolean {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < deadline) {
            val root = findWindowRoot("com.android.systemui")
            if (root != null) {
                val matched = findNodeMatchingAnyLabel(root, targetLabels, allowSubstring = true)
                if (matched != null && clickNodeOrClickableAncestor(matched)) {
                    Log.i(TAG, "Clicked SystemUI Media Output item: ${matched.text}")
                    return true
                }
            }
            Thread.sleep(110L)
        }
        return false
    }

    fun dismissSystemUiMediaOutputDialog() {
        val root = findWindowRoot("com.android.systemui") ?: return
        val doneNodes = runCatching {
            root.findAccessibilityNodeInfosByViewId("com.android.systemui:id/done")
        }.getOrNull()
        val clickedDone = doneNodes?.firstOrNull()?.let { clickNodeOrClickableAncestor(it) } == true
        if (!clickedDone) {
            val byLabel = findNodeMatchingAnyLabel(root, DONE_LABELS, allowSubstring = false)
            if (byLabel == null || !clickNodeOrClickableAncestor(byLabel)) {
                performGlobalAction(GLOBAL_ACTION_BACK)
            }
        }
        Thread.sleep(180L)
    }

    /**
     * Automates Android's Connected Devices / Bluetooth Settings screen to connect or disconnect
     * a paired Bluetooth audio device when SystemUI's overlay cannot perform the action directly.
     */
    fun toggleBluetoothDeviceInSettings(deviceName: String, connect: Boolean): Boolean {
        val settingsRoot = waitForPackageRoot("com.android.settings", timeoutMs = 2400L) ?: return false

        // 1. Check if device row is already visible on Connected Devices dashboard; otherwise open "查看全部" / "See all".
        var deviceNode = findNodeMatchingAnyLabel(settingsRoot, listOf(deviceName), allowSubstring = true)
        if (deviceNode == null) {
            val seeAll = findNodeMatchingAnyLabel(settingsRoot, SEE_ALL_LABELS, allowSubstring = false)
            if (seeAll != null && clickNodeOrClickableAncestor(seeAll)) {
                Thread.sleep(450L)
                val updatedRoot = findWindowRoot("com.android.settings")
                if (updatedRoot != null) {
                    deviceNode = findNodeMatchingAnyLabel(updatedRoot, listOf(deviceName), allowSubstring = true)
                }
            }
        }
        if (deviceNode == null) {
            Log.w(TAG, "Bluetooth device '$deviceName' not found in Settings")
            return false
        }

        // For disconnect, open the Device Details page via the sibling settings gear icon.
        val clickedDevice = if (!connect) {
            clickSettingsGearSibling(deviceNode) || clickNodeOrClickableAncestor(deviceNode)
        } else {
            clickNodeOrClickableAncestor(deviceNode)
        }
        if (!clickedDevice) return false

        // 2. For disconnect (or if connect opened a detail page), wait for and click exact Connect / Disconnect button.
        val actionLabels = if (connect) CONNECT_LABELS else DISCONNECT_LABELS
        val waitMs = if (connect) 500L else 2000L
        val deadline = SystemClock.elapsedRealtime() + waitMs
        var clickedActionButton = false
        while (SystemClock.elapsedRealtime() < deadline) {
            val detailRoot = findWindowRoot("com.android.settings")
            if (detailRoot != null) {
                val actionButton = findNodeMatchingAnyLabel(detailRoot, actionLabels, allowSubstring = false)
                if (actionButton != null && clickNodeOrClickableAncestor(actionButton)) {
                    clickedActionButton = true
                    Log.i(TAG, "Clicked Bluetooth settings action button: ${actionButton.text}")
                    Thread.sleep(320L)
                    break
                }
            }
            Thread.sleep(110L)
        }

        if (!connect && !clickedActionButton) {
            Log.w(TAG, "Disconnect button not found for '$deviceName'")
        }

        // 3. Return cleanly out of Settings back to whatever TV app was playing.
        repeat(3) {
            if (findWindowRoot("com.android.settings") == null) return true
            performGlobalAction(GLOBAL_ACTION_BACK)
            Thread.sleep(240L)
        }
        return true
    }

    private fun waitForPackageRoot(targetPackage: String, timeoutMs: Long): AccessibilityNodeInfo? {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < deadline) {
            findWindowRoot(targetPackage)?.let { return it }
            Thread.sleep(110L)
        }
        return null
    }

    private fun findWindowRoot(targetPackage: String): AccessibilityNodeInfo? {
        try {
            val active = rootInActiveWindow
            if (active != null && active.packageName?.toString() == targetPackage) {
                return active
            }
        } catch (_: Exception) {
        }
        try {
            for (window in windows) {
                val root = window.root ?: continue
                if (root.packageName?.toString() == targetPackage) {
                    return root
                }
            }
        } catch (_: Exception) {
        }
        return null
    }

    private fun findNodeMatchingAnyLabel(
        root: AccessibilityNodeInfo,
        labels: List<String>,
        allowSubstring: Boolean
    ): AccessibilityNodeInfo? {
        val normalizedTargets = labels.map { it.trim().lowercase() }.filter { it.isNotEmpty() }
        if (normalizedTargets.isEmpty()) return null

        val allNodes = ArrayList<AccessibilityNodeInfo>(64)
        collectAllNodes(root, allNodes, depth = 0, visited = intArrayOf(0))

        for (node in allNodes) {
            val text = node.text?.toString()?.trim()?.lowercase()
            val desc = node.contentDescription?.toString()?.trim()?.lowercase()
            if (normalizedTargets.any { it == text || it == desc }) {
                return node
            }
        }
        if (!allowSubstring) return null

        for (node in allNodes) {
            val text = node.text?.toString()?.trim()?.lowercase().orEmpty()
            val desc = node.contentDescription?.toString()?.trim()?.lowercase().orEmpty()
            if (normalizedTargets.any { t ->
                    (text.isNotEmpty() && text.contains(t)) || (desc.isNotEmpty() && desc.contains(t))
                }
            ) {
                return node
            }
        }
        return null
    }

    private fun collectAllNodes(
        node: AccessibilityNodeInfo?,
        out: MutableList<AccessibilityNodeInfo>,
        depth: Int,
        visited: IntArray
    ) {
        if (node == null || depth > MAX_TRAVERSAL_DEPTH || visited[0] >= MAX_NODES_VISITED) return
        visited[0]++
        out.add(node)
        val count = node.childCount
        for (i in 0 until count) {
            if (visited[0] >= MAX_NODES_VISITED) break
            val child = try { node.getChild(i) } catch (_: Exception) { null }
            if (child != null) {
                collectAllNodes(child, out, depth + 1, visited)
            }
        }
    }

    private fun clickSettingsGearSibling(deviceTextNode: AccessibilityNodeInfo): Boolean {
        var row: AccessibilityNodeInfo? = deviceTextNode.parent
        var hops = 0
        while (row != null && hops < 4) {
            val siblings = ArrayList<AccessibilityNodeInfo>(16)
            collectAllNodes(row, siblings, depth = 0, visited = intArrayOf(0))
            val gear = siblings.firstOrNull { node ->
                val desc = node.contentDescription?.toString()?.lowercase().orEmpty()
                val resId = node.viewIdResourceName?.lowercase().orEmpty()
                (desc.contains("设置") || desc.contains("settings") || resId.contains("settings_button")) &&
                    node.isClickable
            }
            if (gear != null) {
                return gear.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            }
            row = row.parent
            hops++
        }
        return false
    }

    private fun clickNodeOrClickableAncestor(node: AccessibilityNodeInfo): Boolean {
        var current: AccessibilityNodeInfo? = node
        var hops = 0
        while (current != null && hops < 6) {
            if (current.isClickable && current.isEnabled) {
                if (current.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                    return true
                }
            }
            current = current.parent
            hops++
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
    }

    private fun readRemotePairingPinInternal(): String? {
        return try {
            val candidateRoots = ArrayList<AccessibilityNodeInfo>()
            val allWindows = try { windows } catch (_: Exception) { null }
            if (allWindows != null) {
                for (w in allWindows) {
                    val root = w.root ?: continue
                    val pkg = root.packageName?.toString().orEmpty()
                    if (pkg == REMOTE_SERVICE_PACKAGE) {
                        candidateRoots.add(0, root)
                    } else if (pkg != packageName) {
                        candidateRoots.add(root)
                    }
                }
            }
            try { rootInActiveWindow } catch (_: Exception) { null }?.let { activeRoot ->
                val pkg = activeRoot.packageName?.toString().orEmpty()
                if (pkg == REMOTE_SERVICE_PACKAGE) {
                    candidateRoots.add(0, activeRoot)
                } else if (pkg != packageName) {
                    candidateRoots.add(activeRoot)
                }
            }

            for (root in candidateRoots) {
                val pkg = root.packageName?.toString().orEmpty()
                val texts = ArrayList<CharSequence>(32)
                collectNodeTexts(root, texts, depth = 0, visited = intArrayOf(0))
                if (pkg == REMOTE_SERVICE_PACKAGE) {
                    extractSixCharHexPin(texts)?.let { return it }
                } else {
                    val joined = texts.joinToString(" ")
                    val looksLikePairingDialog = joined.contains("配对", ignoreCase = true) ||
                        joined.contains("pair", ignoreCase = true) ||
                        joined.contains("remote", ignoreCase = true)
                    if (looksLikePairingDialog) {
                        extractSixCharHexPin(texts)?.let { return it }
                    }
                }
            }
            null
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read remote pairing PIN", e)
            null
        }
    }

    private fun isIgnoredOverlayWindow(packageName: String, className: String): Boolean {
        if (packageName == "com.android.systemui" || packageName == "android") {
            return true
        }
        if (className.contains("Toast", ignoreCase = true)) {
            return true
        }
        if (packageName.contains("inputmethod", ignoreCase = true) ||
            packageName.contains("gboard", ignoreCase = true) ||
            packageName.contains("ime", ignoreCase = true) && packageName.contains("keyboard", ignoreCase = true)
        ) {
            return true
        }
        return false
    }

    companion object {
        private const val TAG = "Tx5Accessibility"
        private const val TITLE_EXTRACT_THROTTLE_MS = 1500L
        private const val TITLE_REFRESH_THROTTLE_MS = 4000L
        private const val MAX_TRAVERSAL_DEPTH = 16
        private const val MAX_NODES_VISITED = 200

        private val activeInstance = AtomicReference<WeakReference<Tx5AccessibilityService>?>(null)

        fun activeService(): Tx5AccessibilityService? = activeInstance.get()?.get()

        fun readRemotePairingPin(): String? {
            return activeService()?.readRemotePairingPinInternal()
        }

        internal fun extractSixCharHexPin(texts: List<CharSequence>): String? {
            val cleaned = texts.map { it.toString().trim() }.filter { it.isNotEmpty() }
            if (cleaned.isEmpty()) return null

            // Case 1: Single text node containing 6 hex chars (possibly space/dash separated like "A1B 2C3" or "A 1 B 2 C 3")
            for (raw in cleaned) {
                val compact = raw.replace(PIN_WHITESPACE_REGEX, "")
                if (HEX_PIN_REGEX.matches(compact) && compact == compact.uppercase()) {
                    return compact
                }
            }

            // Case 2: 6 consecutive single-character hex nodes (e.g., per-digit boxes)
            val singleHexRun = StringBuilder()
            for (raw in cleaned) {
                if (raw.length == 1 && raw[0] in HEX_CHARS) {
                    singleHexRun.append(raw[0].uppercaseChar())
                    if (singleHexRun.length == 6) {
                        return singleHexRun.toString()
                    }
                } else {
                    singleHexRun.clear()
                }
            }

            // Case 3: Embedded 6-char uppercase hex token inside a prompt sentence (requiring at least one digit to avoid words)
            for (raw in cleaned) {
                val match = EMBEDDED_HEX_PIN_REGEX.find(raw) ?: continue
                val candidate = match.groupValues[1]
                if (candidate.any { it.isDigit() }) {
                    return candidate
                }
            }
            return null
        }

        private const val REMOTE_SERVICE_PACKAGE = "com.google.android.tv.remote.service"
        private val DONE_LABELS = listOf("完成", "Done")
        private val SEE_ALL_LABELS = listOf("查看全部", "See all", "查看所有设备")
        private val CONNECT_LABELS = listOf("连接", "Connect")
        private val DISCONNECT_LABELS = listOf("断开连接", "断开", "Disconnect")
        private val PIN_WHITESPACE_REGEX = Regex("[\\s\\-]+")
        private val HEX_PIN_REGEX = Regex("^[0-9A-Fa-f]{6}$")
        private val EMBEDDED_HEX_PIN_REGEX = Regex("\\b([0-9A-F]{6})\\b")
        private val HEX_CHARS = "0123456789abcdefABCDEF".toSet()

        private fun clearActiveInstanceIfMatches(service: Tx5AccessibilityService) {
            val current = activeInstance.get()
            if (current?.get() === service) {
                activeInstance.compareAndSet(current, null)
            }
        }
    }
}
