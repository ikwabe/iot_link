package com.ikwabe.iot_link

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android side of iot_link.
 *
 * Method calls arrive on the `iot_link` channel as `<area>.<name>`, for
 * example `wifi.connect` or `ble.read`. Errors go back to Dart as codes that match the Dart
 * error enums, such as `joinFailed`.
 */
class IotLinkPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private var channel: MethodChannel? = null
    private var wifiEventChannel: EventChannel? = null
    private var permissions: PermissionHelper? = null
    private var wifi: WifiController? = null
    private var bleEventChannel: EventChannel? = null
    private var ble: BleController? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        val permissionHelper = PermissionHelper(context)
        val wifiEvents = EventEmitter()
        permissions = permissionHelper
        wifi = WifiController(context, permissionHelper, wifiEvents)
        val bleEvents = EventEmitter()
        ble = BleController(context, permissionHelper, bleEvents)
        channel = MethodChannel(binding.binaryMessenger, "iot_link").also {
            it.setMethodCallHandler(this)
        }
        wifiEventChannel = EventChannel(binding.binaryMessenger, "iot_link/wifi_events").also {
            it.setStreamHandler(wifiEvents)
        }
        bleEventChannel = EventChannel(binding.binaryMessenger, "iot_link/ble_events").also {
            it.setStreamHandler(bleEvents)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        wifiEventChannel?.setStreamHandler(null)
        wifiEventChannel = null
        wifi?.dispose()
        wifi = null
        bleEventChannel?.setStreamHandler(null)
        bleEventChannel = null
        ble?.dispose()
        ble = null
        permissions = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val reply = SafeResult(result)
        try {
            val method = call.method
            val wifi = this.wifi
            val ble = this.ble
            when {
                wifi == null || ble == null ->
                    reply.error("failed", "iot_link isn't attached to a Flutter engine.")
                method.startsWith("wifi.") -> wifi.handle(method.removePrefix("wifi."), call, reply)
                method.startsWith("ble.") -> ble.handle(method.removePrefix("ble."), call, reply)
                else -> reply.notImplemented()
            }
        } catch (e: IotError) {
            reply.error(e.code, e.message)
        } catch (e: SecurityException) {
            reply.error("permissionDenied", e.message ?: "A required permission is missing.")
        } catch (e: IllegalArgumentException) {
            reply.error("invalidArgument", e.message ?: "Invalid argument.")
        } catch (e: Exception) {
            reply.error("failed", e.message ?: e.javaClass.simpleName)
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        permissions?.attach(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        permissions?.detach()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        permissions?.attach(binding)
    }

    override fun onDetachedFromActivity() {
        permissions?.detach()
    }
}
