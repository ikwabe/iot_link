package com.ikwabe.iot_link

import android.Manifest
import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.MacAddress
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.SupplicantState
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import java.net.Inet4Address

/**
 * Joins device hotspots, routes the app's traffic to them, scans, and reports
 * the phone's Wi-Fi state.
 *
 * Android 10+ joins with [WifiNetworkSpecifier], which asks the user to approve
 * the device and keeps the connection only while the app holds the request.
 * Older versions add a saved network and switch to it.
 *
 * Everything here runs on the main thread.
 */
@SuppressLint("MissingPermission")
internal class WifiController(
    private val context: Context,
    private val permissions: PermissionHelper,
    private val events: EventEmitter,
) {
    private val wifiManager =
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val connectivity =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    private var nextSessionId = 1
    private var session: Session? = null
    private var attempt: ConnectAttempt? = null
    private var scan: ScanAttempt? = null

    private class ConnectRequest(
        val ssid: String,
        val password: String?,
        val security: String,
        val bssid: String?,
        val timeoutMs: Int,
        val routeTraffic: Boolean,
    )

    private class ConnectAttempt(val id: Int, val request: ConnectRequest, val result: SafeResult) {
        val startedAt = SystemClock.elapsedRealtime()
        var settled = false
        var callback: ConnectivityManager.NetworkCallback? = null
        var network: Network? = null
        var wifiInfo: WifiInfo? = null
        var linkProperties: LinkProperties? = null
        var legacyNetworkId = -1
        var addedByUs = false
    }

    private class Session(
        val id: Int,
        val ssid: String,
        val network: Network,
        val callback: ConnectivityManager.NetworkCallback,
        val bound: Boolean,
        val legacyNetworkId: Int,
        val addedByUs: Boolean,
    ) {
        var wifiInfo: WifiInfo? = null
        var linkProperties: LinkProperties? = null
    }

    private class ScanAttempt(val result: SafeResult) {
        lateinit var receiver: BroadcastReceiver
        lateinit var timeout: Runnable
    }

    fun handle(method: String, call: MethodCall, result: SafeResult) {
        when (method) {
            "checkPermission" -> result.success(permissions.check(wifiPermissions()))
            "requestPermission" -> permissions.request(wifiPermissions()) { result.success(it) }
            "isLocationServiceEnabled" -> result.success(isLocationServiceEnabled())
            "isEnabled" -> result.success(wifiManager.isWifiEnabled)
            "openSettings" -> {
                context.startActivity(
                    Intent(Settings.ACTION_WIFI_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                result.success(null)
            }
            "currentNetwork" -> result.success(currentNetwork())
            "scan" -> startScan(call.requireInt("timeoutMs"), result)
            "connect" -> connect(parseConnectRequest(call), result)
            "release" -> {
                release(call.requireInt("sessionId"), call.optionalBoolean("forget", true))
                result.success(null)
            }
            "forget" -> {
                forget(call.requireString("ssid"))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Ends everything when the plugin is detached from its engine. */
    fun dispose() {
        attempt?.let {
            abandonAttempt(it, "failed", "The plugin was detached before the connection finished.")
        }
        scan?.let { finishScan(it) }
        session?.let { endSession(it, lost = false, forget = true) }
    }

    // region Permissions

    private fun wifiPermissions(): List<String> {
        // Android 12+ ignores a request for precise location that doesn't also
        // ask for approximate location. Granting precise grants both.
        val list = mutableListOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        )
        if (Build.VERSION.SDK_INT >= 33 &&
            permissions.isDeclared(Manifest.permission.NEARBY_WIFI_DEVICES)
        ) {
            list += Manifest.permission.NEARBY_WIFI_DEVICES
        }
        return list
    }

    private fun isLocationServiceEnabled(): Boolean {
        val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        return if (Build.VERSION.SDK_INT >= 28) {
            manager.isLocationEnabled
        } else {
            manager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        }
    }

    // endregion

    // region Connecting

    private fun parseConnectRequest(call: MethodCall): ConnectRequest {
        val security = call.optionalString("security") ?: "wpa2"
        if (security !in setOf("open", "wpa2", "wpa3")) {
            throw IotError("invalidArgument", "Unsupported security type '$security'.")
        }
        val password = call.optionalString("password")
        if (security != "open" && password.isNullOrEmpty()) {
            throw IotError("invalidArgument", "A $security network needs a password.")
        }
        return ConnectRequest(
            ssid = call.requireString("ssid"),
            password = password,
            security = security,
            bssid = call.optionalString("bssid"),
            timeoutMs = call.requireInt("timeoutMs").coerceAtLeast(1000),
            routeTraffic = call.optionalBoolean("routeTraffic", true),
        )
    }

    private fun connect(request: ConnectRequest, result: SafeResult) {
        if (attempt != null) throw IotError("busy", "Another connection attempt is already running.")
        session?.let { endSession(it, lost = false, forget = true) }
        val attempt = ConnectAttempt(nextSessionId++, request, result)
        if (Build.VERSION.SDK_INT >= 29) connectWithSpecifier(attempt) else connectLegacy(attempt)
    }

    @TargetApi(29)
    private fun connectWithSpecifier(attempt: ConnectAttempt) {
        val request = attempt.request
        val specifier = WifiNetworkSpecifier.Builder().setSsid(request.ssid).apply {
            when (request.security) {
                "wpa2" -> setWpa2Passphrase(request.password!!)
                "wpa3" -> setWpa3Passphrase(request.password!!)
            }
            request.bssid?.let { setBssid(MacAddress.fromString(it)) }
        }.build()
        val networkRequest = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(specifier)
            .build()
        val callback = if (Build.VERSION.SDK_INT >= 31) {
            SpecifierCallback(attempt, ConnectivityManager.NetworkCallback.FLAG_INCLUDE_LOCATION_INFO)
        } else {
            SpecifierCallback(attempt)
        }
        attempt.callback = callback
        this.attempt = attempt
        try {
            // Callbacks arrive on the main thread, in order.
            connectivity.requestNetwork(networkRequest, callback, mainHandler, request.timeoutMs)
        } catch (e: RuntimeException) {
            this.attempt = null
            throw if (e is SecurityException) {
                IotError("permissionDenied", e.message ?: "Android refused the connection request.")
            } else {
                IotError("failed", "Android refused to join \"${request.ssid}\": ${e.message}")
            }
        }
    }

    @TargetApi(29)
    private inner class SpecifierCallback : ConnectivityManager.NetworkCallback {
        private val attempt: ConnectAttempt

        constructor(attempt: ConnectAttempt) : super() {
            this.attempt = attempt
        }

        @TargetApi(31)
        constructor(attempt: ConnectAttempt, flags: Int) : super(flags) {
            this.attempt = attempt
        }

        override fun onAvailable(network: Network) {
            if (attempt.settled) return
            attempt.network = network
            // The capability and link callbacks for this network follow in the
            // same dispatch, so finish once they have been delivered.
            mainHandler.post { completeSpecifier(attempt) }
        }

        override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
            val info = networkCapabilities.transportInfo as? WifiInfo ?: return
            if (!attempt.settled) attempt.wifiInfo = info
            sessionFor(network, this)?.wifiInfo = info
        }

        override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
            if (!attempt.settled) attempt.linkProperties = linkProperties
            sessionFor(network, this)?.linkProperties = linkProperties
        }

        override fun onUnavailable() {
            if (attempt.settled) return
            // Android has already released the request; only report the outcome.
            settle(attempt)
            val ssid = attempt.request.ssid
            val elapsed = SystemClock.elapsedRealtime() - attempt.startedAt
            if (elapsed >= attempt.request.timeoutMs - 1000) {
                attempt.result.error(
                    "timeout",
                    "Couldn't find or join \"$ssid\" within ${attempt.request.timeoutMs / 1000} s. " +
                        "Check that the device is on and in range.",
                )
            } else {
                attempt.result.error(
                    "joinFailed",
                    "Couldn't join \"$ssid\". The network wasn't found, the password was wrong, " +
                        "or the request was cancelled.",
                )
            }
        }

        override fun onLost(network: Network) {
            val current = sessionFor(network, this)
            if (current != null) {
                endSession(current, lost = true, forget = false)
            } else if (!attempt.settled && attempt.network == network) {
                abandonAttempt(
                    attempt,
                    "joinFailed",
                    "The connection to \"${attempt.request.ssid}\" dropped right after joining.",
                )
            }
        }
    }

    private fun completeSpecifier(attempt: ConnectAttempt) {
        if (attempt.settled) return
        val network = attempt.network ?: return
        val callback = attempt.callback ?: return
        val request = attempt.request
        settle(attempt)
        val bound = request.routeTraffic && connectivity.bindProcessToNetwork(network)
        if (request.routeTraffic && !bound) {
            unregisterQuietly(callback)
            attempt.result.error(
                "failed",
                "Joined \"${request.ssid}\" but couldn't route the app's traffic to it.",
            )
            return
        }
        val session = Session(attempt.id, request.ssid, network, callback, bound, -1, false)
        session.wifiInfo = attempt.wifiInfo
        session.linkProperties = attempt.linkProperties ?: connectivity.getLinkProperties(network)
        this.session = session
        attempt.result.success(sessionMap(session))
    }

    @Suppress("DEPRECATION")
    private fun connectLegacy(attempt: ConnectAttempt) {
        val request = attempt.request
        if (request.security == "wpa3") {
            throw IotError("invalidArgument", "Joining WPA3 networks needs Android 10 or later.")
        }
        if (!wifiManager.isWifiEnabled) throw IotError("wifiDisabled", "Wi-Fi is turned off.")
        val quoted = "\"${request.ssid}\""
        val config = WifiConfiguration().apply {
            SSID = quoted
            request.bssid?.let { BSSID = it }
            if (request.security == "open") {
                allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
            } else {
                allowedKeyManagement.set(WifiConfiguration.KeyMgmt.WPA_PSK)
                preSharedKey = "\"${request.password}\""
            }
        }
        var networkId = wifiManager.addNetwork(config)
        var addedByUs = true
        if (networkId == -1) {
            // Saved earlier by the user or another app, which Android won't let us replace.
            addedByUs = false
            networkId = try {
                wifiManager.configuredNetworks?.firstOrNull { it.SSID == quoted }?.networkId ?: -1
            } catch (_: SecurityException) {
                -1
            }
        }
        if (networkId == -1) {
            throw IotError("joinFailed", "Android didn't accept the network \"${request.ssid}\".")
        }
        if (!wifiManager.enableNetwork(networkId, true)) {
            if (addedByUs) wifiManager.removeNetwork(networkId)
            throw IotError("joinFailed", "Android couldn't switch to \"${request.ssid}\".")
        }
        wifiManager.reconnect()
        attempt.legacyNetworkId = networkId
        attempt.addedByUs = addedByUs
        this.attempt = attempt
        pollLegacy(attempt)
    }

    @Suppress("DEPRECATION")
    private fun pollLegacy(attempt: ConnectAttempt) {
        if (attempt.settled) return
        val info: WifiInfo? = wifiManager.connectionInfo
        val onTarget = info != null &&
            info.supplicantState == SupplicantState.COMPLETED &&
            (info.networkId == attempt.legacyNetworkId || normalizeSsid(info.ssid) == attempt.request.ssid)
        if (onTarget) {
            val network = findWifiNetwork()
            val linkProperties = network?.let { connectivity.getLinkProperties(it) }
            if (network != null && ipv4Address(linkProperties) != null) {
                completeLegacy(attempt, network, linkProperties, info)
                return
            }
        }
        if (SystemClock.elapsedRealtime() - attempt.startedAt >= attempt.request.timeoutMs) {
            abandonAttempt(
                attempt,
                "timeout",
                "Couldn't join \"${attempt.request.ssid}\" within ${attempt.request.timeoutMs / 1000} s. " +
                    "Check the password and that the device is in range.",
            )
            return
        }
        mainHandler.postDelayed({ pollLegacy(attempt) }, 500)
    }

    private fun completeLegacy(
        attempt: ConnectAttempt,
        network: Network,
        linkProperties: LinkProperties?,
        info: WifiInfo?,
    ) {
        val request = attempt.request
        settle(attempt)
        val bound = request.routeTraffic && connectivity.bindProcessToNetwork(network)
        if (request.routeTraffic && !bound) {
            forgetLegacyNetwork(attempt.legacyNetworkId, attempt.addedByUs)
            attempt.result.error(
                "failed",
                "Joined \"${request.ssid}\" but couldn't route the app's traffic to it.",
            )
            return
        }
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onLost(network: Network) {
                val callback = this
                runOnMain {
                    session?.takeIf { it.callback === callback && it.network == network }?.let {
                        endSession(it, lost = true, forget = true)
                    }
                }
            }
        }
        val session = Session(
            attempt.id,
            request.ssid,
            network,
            callback,
            bound,
            attempt.legacyNetworkId,
            attempt.addedByUs,
        )
        session.linkProperties = linkProperties
        session.wifiInfo = info
        this.session = session
        connectivity.registerNetworkCallback(
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build(),
            callback,
        )
        attempt.result.success(sessionMap(session))
    }

    private fun settle(attempt: ConnectAttempt) {
        attempt.settled = true
        if (this.attempt === attempt) this.attempt = null
    }

    private fun abandonAttempt(attempt: ConnectAttempt, code: String, message: String) {
        if (attempt.settled) return
        settle(attempt)
        attempt.callback?.let { unregisterQuietly(it) }
        forgetLegacyNetwork(attempt.legacyNetworkId, attempt.addedByUs)
        attempt.result.error(code, message)
    }

    // endregion

    // region Sessions

    private fun release(sessionId: Int, forget: Boolean) {
        session?.takeIf { it.id == sessionId }?.let { endSession(it, lost = false, forget = forget) }
    }

    @Suppress("DEPRECATION")
    private fun forget(ssid: String) {
        session?.takeIf { it.ssid == ssid }?.let { endSession(it, lost = false, forget = true) }
        // Android 10+ connections end with the request, so nothing is saved.
        if (Build.VERSION.SDK_INT >= 29) return
        val quoted = "\"$ssid\""
        try {
            wifiManager.configuredNetworks
                ?.filter { it.SSID == quoted }
                ?.forEach { wifiManager.removeNetwork(it.networkId) }
        } catch (_: SecurityException) {
            // Networks saved by others can't be removed; nothing to clean up.
        }
    }

    private fun endSession(session: Session, lost: Boolean, forget: Boolean) {
        if (this.session !== session) return
        this.session = null
        if (session.bound && connectivity.boundNetworkForProcess == session.network) {
            connectivity.bindProcessToNetwork(null)
        }
        unregisterQuietly(session.callback)
        if (forget) forgetLegacyNetwork(session.legacyNetworkId, session.addedByUs)
        if (lost) events.emit(mapOf("event" to "sessionLost", "sessionId" to session.id))
    }

    @Suppress("DEPRECATION")
    private fun forgetLegacyNetwork(networkId: Int, addedByUs: Boolean) {
        if (networkId == -1 || !addedByUs) return
        wifiManager.removeNetwork(networkId)
        wifiManager.reconnect()
    }

    private fun sessionFor(network: Network, callback: ConnectivityManager.NetworkCallback): Session? =
        session?.takeIf { it.network == network && it.callback === callback }

    private fun unregisterQuietly(callback: ConnectivityManager.NetworkCallback) {
        try {
            connectivity.unregisterNetworkCallback(callback)
        } catch (_: IllegalArgumentException) {
            // Already unregistered.
        }
    }

    @Suppress("DEPRECATION")
    private fun sessionMap(session: Session): Map<String, Any?> {
        // Before Android 12 the device network is the phone's only Wi-Fi network,
        // so connectionInfo describes it.
        val info = session.wifiInfo ?: if (Build.VERSION.SDK_INT < 31) wifiManager.connectionInfo else null
        val linkProperties = session.linkProperties ?: connectivity.getLinkProperties(session.network)
        return mapOf(
            "sessionId" to session.id,
            "ssid" to (normalizeSsid(info?.ssid) ?: session.ssid),
            "bssid" to normalizeBssid(info?.bssid),
            "ipAddress" to ipv4Address(linkProperties),
            "gateway" to gatewayAddress(linkProperties, useDhcpInfo = Build.VERSION.SDK_INT < 31),
        )
    }

    // endregion

    // region Network info

    @Suppress("DEPRECATION")
    private fun currentNetwork(): Map<String, Any?> {
        val current = session
        val network = current?.network ?: findWifiNetwork()
            ?: return mapOf("ssid" to null, "bssid" to null, "ipAddress" to null, "gateway" to null)
        val linkProperties = current?.linkProperties ?: connectivity.getLinkProperties(network)
        // From Android 12 a device network can sit beside the main Wi-Fi, and
        // connectionInfo describes the main one. Prefer what the session saw.
        val mainWifiIsDevice = current == null || Build.VERSION.SDK_INT < 31
        val info = current?.wifiInfo ?: if (mainWifiIsDevice) wifiManager.connectionInfo else null
        return mapOf(
            "ssid" to (normalizeSsid(info?.ssid) ?: current?.ssid),
            "bssid" to normalizeBssid(info?.bssid),
            "ipAddress" to ipv4Address(linkProperties),
            "gateway" to gatewayAddress(linkProperties, useDhcpInfo = mainWifiIsDevice),
        )
    }

    @Suppress("DEPRECATION")
    private fun findWifiNetwork(): Network? {
        fun isWifi(network: Network) =
            connectivity.getNetworkCapabilities(network)
                ?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        connectivity.activeNetwork?.takeIf(::isWifi)?.let { return it }
        return connectivity.allNetworks.firstOrNull(::isWifi)
    }

    private fun ipv4Address(linkProperties: LinkProperties?): String? =
        linkProperties?.linkAddresses
            ?.firstOrNull { it.address is Inet4Address }
            ?.address
            ?.hostAddress

    @Suppress("DEPRECATION")
    private fun gatewayAddress(linkProperties: LinkProperties?, useDhcpInfo: Boolean): String? {
        val viaRoute = linkProperties?.routes?.firstNotNullOfOrNull { route ->
            if (!route.isDefaultRoute) null
            else (route.gateway as? Inet4Address)?.takeUnless { it.isAnyLocalAddress }
        }
        if (viaRoute != null) return viaRoute.hostAddress
        if (Build.VERSION.SDK_INT >= 30) {
            linkProperties?.dhcpServerAddress?.hostAddress?.let { return it }
        }
        if (useDhcpInfo) {
            val gateway = wifiManager.dhcpInfo?.gateway ?: 0
            if (gateway != 0) return ipv4FromLittleEndian(gateway)
        }
        return null
    }

    // endregion

    // region Scanning

    @Suppress("DEPRECATION")
    private fun startScan(timeoutMs: Int, result: SafeResult) {
        val nearby = Build.VERSION.SDK_INT >= 33 &&
            permissions.isGranted(Manifest.permission.NEARBY_WIFI_DEVICES)
        val location = permissions.isGranted(Manifest.permission.ACCESS_FINE_LOCATION)
        if (!nearby && !location) {
            throw IotError(
                "permissionDenied",
                "Scanning needs the location permission (or NEARBY_WIFI_DEVICES on Android 13+). " +
                    "Call requestPermission() first.",
            )
        }
        if (!wifiManager.isWifiEnabled) throw IotError("wifiDisabled", "Wi-Fi is turned off.")
        if (!nearby && !isLocationServiceEnabled()) {
            throw IotError("locationServiceDisabled", "Turn on location services to scan for Wi-Fi networks.")
        }
        if (scan != null) throw IotError("busy", "A scan is already running.")

        val attempt = ScanAttempt(result)
        attempt.receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = finishScan(attempt)
        }
        attempt.timeout = Runnable { finishScan(attempt) }
        scan = attempt
        val filter = IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(attempt.receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(attempt.receiver, filter)
        }
        val started = try {
            wifiManager.startScan()
        } catch (_: SecurityException) {
            false
        }
        if (!started) {
            // Android throttles scans; answer with the latest results instead.
            finishScan(attempt)
            return
        }
        mainHandler.postDelayed(attempt.timeout, timeoutMs.toLong())
    }

    @Suppress("DEPRECATION")
    private fun finishScan(attempt: ScanAttempt) {
        if (scan !== attempt) return
        scan = null
        mainHandler.removeCallbacks(attempt.timeout)
        try {
            context.unregisterReceiver(attempt.receiver)
        } catch (_: IllegalArgumentException) {
            // Not registered.
        }
        val results = try {
            wifiManager.scanResults ?: emptyList()
        } catch (e: SecurityException) {
            attempt.result.error("permissionDenied", "Android refused to share scan results: ${e.message}")
            return
        }
        attempt.result.success(
            results.map {
                mapOf(
                    "ssid" to (it.SSID ?: ""),
                    "bssid" to it.BSSID,
                    "rssi" to it.level,
                    "frequency" to it.frequency,
                    "security" to securityFromCapabilities(it.capabilities),
                )
            },
        )
    }

    // endregion
}
