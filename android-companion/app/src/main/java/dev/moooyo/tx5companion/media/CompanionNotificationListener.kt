package dev.moooyo.tx5companion.media

import android.service.notification.NotificationListenerService
import android.util.Log
import dev.moooyo.tx5companion.CompanionApp
import dev.moooyo.tx5companion.CompanionService

class CompanionNotificationListener : NotificationListenerService() {

    override fun onListenerConnected() {
        super.onListenerConnected()
        Log.i(TAG, "NotificationListener connected; refreshing MediaSession monitor")
        val app = application as? CompanionApp
        if (app?.serviceRunning?.value != true) {
            runCatching {
                CompanionService.start(applicationContext)
            }.onFailure { e ->
                Log.w(TAG, "Failed to auto-start CompanionService", e)
            }
        }
        app?.mediaStateMonitor?.refreshSessions()
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        Log.i(TAG, "NotificationListener disconnected")
    }

    companion object {
        private const val TAG = "Tx5NotifListener"
    }
}
