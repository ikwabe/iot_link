import 'dart:convert';

import '../errors.dart';
import 'wifi_models.dart';

final RegExp _bssidPattern = RegExp(r'^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$');

/// Returns [raw] as a lowercase `aa:bb:cc:dd:ee:ff` MAC address, or `null`
/// when it is missing, malformed, or the placeholder Android reports when
/// the real address is hidden.
String? normalizeBssid(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final parts = raw.split(':');
  if (parts.length != 6) return null;
  final padded = parts.map((part) => part.padLeft(2, '0')).join(':');
  if (!_bssidPattern.hasMatch(padded)) return null;
  final bssid = padded.toLowerCase();
  return bssid == '02:00:00:00:00:00' ? null : bssid;
}

/// Checks the arguments of `IotWifi.connectToDevice` before anything is
/// sent to the platform. Throws a [WifiException] with
/// [WifiErrorCode.invalidArgument] when one is wrong.
void validateConnectArguments({
  required String ssid,
  required String? password,
  required WifiSecurity security,
  required String? bssid,
  required Duration timeout,
}) {
  Never invalid(String message) =>
      throw WifiException(WifiErrorCode.invalidArgument, message);

  final ssidBytes = utf8.encode(ssid).length;
  if (ssidBytes == 0) invalid('The SSID is empty.');
  if (ssidBytes > 32) {
    invalid('The SSID is $ssidBytes bytes long; the maximum is 32.');
  }

  if (!security.canConnect) {
    invalid("Can't join ${security.name} networks. Use open, wpa2 or wpa3.");
  }

  if (security == WifiSecurity.open) {
    if (password != null && password.isNotEmpty) {
      invalid('An open network takes no password. Use wpa2 or wpa3 instead.');
    }
  } else {
    if (password == null || password.isEmpty) {
      invalid('A ${security.name} network needs a password.');
    }
    if (password.length < 8 || password.length > 63) {
      invalid(
        'A ${security.name} password must be 8 to 63 characters long; '
        'this one has ${password.length}.',
      );
    }
    if (password.codeUnits.any((unit) => unit < 0x20 || unit > 0x7e)) {
      invalid('A Wi-Fi password may only use printable ASCII characters.');
    }
  }

  if (bssid != null && !_bssidPattern.hasMatch(bssid)) {
    invalid('"$bssid" is not a MAC address like aa:bb:cc:dd:ee:ff.');
  }

  if (timeout < const Duration(seconds: 1)) {
    invalid('The timeout must be at least one second.');
  }
}
