package dev.moooyo.tx5companion

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import dev.moooyo.tx5companion.api.CompanionHttpServer
import dev.moooyo.tx5companion.discovery.MdnsAdvertiser

class CompanionService : Service() {

    private var httpServer: CompanionHttpServer? = null
    private var mdnsAdvertiser: MdnsAdvertiser? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        startAsForeground()

        val app = application as CompanionApp
        app.mediaStateMonitor.start()
        app.bluetoothAudioManager.start()

        httpServer = CompanionHttpServer(
            port = CompanionApp.SERVER_PORT,
            pairingManager = app.pairingManager,
            mediaStateMonitor = app.mediaStateMonitor,
            appDockManager = app.appDockManager,
            cecPowerManager = app.cecPowerManager,
            bluetoothAudioManager = app.bluetoothAudioManager,
            healthProvider = { app.buildHealthResponse() }
        ).also { it.start() }

        mdnsAdvertiser = MdnsAdvertiser(this, CompanionApp.SERVER_PORT).also { it.start() }
        app.serviceRunning.value = true
        Log.i(TAG, "CompanionService started")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        (application as CompanionApp).mediaStateMonitor.refreshSessions()
        return START_STICKY
    }

    override fun onDestroy() {
        val app = application as CompanionApp
        app.serviceRunning.value = false

        mdnsAdvertiser?.stop()
        mdnsAdvertiser = null

        httpServer?.stop()
        httpServer = null

        app.bluetoothAudioManager.stop()
        app.mediaStateMonitor.stop()
        Log.i(TAG, "CompanionService stopped")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun startAsForeground() {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        val notification = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle(getString(R.string.service_notification_title))
            .setContentText(getString(R.string.service_notification_text))
            .setSmallIcon(R.drawable.ic_notification)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createNotificationChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.service_channel_name),
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    companion object {
        private const val TAG = "Tx5CompanionService"
        private const val CHANNEL_ID = "tx5_companion_service"
        private const val NOTIFICATION_ID = 1001

        fun start(context: Context) {
            val intent = Intent(context, CompanionService::class.java)
            context.startForegroundService(intent)
        }
    }
}
