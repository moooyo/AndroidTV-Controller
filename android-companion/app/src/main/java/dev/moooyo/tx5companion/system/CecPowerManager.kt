package dev.moooyo.tx5companion.system

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.Settings
import android.util.Log
import dev.moooyo.tx5companion.api.PowerModeStatusResponse

class CecPowerManager(
    private val context: Context
) {
    fun canModify(): Boolean {
        return context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) ==
            PackageManager.PERMISSION_GRANTED
    }

    fun getStatus(): PowerModeStatusResponse {
        val resolver = context.contentResolver
        val autoDeviceOff = runCatching {
            Settings.Global.getInt(resolver, SETTING_AUTO_DEVICE_OFF, 1) != 0
        }.getOrDefault(true)
        val oneTouchPlay = runCatching {
            Settings.Global.getInt(resolver, SETTING_ONE_TOUCH_PLAY, 0) != 0
        }.getOrDefault(false)

        return PowerModeStatusResponse(
            ok = true,
            mode = if (autoDeviceOff) MODE_TV_CEC else MODE_BOX_ONLY,
            cecAutoDeviceOff = autoDeviceOff,
            cecOneTouchPlay = oneTouchPlay,
            canModify = canModify()
        )
    }

    fun setMode(mode: String): PowerModeStatusResponse? {
        if (mode != MODE_TV_CEC && mode != MODE_BOX_ONLY) {
            return null
        }
        if (!canModify()) {
            Log.w(TAG, "Missing WRITE_SECURE_SETTINGS permission; cannot update CEC power mode")
            return getStatus()
        }

        val resolver = context.contentResolver
        runCatching {
            when (mode) {
                MODE_TV_CEC -> {
                    Settings.Global.putInt(resolver, SETTING_AUTO_DEVICE_OFF, 1)
                    Settings.Global.putInt(resolver, SETTING_ONE_TOUCH_PLAY, 1)
                }
                MODE_BOX_ONLY -> {
                    Settings.Global.putInt(resolver, SETTING_AUTO_DEVICE_OFF, 0)
                }
            }
        }.onFailure { e ->
            Log.w(TAG, "Failed to update CEC power mode to $mode", e)
        }
        return getStatus()
    }

    companion object {
        private const val TAG = "Tx5CecPower"
        const val MODE_TV_CEC = "tv_cec"
        const val MODE_BOX_ONLY = "box_only"
        const val SETTING_AUTO_DEVICE_OFF = "hdmi_control_auto_device_off_enabled"
        const val SETTING_ONE_TOUCH_PLAY = "hdmi_control_one_touch_play_enabled"
    }
}
