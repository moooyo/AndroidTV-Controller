package dev.moooyo.tx5companion.apps

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.AdaptiveIconDrawable
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.SystemClock
import android.util.DisplayMetrics
import android.util.Log
import dev.moooyo.tx5companion.api.AppEntry
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.roundToInt

class AppDockManager(private val context: Context) {

    private val pm: PackageManager = context.packageManager
    private val iconCache = ConcurrentHashMap<String, ByteArray>()
    private val iconLocks = ConcurrentHashMap<String, Any>()

    @Volatile
    private var cachedApps: List<AppEntry>? = null

    @Volatile
    private var cachedAppsElapsedMs: Long = 0L

    fun listApps(forceRefresh: Boolean = false): List<AppEntry> {
        val now = SystemClock.elapsedRealtime()
        val existing = cachedApps
        if (!forceRefresh && existing != null && (now - cachedAppsElapsedMs) < APPS_CACHE_TTL_MS) {
            return existing
        }

        val byPackage = LinkedHashMap<String, AppEntry>()

        val leanbackIntent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LEANBACK_LAUNCHER)
        }
        val leanbackActivities = queryActivities(leanbackIntent)

        for (info in leanbackActivities) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (isExcludedPackage(pkg) || byPackage.containsKey(pkg)) continue
            val label = info.loadLabel(pm)?.toString()?.trim().orEmpty().ifEmpty { pkg }
            byPackage[pkg] = toEntry(pkg, label)
        }

        // Ensure known preferred TV apps are included even if they only expose CATEGORY_LAUNCHER
        for (preferredPkg in PREFERRED_PACKAGES) {
            if (isExcludedPackage(preferredPkg) || byPackage.containsKey(preferredPkg)) continue
            if (pm.getLaunchIntentForPackage(preferredPkg) != null) {
                val label = resolveAppLabel(preferredPkg)
                byPackage[preferredPkg] = toEntry(preferredPkg, label)
            }
        }

        // Fallback to standard launcher apps only if no Leanback apps were discovered
        if (byPackage.isEmpty()) {
            val launcherIntent = Intent(Intent.ACTION_MAIN).apply {
                addCategory(Intent.CATEGORY_LAUNCHER)
            }
            for (info in queryActivities(launcherIntent)) {
                val pkg = info.activityInfo?.packageName ?: continue
                if (isExcludedPackage(pkg) || byPackage.containsKey(pkg)) continue
                val label = info.loadLabel(pm)?.toString()?.trim().orEmpty().ifEmpty { pkg }
                byPackage[pkg] = toEntry(pkg, label)
            }
        }

        val result = byPackage.values.sortedWith(
            compareBy<AppEntry>(
                { entry ->
                    val idx = PREFERRED_PACKAGES.indexOf(entry.packageName)
                    if (idx >= 0) idx else Int.MAX_VALUE
                },
                { it.label.lowercase() }
            )
        )
        cachedApps = result
        cachedAppsElapsedMs = SystemClock.elapsedRealtime()
        return result
    }

    fun getIconPng(packageName: String): ByteArray? {
        iconCache[packageName]?.let { return it }

        val pkgLock = iconLocks.computeIfAbsent(packageName) { Any() }
        synchronized(pkgLock) {
            iconCache[packageName]?.let { return it }
            val drawable = loadAppIcon(packageName) ?: return null
            val pngBytes = renderDrawableToPng(drawable)
            iconCache[packageName] = pngBytes
            return pngBytes
        }
    }

    fun launchApp(packageName: String): Boolean {
        val intent = pm.getLeanbackLaunchIntentForPackage(packageName)
            ?: pm.getLaunchIntentForPackage(packageName)
            ?: return false

        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Failed to launch app $packageName", e)
            false
        }
    }

    private fun isExcludedPackage(packageName: String): Boolean {
        return packageName == context.packageName || packageName in EXCLUDED_LAUNCHER_PACKAGES
    }

    private fun toEntry(packageName: String, label: String): AppEntry {
        return AppEntry(
            packageName = packageName,
            label = label,
            iconUrl = "/api/apps/$packageName/icon",
            isPreferred = packageName in PREFERRED_PACKAGE_SET
        )
    }

    private fun queryActivities(intent: Intent): List<ResolveInfo> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(intent, 0)
        }
    }

    private fun resolveAppLabel(packageName: String): String {
        return try {
            val info = pm.getApplicationInfo(packageName, 0)
            pm.getApplicationLabel(info).toString().trim().ifEmpty { packageName }
        } catch (_: Exception) {
            packageName
        }
    }

    private fun loadAppIcon(packageName: String): Drawable? {
        // Request highest-density (XXXHDPI / 640dpi) launcher icon so iOS 3x Retina displays render crisp artwork
        try {
            val appInfo = pm.getApplicationInfo(packageName, 0)
            val iconResId = appInfo.icon
            if (iconResId != 0) {
                val res = pm.getResourcesForApplication(appInfo)
                for (density in HIGH_RES_DENSITIES) {
                    val drawable = runCatching {
                        res.getDrawableForDensity(iconResId, density, null)
                    }.getOrNull()
                    if (drawable != null) {
                        return drawable
                    }
                }
            }
        } catch (_: Exception) {
        }

        try {
            return pm.getApplicationIcon(packageName)
        } catch (_: Exception) {
        }

        try {
            pm.getApplicationBanner(packageName)?.let { return it }
        } catch (_: Exception) {
        }

        val leanbackIntent = pm.getLeanbackLaunchIntentForPackage(packageName)
        if (leanbackIntent?.component != null) {
            try {
                pm.getActivityBanner(leanbackIntent.component!!)?.let { return it }
            } catch (_: Exception) {
            }
        }

        return null
    }

    private fun renderDrawableToPng(drawable: Drawable): ByteArray {
        val targetSize = ICON_OUTPUT_SIZE_PX
        if (drawable is BitmapDrawable) {
            drawable.setFilterBitmap(true)
            drawable.setAntiAlias(true)
        }
        val rawW = drawable.intrinsicWidth
        val rawH = drawable.intrinsicHeight

        val drawW: Int
        val drawH: Int
        if (drawable is AdaptiveIconDrawable || rawW <= 0 || rawH <= 0 || rawW == rawH) {
            drawW = targetSize
            drawH = targetSize
        } else {
            val scale = targetSize.toFloat() / maxOf(rawW, rawH).toFloat()
            drawW = (rawW * scale).roundToInt().coerceIn(1, targetSize)
            drawH = (rawH * scale).roundToInt().coerceIn(1, targetSize)
        }

        val left = (targetSize - drawW) / 2
        val top = (targetSize - drawH) / 2

        val bitmap = Bitmap.createBitmap(targetSize, targetSize, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(left, top, left + drawW, top + drawH)
        drawable.draw(canvas)

        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        bitmap.recycle()
        return out.toByteArray()
    }

    companion object {
        private const val TAG = "Tx5AppDock"
        // 256px exceeds 68pt @3x Retina (204px) while cutting PNG pixels/memory by 55% vs 384px
        private const val ICON_OUTPUT_SIZE_PX = 256
        private const val APPS_CACHE_TTL_MS = 30_000L

        private val HIGH_RES_DENSITIES = intArrayOf(
            DisplayMetrics.DENSITY_XXXHIGH,
            DisplayMetrics.DENSITY_XXHIGH,
            DisplayMetrics.DENSITY_XHIGH
        )

        val EXCLUDED_LAUNCHER_PACKAGES: Set<String> = setOf(
            "app.orchard.tv",
            "com.google.android.tvlauncher",
            "com.android.tv.launcher",
            "com.google.android.apps.tv.launcherx"
        )

        val PREFERRED_PACKAGES: List<String> = listOf(
            "com.google.android.youtube.tv",
            "com.edde746.plezy",
            "dev.aaa1115910.bv2",
            "com.mystyle.purelive.tv"
        )
        private val PREFERRED_PACKAGE_SET: Set<String> = PREFERRED_PACKAGES.toSet()
    }
}
