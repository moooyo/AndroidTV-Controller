package dev.moooyo.tx5companion

import android.bluetooth.BluetoothClass
import dev.moooyo.tx5companion.system.BluetoothAudioClassifier
import dev.moooyo.tx5companion.system.BluetoothAutoPolicy
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BluetoothAudioClassifierTest {

    @Test
    fun filtersOutBleRemoteAndIncludesAudioDevices() {
        // Stock BLE remote (peripheral class, no audio service, HID UUID) must be excluded.
        assertFalse(
            BluetoothAudioClassifier.isAudioDevice(
                majorDeviceClass = BluetoothClass.Device.Major.PERIPHERAL,
                hasAudioService = false,
                hasRenderService = false,
                uuidStrings = listOf("00001812-0000-1000-8000-00805f9b34fb"),
                isConnectedA2dp = false
            )
        )

        // Headphones with AUDIO_VIDEO major class are included.
        assertTrue(
            BluetoothAudioClassifier.isAudioDevice(
                majorDeviceClass = BluetoothClass.Device.Major.AUDIO_VIDEO,
                hasAudioService = true,
                hasRenderService = true,
                uuidStrings = emptyList(),
                isConnectedA2dp = false
            )
        )

        // Device exposing A2DP Sink UUID is included even when major class is uncategorized.
        assertTrue(
            BluetoothAudioClassifier.isAudioDevice(
                majorDeviceClass = BluetoothClass.Device.Major.UNCATEGORIZED,
                hasAudioService = false,
                hasRenderService = false,
                uuidStrings = listOf("0000110b-0000-1000-8000-00805f9b34fb"),
                isConnectedA2dp = false
            )
        )

        // Any actively connected A2DP device is always included.
        assertTrue(
            BluetoothAudioClassifier.isAudioDevice(
                majorDeviceClass = 0,
                hasAudioService = false,
                hasRenderService = false,
                uuidStrings = emptyList(),
                isConnectedA2dp = true
            )
        )
    }

    @Test
    fun autoMuteTriggersOnlyOnBluetoothToHdmiTransitionWhenEnabled() {
        assertTrue(
            BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = true,
                isBluetoothActiveNow = false,
                muteOnDisconnectEnabled = true
            )
        )
        assertFalse(
            BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = true,
                isBluetoothActiveNow = false,
                muteOnDisconnectEnabled = false
            )
        )
        assertFalse(
            BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = false,
                isBluetoothActiveNow = false,
                muteOnDisconnectEnabled = true
            )
        )
        assertFalse(
            BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = true,
                isBluetoothActiveNow = false,
                muteOnDisconnectEnabled = true,
                isIntentionalDisconnect = true
            )
        )
        assertFalse(
            BluetoothAudioClassifier.shouldAutoMuteOnDisconnect(
                wasBluetoothActive = false,
                isBluetoothActiveNow = true,
                muteOnDisconnectEnabled = true
            )
        )
    }

    @Test
    fun autoReconnectHonorsCooldownManualOverrideAndScreenState() {
        // First playback/wake trigger reconnects when preferred device is disconnected.
        assertTrue(
            BluetoothAutoPolicy.shouldAutoReconnect(
                autoReconnectEnabled = true,
                hasPreferredDevice = true,
                isPreferredAlreadyActive = false,
                isScreenInteractive = true,
                manualDisconnectOverride = false,
                nowElapsedMs = 100_000L,
                lastAttemptElapsedMs = 0L
            )
        )

        // Cooldown blocks rapid retries within 60s when playback starts repeatedly while speaker is off.
        assertFalse(
            BluetoothAutoPolicy.shouldAutoReconnect(
                autoReconnectEnabled = true,
                hasPreferredDevice = true,
                isPreferredAlreadyActive = false,
                isScreenInteractive = true,
                manualDisconnectOverride = false,
                nowElapsedMs = 120_000L,
                lastAttemptElapsedMs = 100_000L,
                ignoreCooldown = false
            )
        )

        // Explicit wake trigger bypasses cooldown so waking TV reconnects promptly.
        assertTrue(
            BluetoothAutoPolicy.shouldAutoReconnect(
                autoReconnectEnabled = true,
                hasPreferredDevice = true,
                isPreferredAlreadyActive = false,
                isScreenInteractive = true,
                manualDisconnectOverride = false,
                nowElapsedMs = 120_000L,
                lastAttemptElapsedMs = 100_000L,
                ignoreCooldown = true
            )
        )

        // Manual disconnect override prevents fighting the user until next TV wake.
        assertFalse(
            BluetoothAutoPolicy.shouldAutoReconnect(
                autoReconnectEnabled = true,
                hasPreferredDevice = true,
                isPreferredAlreadyActive = false,
                isScreenInteractive = true,
                manualDisconnectOverride = true,
                nowElapsedMs = 200_000L,
                lastAttemptElapsedMs = 0L,
                ignoreCooldown = true
            )
        )

        // Never attempt UI reconnect when TV screen is off.
        assertFalse(
            BluetoothAutoPolicy.shouldAutoReconnect(
                autoReconnectEnabled = true,
                hasPreferredDevice = true,
                isPreferredAlreadyActive = false,
                isScreenInteractive = false,
                manualDisconnectOverride = false,
                nowElapsedMs = 200_000L,
                lastAttemptElapsedMs = 0L,
                ignoreCooldown = true
            )
        )
    }
}
