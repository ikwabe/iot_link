package com.ikwabe.iot_link

import android.content.Context
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/** An error reported to Dart as a `PlatformException` with [code]. */
internal class IotError(val code: String, override val message: String) : Exception(message)

internal val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }

internal fun runOnMain(block: () -> Unit) {
    if (Looper.myLooper() == Looper.getMainLooper()) block() else mainHandler.post(block)
}

/** Wraps a method result so it is answered once, on the main thread. */
internal class SafeResult(private val delegate: MethodChannel.Result) {
    private val replied = AtomicBoolean(false)

    fun success(value: Any?) {
        if (replied.compareAndSet(false, true)) runOnMain { delegate.success(value) }
    }

    fun error(code: String, message: String?, details: Any? = null) {
        if (replied.compareAndSet(false, true)) runOnMain { delegate.error(code, message, details) }
    }

    fun notImplemented() {
        if (replied.compareAndSet(false, true)) runOnMain { delegate.notImplemented() }
    }
}

/** Sends events to Dart through an event channel, on the main thread. */
internal class EventEmitter : EventChannel.StreamHandler {
    @Volatile
    private var sink: EventChannel.EventSink? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    fun emit(event: Any?) = runOnMain { sink?.success(event) }
}

internal fun MethodCall.requireString(key: String): String =
    argument<String>(key) ?: throw IotError("invalidArgument", "Missing argument '$key'.")

internal fun MethodCall.optionalString(key: String): String? = argument<String>(key)

internal fun MethodCall.requireInt(key: String): Int =
    argument<Number>(key)?.toInt() ?: throw IotError("invalidArgument", "Missing argument '$key'.")

internal fun MethodCall.optionalBoolean(key: String, default: Boolean): Boolean =
    argument<Boolean>(key) ?: default

/** Whether location services are on. Android needs them to share scan results. */
internal fun isLocationServiceEnabled(context: Context): Boolean {
    val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    return if (Build.VERSION.SDK_INT >= 28) {
        manager.isLocationEnabled
    } else {
        manager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
            manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
    }
}
