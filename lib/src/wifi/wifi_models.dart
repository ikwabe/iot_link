import 'package:flutter/foundation.dart';

/// How a Wi-Fi network is secured.
enum WifiSecurity {
  /// No password.
  open,

  /// WEP. Seen in scan results only; `iot_link` can't join WEP networks.
  wep,

  /// WPA or WPA2 Personal, secured with a passphrase. Most IoT device
  /// hotspots use this.
  wpa2,

  /// WPA3 Personal (SAE), secured with a passphrase. Needs Android 10 or later.
  wpa3,

  /// WPA/WPA2/WPA3 Enterprise (802.1X). Seen in scan results only.
  enterprise,

  /// The platform didn't say.
  unknown;

  /// Whether `IotWifi.connectToDevice` can join networks with this security.
  bool get canConnect => this == open || this == wpa2 || this == wpa3;

  /// Parses the value sent by the platform. Unknown values become [unknown].
  static WifiSecurity parse(String? value) =>
      values.asNameMap()[value] ?? unknown;
}

/// The Wi-Fi network the phone is on, as far as the platform reveals it.
@immutable
class WifiNetworkInfo {
  /// Creates network information. Every field is optional.
  const WifiNetworkInfo({this.ssid, this.bssid, this.ipAddress, this.gateway});

  /// The network name. `null` when the phone isn't on Wi-Fi, or when the app
  /// may not read it (see `IotWifi.requestPermission`).
  final String? ssid;

  /// The access point's MAC address in lowercase `aa:bb:cc:dd:ee:ff` form.
  /// `null` when unknown or hidden by the platform.
  final String? bssid;

  /// The phone's IPv4 address on this network.
  final String? ipAddress;

  /// The network's IPv4 gateway. On a device's own hotspot this is usually
  /// the device itself. Android only; always `null` on iOS.
  final String? gateway;

  /// Whether the phone appears to be on a Wi-Fi network.
  bool get isConnected => ssid != null || ipAddress != null;

  @override
  bool operator ==(Object other) =>
      other is WifiNetworkInfo &&
      other.ssid == ssid &&
      other.bssid == bssid &&
      other.ipAddress == ipAddress &&
      other.gateway == gateway;

  @override
  int get hashCode => Object.hash(ssid, bssid, ipAddress, gateway);

  @override
  String toString() =>
      'WifiNetworkInfo(ssid: $ssid, bssid: $bssid, ipAddress: $ipAddress, '
      'gateway: $gateway)';
}

/// A network found by `IotWifi.scan`.
@immutable
class WifiScanResult {
  /// Creates a scan result.
  const WifiScanResult({
    required this.ssid,
    required this.bssid,
    required this.rssi,
    required this.frequency,
    required this.security,
  });

  /// The network name. Empty for hidden networks.
  final String ssid;

  /// The access point's MAC address in lowercase `aa:bb:cc:dd:ee:ff` form.
  final String bssid;

  /// Signal strength in dBm. Closer to zero is stronger; -50 is excellent,
  /// -80 is weak.
  final int rssi;

  /// The channel's centre frequency in MHz, for example 2437.
  final int frequency;

  /// How the network is secured.
  final WifiSecurity security;

  /// Whether the network hides its name.
  bool get isHidden => ssid.isEmpty;

  /// Whether the network is on the 2.4 GHz band, which most IoT devices use.
  bool get is24GHz => frequency >= 2400 && frequency < 2500;

  @override
  bool operator ==(Object other) =>
      other is WifiScanResult &&
      other.ssid == ssid &&
      other.bssid == bssid &&
      other.rssi == rssi &&
      other.frequency == frequency &&
      other.security == security;

  @override
  int get hashCode => Object.hash(ssid, bssid, rssi, frequency, security);

  @override
  String toString() =>
      'WifiScanResult(ssid: $ssid, bssid: $bssid, rssi: $rssi, '
      'frequency: $frequency, security: ${security.name})';
}

/// What the platform reports after joining a device's network.
///
/// Apps get this information from `DeviceWifiSession`; this class is for
/// platform implementations.
@immutable
class WifiSessionData {
  /// Creates session data.
  const WifiSessionData({
    required this.id,
    required this.ssid,
    this.bssid,
    this.ipAddress,
    this.gateway,
  });

  /// Identifies the session in later calls and events.
  final int id;

  /// The joined network's name.
  final String ssid;

  /// The access point's MAC address, if known.
  final String? bssid;

  /// The phone's IPv4 address on the device's network, if known.
  final String? ipAddress;

  /// The network's IPv4 gateway, if known (Android only).
  final String? gateway;
}

/// Why a `DeviceWifiSession` ended.
enum WifiSessionEndReason {
  /// The app called `DeviceWifiSession.release`.
  released,

  /// The phone lost the connection to the device's network.
  lost,
}
