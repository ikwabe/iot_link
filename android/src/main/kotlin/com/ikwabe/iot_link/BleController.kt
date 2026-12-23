package com.ikwabe.iot_link

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import io.flutter.plugin.common.MethodCall
import java.util.UUID

/**
 * Scans for, connects to, and talks to Bluetooth Low Energy devices.
 *
 * Dart runs one GATT operation per device at a time, so each connection has
 * at most one pending operation. Everything here runs on the main thread.
 */
@SuppressLint("MissingPermission")
internal class BleController(
    private val context: Context,
    private val permissions: PermissionHelper,
    private val events: EventEmitter,
) {
    private val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter? get() = manager?.adapter
    private val connections = mutableMapOf<String, Connection>()
    private var scanCallback: ScanCallback? = null

    private val supportsLe: Boolean
        get() = adapter != null &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)

    private val stateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
            // Android ends scans when Bluetooth turns off.
            if (state != BluetoothAdapter.STATE_ON) scanCallback = null
            events.emit(mapOf("event" to "adapterState", "state" to adapterStateName(state)))
        }
    }

    init {
        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(stateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(stateReceiver, filter)
        }
    }

    fun handle(method: String, call: MethodCall, result: SafeResult) {
        when (method) {
            "checkPermission" -> result.success(permissions.check(blePermissions()))
            "requestPermission" -> requestPermission(result)
            "adapterState" -> result.success(if (supportsLe) adapterStateName(adapter?.state) else "unsupported")
            "startScan" -> startScan(call, result)
            "stopScan" -> {
                stopScan()
                result.success(null)
            }
            "connect" -> connect(call.requireString("deviceId"), call.requireInt("timeoutMs"), result)
            "disconnect" -> {
                val connection = connections[call.requireString("deviceId").uppercase()]
                if (connection == null) result.success(null) else connection.disconnect(result)
            }
            "discoverServices", "requestMtu", "read", "write", "setNotify", "readRssi" -> {
                val id = call.requireString("deviceId").uppercase()
                val connection = connections[id]?.takeIf { it.isReady }
                    ?: throw IotError("disconnected", "$id isn't connected.")
                connection.handle(method, call, result)
            }
            else -> result.notImplemented()
        }
    }

    /** Ends everything when the plugin is detached from its engine. */
    fun dispose() {
        stopScan()
        connections.values.toList().forEach { it.close() }
        connections.clear()
        try {
            context.unregisterReceiver(stateReceiver)
        } catch (_: IllegalArgumentException) {
            // Not registered.
        }
    }

    // region Permissions

    /** Android 12+ only skips location for apps that promise not to derive it from scans. */
    private val scanNeedsLocation: Boolean
        get() = Build.VERSION.SDK_INT < 31 ||
            !permissions.isNeverForLocation(Manifest.permission.BLUETOOTH_SCAN)

    private fun blePermissions(): List<String> {
        val list = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= 31) {
            list += Manifest.permission.BLUETOOTH_SCAN
            list += Manifest.permission.BLUETOOTH_CONNECT
        }
        if (scanNeedsLocation) {
            list += Manifest.permission.ACCESS_FINE_LOCATION
            list += Manifest.permission.ACCESS_COARSE_LOCATION
        }
        return list
    }

    private fun requestPermission(result: SafeResult) {
        requireLegacyPermissionsDeclared()
        if (Build.VERSION.SDK_INT >= 31 && scanNeedsLocation &&
            !permissions.isDeclared(Manifest.permission.ACCESS_FINE_LOCATION)
        ) {
            throw IotError(
                "permissionNotDeclared",
                "Declare BLUETOOTH_SCAN with android:usesPermissionFlags=\"neverForLocation\" in " +
                    "AndroidManifest.xml, or also declare ACCESS_FINE_LOCATION: otherwise Android " +
                    "only shares scan results with apps that have location access.",
            )
        }
        permissions.request(blePermissions()) { result.success(it) }
    }

    /** Android 11 and earlier need the install-time Bluetooth permissions. */
    private fun requireLegacyPermissionsDeclared() {
        if (Build.VERSION.SDK_INT >= 31) return
        val missing = listOf(Manifest.permission.BLUETOOTH, Manifest.permission.BLUETOOTH_ADMIN)
            .filterNot(permissions::isDeclared)
        if (missing.isNotEmpty()) {
            throw IotError(
                "permissionNotDeclared",
                "Add " + missing.joinToString(", ") {
                    "<uses-permission android:name=\"$it\" android:maxSdkVersion=\"30\" />"
                } + " to your app's AndroidManifest.xml.",
            )
        }
    }

    private fun requireGranted(permission: String, action: String) {
        if (!permissions.isGranted(permission)) {
            throw IotError(
                "permissionDenied",
                "$action needs the ${permission.substringAfterLast('.')} permission. " +
                    "Call requestPermission() first.",
            )
        }
    }

    private fun requireAdapterOn(): BluetoothAdapter {
        val adapter = adapter
        if (adapter == null || !supportsLe) {
            throw IotError("unsupported", "This phone doesn't support Bluetooth Low Energy.")
        }
        if (!adapter.isEnabled) throw IotError("bluetoothOff", "Bluetooth is turned off.")
        return adapter
    }

    // endregion

    // region Scanning

    private fun startScan(call: MethodCall, result: SafeResult) {
        requireLegacyPermissionsDeclared()
        val adapter = requireAdapterOn()
        if (Build.VERSION.SDK_INT >= 31) requireGranted(Manifest.permission.BLUETOOTH_SCAN, "Scanning")
        if (scanNeedsLocation) {
            requireGranted(Manifest.permission.ACCESS_FINE_LOCATION, "Scanning")
            if (!isLocationServiceEnabled(context)) {
                throw IotError(
                    "locationServiceDisabled",
                    "Turn on location services to scan for Bluetooth devices.",
                )
            }
        }
        val scanner = adapter.bluetoothLeScanner
            ?: throw IotError("bluetoothOff", "Bluetooth is turned off.")
        stopScan()

        val filters = call.argument<List<String>>("serviceUuids").orEmpty().map {
            ScanFilter.Builder().setServiceUuid(ParcelUuid(UUID.fromString(it))).build()
        }
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) =
                emitScanResult(this, result)

            override fun onBatchScanResults(results: MutableList<ScanResult>) {
                results.forEach { emitScanResult(this, it) }
            }

            override fun onScanFailed(errorCode: Int) {
                val callback = this
                runOnMain {
                    if (scanCallback !== callback) return@runOnMain
                    scanCallback = null
                    events.emit(
                        mapOf(
                            "event" to "scanFailed",
                            "code" to errorCode,
                            "message" to scanFailureMessage(errorCode),
                        ),
                    )
                }
            }
        }
        scanCallback = callback
        scanner.startScan(filters, settings, callback)
        result.success(null)
    }

    private fun stopScan() {
        val callback = scanCallback ?: return
        scanCallback = null
        try {
            adapter?.takeIf { it.isEnabled }?.bluetoothLeScanner?.stopScan(callback)
        } catch (_: Exception) {
            // Bluetooth turned off or the permission went away; the scan is over either way.
        }
    }

    private fun emitScanResult(callback: ScanCallback, result: ScanResult) = runOnMain {
        if (scanCallback !== callback) return@runOnMain
        val record = result.scanRecord
        val manufacturerData = mutableMapOf<Int, ByteArray>()
        record?.manufacturerSpecificData?.let { data ->
            for (i in 0 until data.size()) manufacturerData[data.keyAt(i)] = data.valueAt(i)
        }
        events.emit(
            mapOf(
                "event" to "scanResult",
                "deviceId" to result.device.address,
                "name" to (record?.deviceName ?: deviceName(result.device)),
                "rssi" to result.rssi,
                "serviceUuids" to record?.serviceUuids.orEmpty().map { it.uuid.toString() },
                "manufacturerData" to manufacturerData,
                "serviceData" to record?.serviceData.orEmpty().mapKeys { it.key.uuid.toString() },
                "connectable" to if (Build.VERSION.SDK_INT >= 26) result.isConnectable else null,
                "txPowerLevel" to record?.txPowerLevel?.takeIf { it != Int.MIN_VALUE },
            ),
        )
    }

    private fun deviceName(device: BluetoothDevice): String? = try {
        device.name
    } catch (_: SecurityException) {
        null
    }

    // endregion

    // region Connections

    private fun connect(rawId: String, timeoutMs: Int, result: SafeResult) {
        val id = rawId.uppercase()
        requireLegacyPermissionsDeclared()
        val adapter = requireAdapterOn()
        if (Build.VERSION.SDK_INT >= 31) requireGranted(Manifest.permission.BLUETOOTH_CONNECT, "Connecting")
        if (!BluetoothAdapter.checkBluetoothAddress(id)) {
            throw IotError("invalidArgument", "\"$rawId\" isn't a Bluetooth address like AA:BB:CC:DD:EE:FF.")
        }
        connections[id]?.let { existing ->
            if (existing.isReady) {
                result.success(existing.connectionMap())
                return
            }
            throw IotError("busy", "Already connecting to $id.")
        }
        val connection = Connection(id, adapter.getRemoteDevice(id))
        connections[id] = connection
        connection.connect(timeoutMs, result)
    }

    private inner class Connection(
        val id: String,
        private val device: BluetoothDevice,
    ) : BluetoothGattCallback() {
        private var gatt: BluetoothGatt? = null
        private var connectResult: SafeResult? = null
        private var connectTimeout: Runnable? = null
        private var pending: Pending? = null
        private val disconnectResults = mutableListOf<SafeResult>()
        private var closed = false
        private var mtu = 23

        /** Connected, with services discovered. */
        var isReady = false
            private set

        private inner class Pending(val kind: String, val key: String?, val result: SafeResult) {
            val timeout = Runnable { failPending(this, "timeout", "$id didn't answer in time.") }
        }

        fun connect(timeoutMs: Int, result: SafeResult) {
            connectResult = result
            val timeout = Runnable {
                failConnect(
                    "timeout",
                    "Couldn't connect to $id within ${timeoutMs / 1000} s. Check that it is on and in range.",
                )
            }
            connectTimeout = timeout
            mainHandler.postDelayed(timeout, timeoutMs.toLong())
            gatt = if (Build.VERSION.SDK_INT >= 26) {
                device.connectGatt(
                    context,
                    false,
                    this,
                    BluetoothDevice.TRANSPORT_LE,
                    BluetoothDevice.PHY_LE_1M_MASK,
                    mainHandler,
                )
            } else {
                device.connectGatt(context, false, this, BluetoothDevice.TRANSPORT_LE)
            }
            if (gatt == null) failConnect("connectionFailed", "Android couldn't start connecting to $id.")
        }

        fun connectionMap(): Map<String, Any?> = mapOf("mtu" to mtu, "services" to servicesList())

        private fun servicesList(): List<Map<String, Any?>> = gatt?.services.orEmpty().map { service ->
            mapOf(
                "uuid" to service.uuid.toString(),
                "characteristics" to service.characteristics.map { characteristic ->
                    mapOf(
                        "uuid" to characteristic.uuid.toString(),
                        "properties" to propertyNames(characteristic.properties),
                    )
                },
            )
        }

        fun handle(method: String, call: MethodCall, result: SafeResult) {
            val gatt = gatt ?: throw IotError("disconnected", "$id isn't connected.")
            when (method) {
                "discoverServices" -> start("discoverServices", null, result) { gatt.discoverServices() }
                "requestMtu" -> start("requestMtu", null, result) { gatt.requestMtu(call.requireInt("mtu")) }
                "readRssi" -> start("readRssi", null, result) { gatt.readRemoteRssi() }
                "read" -> {
                    val characteristic = characteristic(gatt, call)
                    start("read", key(characteristic), result) { gatt.readCharacteristic(characteristic) }
                }
                "write" -> {
                    val characteristic = characteristic(gatt, call)
                    val value = call.argument<ByteArray>("value")
                        ?: throw IotError("invalidArgument", "Missing argument 'value'.")
                    val withResponse = call.optionalBoolean("withResponse", true)
                    start("write", key(characteristic), result) {
                        write(gatt, characteristic, value, withResponse)
                    }
                }
                "setNotify" -> setNotify(
                    gatt,
                    characteristic(gatt, call),
                    call.optionalBoolean("enabled", true),
                    result,
                )
                else -> result.notImplemented()
            }
        }

        fun disconnect(result: SafeResult) {
            if (connectResult != null) {
                failConnect("connectionFailed", "The connection attempt was cancelled.")
                result.success(null)
                return
            }
            disconnectResults += result
            gatt?.disconnect()
            // Some phones never report the disconnection; finish anyway.
            mainHandler.postDelayed({ onDisconnected(BluetoothGatt.GATT_SUCCESS) }, 2000)
        }

        fun close() {
            if (closed) return
            closed = true
            isReady = false
            connectTimeout?.let { mainHandler.removeCallbacks(it) }
            pending?.let { mainHandler.removeCallbacks(it.timeout) }
            pending = null
            if (connections[id] === this) connections.remove(id)
            gatt?.let {
                try {
                    it.disconnect()
                } catch (_: Exception) {
                    // Already disconnected.
                }
                it.close()
            }
            gatt = null
        }

        private fun start(kind: String, key: String?, result: SafeResult, action: () -> Boolean) {
            if (pending != null) throw IotError("busy", "Another operation on $id is still running.")
            val op = Pending(kind, key, result)
            pending = op
            val started = try {
                action()
            } catch (e: Exception) {
                pending = null
                throw e
            }
            if (!started) {
                pending = null
                throw IotError("gattError", "Android refused to start the $kind operation on $id. Try again.")
            }
            mainHandler.postDelayed(op.timeout, OPERATION_TIMEOUT_MS)
        }

        /** Finishes the pending operation if it is a [kind] on [key]. */
        private fun complete(kind: String, key: String?, status: Int, onSuccess: (SafeResult) -> Unit) {
            val op = pending ?: return
            if (op.kind != kind || (key != null && op.key != key)) return
            pending = null
            mainHandler.removeCallbacks(op.timeout)
            if (status == BluetoothGatt.GATT_SUCCESS) {
                onSuccess(op.result)
            } else {
                op.result.error("gattError", "$id rejected the $kind operation (GATT status $status).", status)
            }
        }

        private fun failPending(op: Pending, code: String, message: String) {
            if (pending !== op) return
            pending = null
            mainHandler.removeCallbacks(op.timeout)
            op.result.error(code, message)
        }

        private fun failConnect(code: String, message: String) {
            val result = connectResult ?: return
            connectResult = null
            close()
            result.error(code, message)
        }

        private fun onDisconnected(status: Int) {
            if (closed) return
            val connecting = connectResult
            val wasReady = isReady
            val op = pending
            val waiting = disconnectResults.toList()
            disconnectResults.clear()
            connectResult = null
            close()
            connecting?.error(
                "connectionFailed",
                "Couldn't connect to $id (status $status). Try again: Android often fails a first " +
                    "attempt with status 133.",
                status,
            )
            op?.result?.error("disconnected", "$id disconnected.")
            if (wasReady) events.emit(mapOf("event" to "disconnected", "deviceId" to id))
            waiting.forEach { it.success(null) }
        }

        private fun characteristic(gatt: BluetoothGatt, call: MethodCall): BluetoothGattCharacteristic {
            val serviceUuid = UUID.fromString(call.requireString("service"))
            val characteristicUuid = UUID.fromString(call.requireString("characteristic"))
            val service = gatt.getService(serviceUuid)
                ?: throw IotError("attributeNotFound", "$id has no service $serviceUuid.")
            return service.getCharacteristic(characteristicUuid)
                ?: throw IotError(
                    "attributeNotFound",
                    "Service $serviceUuid on $id has no characteristic $characteristicUuid.",
                )
        }

        private fun key(characteristic: BluetoothGattCharacteristic) =
            "${characteristic.uuid}#${characteristic.instanceId}"

        @Suppress("DEPRECATION")
        private fun write(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            withResponse: Boolean,
        ): Boolean {
            val type = if (withResponse) {
                BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
            } else {
                BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
            }
            return if (Build.VERSION.SDK_INT >= 33) {
                gatt.writeCharacteristic(characteristic, value, type) == BluetoothStatusCodes.SUCCESS
            } else {
                characteristic.writeType = type
                characteristic.value = value
                gatt.writeCharacteristic(characteristic)
            }
        }

        @Suppress("DEPRECATION")
        private fun setNotify(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            enabled: Boolean,
            result: SafeResult,
        ) {
            if (pending != null) throw IotError("busy", "Another operation on $id is still running.")
            if (!gatt.setCharacteristicNotification(characteristic, enabled)) {
                throw IotError(
                    "gattError",
                    "Android refused to turn notifications ${if (enabled) "on" else "off"} for " +
                        "${characteristic.uuid}.",
                )
            }
            val descriptor = characteristic.getDescriptor(CCCD_UUID)
            if (descriptor == null) {
                // Without a configuration descriptor there is nothing to write.
                result.success(null)
                return
            }
            val value = when {
                !enabled -> BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
                characteristic.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0 ->
                    BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                else -> BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
            }
            start("setNotify", key(characteristic), result) {
                if (Build.VERSION.SDK_INT >= 33) {
                    gatt.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS
                } else {
                    descriptor.value = value
                    gatt.writeDescriptor(descriptor)
                }
            }
        }

        private fun emitNotification(characteristic: BluetoothGattCharacteristic, value: ByteArray) =
            runOnMain {
                if (closed) return@runOnMain
                events.emit(
                    mapOf(
                        "event" to "notification",
                        "deviceId" to id,
                        "service" to characteristic.service?.uuid?.toString(),
                        "characteristic" to characteristic.uuid.toString(),
                        "value" to value,
                    ),
                )
            }

        // Callbacks arrive on the main thread from Android 8 (connectGatt with a
        // handler) and on a binder thread before; runOnMain covers both.

        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) = runOnMain {
            if (closed) return@runOnMain
            if (status == BluetoothGatt.GATT_SUCCESS && newState == BluetoothProfile.STATE_CONNECTED) {
                if (connectResult != null && !gatt.discoverServices()) {
                    failConnect("connectionFailed", "Android couldn't discover the services of $id.")
                }
            } else {
                onDisconnected(status)
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) = runOnMain {
            if (closed) return@runOnMain
            val result = connectResult
            if (result == null) {
                complete("discoverServices", null, status) { it.success(servicesList()) }
                return@runOnMain
            }
            if (status != BluetoothGatt.GATT_SUCCESS) {
                failConnect("connectionFailed", "Couldn't discover the services of $id (status $status).")
                return@runOnMain
            }
            connectResult = null
            connectTimeout?.let { mainHandler.removeCallbacks(it) }
            connectTimeout = null
            isReady = true
            result.success(connectionMap())
        }

        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int,
        ) {
            val copy = value.copyOf()
            runOnMain { complete("read", key(characteristic), status) { it.success(copy) } }
        }

        @Deprecated("Called before Android 13.")
        @Suppress("DEPRECATION")
        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            val copy = characteristic.value?.copyOf() ?: ByteArray(0)
            runOnMain { complete("read", key(characteristic), status) { it.success(copy) } }
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) = runOnMain { complete("write", key(characteristic), status) { it.success(null) } }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) = emitNotification(characteristic, value.copyOf())

        @Deprecated("Called before Android 13.")
        @Suppress("DEPRECATION")
        override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) =
            emitNotification(characteristic, characteristic.value?.copyOf() ?: ByteArray(0))

        override fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) =
            runOnMain { complete("setNotify", key(descriptor.characteristic), status) { it.success(null) } }

        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) = runOnMain {
            if (status == BluetoothGatt.GATT_SUCCESS) this.mtu = mtu
            complete("requestMtu", null, status) { it.success(this.mtu) }
        }

        override fun onReadRemoteRssi(gatt: BluetoothGatt, rssi: Int, status: Int) = runOnMain {
            complete("readRssi", null, status) { it.success(rssi) }
        }
    }

    // endregion

    private companion object {
        const val OPERATION_TIMEOUT_MS = 15_000L
    }
}
