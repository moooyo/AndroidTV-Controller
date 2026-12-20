package dev.moooyo.tx5companion

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class BootReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED || action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            Log.i(TAG, "Received $action; starting CompanionService")
            try {
                CompanionService.start(context)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start CompanionService on $action", e)
            }
        }
    }

    companion object {
        private const val TAG = "Tx5BootReceiver"
    }
}
