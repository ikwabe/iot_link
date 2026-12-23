package com.ikwabe.iot_link

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

internal class WifiUtilsTest {
    @Test
    fun normalizeSsid_stripsQuotes() {
        assertEquals("Device-1234", normalizeSsid("\"Device-1234\""))
    }

    @Test
    fun normalizeSsid_keepsUnquotedNames() {
        // Android reports SSIDs that aren't valid UTF-8 as unquoted hex.
        assertEquals("0x4142", normalizeSsid("0x4142"))
    }

    @Test
    fun normalizeSsid_returnsNullForUnknown() {
        assertNull(normalizeSsid("<unknown ssid>"))
        assertNull(normalizeSsid(""))
        assertNull(normalizeSsid(null))
        assertNull(normalizeSsid("\"\""))
    }

    @Test
    fun normalizeBssid_hidesPlaceholder() {
        assertNull(normalizeBssid("02:00:00:00:00:00"))
        assertEquals("aa:bb:cc:dd:ee:ff", normalizeBssid("AA:BB:CC:DD:EE:FF"))
    }

    @Test
    fun securityFromCapabilities_mapsCommonStrings() {
        assertEquals("wpa2", securityFromCapabilities("[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS]"))
        assertEquals("wpa2", securityFromCapabilities("[WPA-PSK-TKIP][ESS]"))
        assertEquals("wpa2", securityFromCapabilities("[RSN-PSK+SAE-CCMP][ESS]"))
        assertEquals("wpa3", securityFromCapabilities("[RSN-SAE-CCMP][ESS][MFPR]"))
        assertEquals("enterprise", securityFromCapabilities("[WPA2-EAP/SHA1-CCMP][ESS]"))
        assertEquals("wep", securityFromCapabilities("[WEP][ESS]"))
        assertEquals("open", securityFromCapabilities("[ESS]"))
        assertEquals("unknown", securityFromCapabilities(null))
    }

    @Test
    fun ipv4FromLittleEndian_formatsDhcpInfoValues() {
        // 192.168.127.1 stored little-endian, as DhcpInfo.gateway does.
        val value = (1 shl 24) or (127 shl 16) or (168 shl 8) or 192
        assertEquals("192.168.127.1", ipv4FromLittleEndian(value))
        // 255.255.255.255 has the sign bit set.
        assertEquals("255.255.255.255", ipv4FromLittleEndian(-1))
    }
}
