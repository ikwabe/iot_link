package com.ikwabe.iot_link

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGattCharacteristic
import kotlin.test.Test
import kotlin.test.assertEquals

class BleUtilsTest {
    @Test
    fun propertyNames_listsEachProperty() {
        val all = BluetoothGattCharacteristic.PROPERTY_READ or
            BluetoothGattCharacteristic.PROPERTY_WRITE or
            BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE or
            BluetoothGattCharacteristic.PROPERTY_NOTIFY or
            BluetoothGattCharacteristic.PROPERTY_INDICATE
        assertEquals(listOf("read", "write", "writeWithoutResponse", "notify", "indicate"), propertyNames(all))
        assertEquals(listOf("notify"), propertyNames(BluetoothGattCharacteristic.PROPERTY_NOTIFY))
        assertEquals(emptyList(), propertyNames(BluetoothGattCharacteristic.PROPERTY_BROADCAST))
    }

    @Test
    fun adapterStateName_mapsStates() {
        assertEquals("on", adapterStateName(BluetoothAdapter.STATE_ON))
        assertEquals("off", adapterStateName(BluetoothAdapter.STATE_OFF))
        assertEquals("turningOn", adapterStateName(BluetoothAdapter.STATE_TURNING_ON))
        assertEquals("turningOff", adapterStateName(BluetoothAdapter.STATE_TURNING_OFF))
        assertEquals("unknown", adapterStateName(null))
    }

    @Test
    fun cccdUuid_isTheStandardDescriptor() {
        assertEquals("00002902-0000-1000-8000-00805f9b34fb", CCCD_UUID.toString())
    }
}
