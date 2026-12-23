package com.ikwabe.iot_link

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry

/** Checks and requests runtime permissions through the current activity. */
internal class PermissionHelper(private val context: Context) :
    PluginRegistry.RequestPermissionsResultListener {

    private class PendingRequest(val permissions: List<String>, val callback: (String) -> Unit)

    private var binding: ActivityPluginBinding? = null
    private var pending: PendingRequest? = null
    private val packageInfo: PackageInfo by lazy { readPackageInfo() }
    private val declared: Set<String> by lazy { packageInfo.requestedPermissions?.toSet() ?: emptySet() }

    fun attach(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    fun detach() {
        binding?.removeRequestPermissionsResultListener(this)
        binding = null
    }

    fun isGranted(permission: String): Boolean =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun isDeclared(permission: String): Boolean = permission in declared

    /**
     * Whether the app declares [permission] with
     * `android:usesPermissionFlags="neverForLocation"` (Android 12+).
     */
    fun isNeverForLocation(permission: String): Boolean {
        if (Build.VERSION.SDK_INT < 31) return false
        val names = packageInfo.requestedPermissions ?: return false
        val flags = packageInfo.requestedPermissionsFlags ?: return false
        val index = names.indexOf(permission)
        return index in flags.indices &&
            flags[index] and PackageInfo.REQUESTED_PERMISSION_NEVER_FOR_LOCATION != 0
    }

    /** Returns `granted` when every permission is granted, else `denied`. */
    fun check(permissions: List<String>): String =
        if (permissions.all(::isGranted)) GRANTED else DENIED

    /**
     * Shows the system prompt for any of [permissions] not yet granted and
     * reports `granted`, `denied` or `permanentlyDenied` to [callback].
     */
    fun request(permissions: List<String>, callback: (String) -> Unit) {
        val undeclared = permissions.filterNot(::isDeclared)
        if (undeclared.isNotEmpty()) {
            throw IotError(
                "permissionNotDeclared",
                "Add " + undeclared.joinToString(", ") { "<uses-permission android:name=\"$it\" />" } +
                    " to your app's AndroidManifest.xml.",
            )
        }
        val missing = permissions.filterNot(::isGranted)
        if (missing.isEmpty()) {
            callback(GRANTED)
            return
        }
        val activity = binding?.activity
            ?: throw IotError("failed", "Permissions can only be requested while the app is in the foreground.")
        if (pending != null) throw IotError("busy", "Another permission request is already showing.")
        pending = PendingRequest(missing, callback)
        activity.requestPermissions(missing.toTypedArray(), REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val request = pending ?: return true
        pending = null
        val denied = request.permissions.filterNot(::isGranted)
        val activity = binding?.activity
        val status = when {
            denied.isEmpty() -> GRANTED
            // After a denial, Android stops prompting once the rationale flag is off.
            activity != null && denied.any { !activity.shouldShowRequestPermissionRationale(it) } ->
                PERMANENTLY_DENIED
            else -> DENIED
        }
        request.callback(status)
        return true
    }

    private fun readPackageInfo(): PackageInfo {
        val manager = context.packageManager
        return if (Build.VERSION.SDK_INT >= 33) {
            manager.getPackageInfo(
                context.packageName,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            manager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        }
    }

    companion object {
        const val GRANTED = "granted"
        const val DENIED = "denied"
        const val PERMANENTLY_DENIED = "permanentlyDenied"
        private const val REQUEST_CODE = 0x1E7
    }
}
