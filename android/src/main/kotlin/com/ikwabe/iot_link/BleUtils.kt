package com.ikwabe.iot_link

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.le.ScanCallback
import java.util.UUID

/** The Client Characteristic Configuration descriptor, which turns notifications on and off. */
internal val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

/** Names a characteristic's properties the way Dart expects them. */
internal fun propertyNames(properties: Int): List<String> = buildList {
    if (properties and BluetoothGattCharacteristic.PROPERTY_READ != 0) add("read")
    if (properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0) add("write")
    if (properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE != 0) add("writeWithoutResponse")
    if (properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0) add("notify")
    if (properties and BluetoothGattCharacteristic.PROPERTY_INDICATE != 0) add("indicate")
}

/** Names a `BluetoothAdapter` state the way Dart expects it. */
internal fun adapterStateName(state: Int?): String = when (state) {
    BluetoothAdapter.STATE_ON -> "on"
    BluetoothAdapter.STATE_OFF -> "off"
    BluetoothAdapter.STATE_TURNING_ON -> "turningOn"
    BluetoothAdapter.STATE_TURNING_OFF -> "turningOff"
    else -> "unknown"
}

/** Explains a `ScanCallback` error code. */
internal fun scanFailureMessage(code: Int): String = when (code) {
    ScanCallback.SCAN_FAILED_ALREADY_STARTED -> "A scan is already running."
    ScanCallback.SCAN_FAILED_APPLICATION_REGISTRATION_FAILED ->
        "Android couldn't register the scan. Turn Bluetooth off and on, then try again."
    ScanCallback.SCAN_FAILED_INTERNAL_ERROR -> "Bluetooth reported an internal error."
    ScanCallback.SCAN_FAILED_FEATURE_UNSUPPORTED -> "This phone doesn't support this kind of scan."
    5 -> "Bluetooth is out of hardware resources. Try again later."
    6 -> "The app started scans too often. Wait 30 seconds and try again."
    else -> "The scan failed (code $code)."
}
