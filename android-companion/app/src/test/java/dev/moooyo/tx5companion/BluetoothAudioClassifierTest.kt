package dev.moooyo.tx5companion

import android.bluetooth.BluetoothClass
import dev.moooyo.tx5companion.system.BluetoothAudioClassifier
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
                wasBluetoothActive = false,
                isBluetoothActiveNow = true,
                muteOnDisconnectEnabled = true
            )
        )
    }
}
