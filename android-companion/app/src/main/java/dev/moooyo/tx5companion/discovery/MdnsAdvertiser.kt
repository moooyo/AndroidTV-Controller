package dev.moooyo.tx5companion.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log

class MdnsAdvertiser(
    private val context: Context,
    private val port: Int
) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private var registrationListener: NsdManager.RegistrationListener? = null

    fun start() {
        if (registrationListener != null) return

        val deviceModel = Build.MODEL.ifBlank { "TX5" }
        val serviceInfo = NsdServiceInfo().apply {
            // Avoid Android 14 MdnsRecordRepository NameConflictException with _androidtvremote2._tcp ("TX5")
            serviceName = "$deviceModel-Companion"
            serviceType = SERVICE_TYPE
            setPort(this@MdnsAdvertiser.port)
            setAttribute("version", "1")
            setAttribute("device", deviceModel)
            setAttribute("auth", "bearer")
        }

        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {
                Log.i(TAG, "mDNS registered: ${info.serviceName} (${info.serviceType}) on port $port")
            }

            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "mDNS registration failed with errorCode=$errorCode")
                registrationListener = null
            }

            override fun onServiceUnregistered(info: NsdServiceInfo) {
                Log.i(TAG, "mDNS unregistered: ${info.serviceName}")
            }

            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "mDNS unregistration failed with errorCode=$errorCode")
            }
        }

        registrationListener = listener
        try {
            nsdManager.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to register mDNS service", e)
            registrationListener = null
        }
    }

    fun stop() {
        val listener = registrationListener ?: return
        registrationListener = null
        try {
            nsdManager.unregisterService(listener)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to unregister mDNS service", e)
        }
    }

    companion object {
        private const val TAG = "Tx5Mdns"
        const val SERVICE_TYPE = "_tx5companion._tcp."
    }
}
