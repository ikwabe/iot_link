package com.ikwabe.iot_link

/** Strips the quotes Android puts around SSIDs; `null` when it is unknown. */
internal fun normalizeSsid(raw: String?): String? {
    if (raw.isNullOrEmpty() || raw == "<unknown ssid>") return null
    return if (raw.length >= 2 && raw.startsWith("\"") && raw.endsWith("\"")) {
        raw.substring(1, raw.length - 1).ifEmpty { null }
    } else {
        raw
    }
}

/** Returns the BSSID, or `null` when Android hides it behind a placeholder. */
internal fun normalizeBssid(raw: String?): String? =
    if (raw.isNullOrEmpty() || raw == "02:00:00:00:00:00") null else raw.lowercase()

/**
 * Maps a scan result's capabilities string, such as
 * `[WPA2-PSK-CCMP][RSN-PSK+SAE-CCMP][ESS]`, to the security names Dart uses.
 * Transition networks that accept WPA2 passwords count as `wpa2`.
 */
internal fun securityFromCapabilities(capabilities: String?): String {
    val value = capabilities?.uppercase() ?: return "unknown"
    return when {
        value.contains("EAP") -> "enterprise"
        value.contains("PSK") -> "wpa2"
        value.contains("SAE") -> "wpa3"
        value.contains("WPA") -> "wpa2"
        value.contains("WEP") -> "wep"
        else -> "open"
    }
}

/** Formats an IPv4 address stored little-endian in an int, as `DhcpInfo` does. */
internal fun ipv4FromLittleEndian(value: Int): String =
    listOf(value and 0xff, value shr 8 and 0xff, value shr 16 and 0xff, value ushr 24 and 0xff)
        .joinToString(".")
