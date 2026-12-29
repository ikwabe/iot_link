import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:iot_link/iot_link_platform_interface.dart';
import 'package:iot_link/src/errors.dart';
import 'package:iot_link/src/permission_status.dart';
import 'wifi_models.dart';
import 'wifi_utils.dart';

/// Joins IoT devices' Wi-Fi hotspots and reads the phone's Wi-Fi state.
///
/// Many devices are set up by joining a hotspot they broadcast themselves
/// (often called SoftAP mode) and then talking to them over HTTP:
///
/// ```dart
/// final session = await IotWifi.instance.connectToDevice(
///   ssid: 'Device-1234',
///   password: 'device-password',
/// );
/// try {
///   final device = DeviceHttpClient(host: '192.168.4.1');
///   final response = await device.get('/status');
///   print(response.json());
/// } finally {
///   await session.release();
/// }
/// ```
///
/// Use the single [instance].
class IotWifi {
  IotWifi._();

  /// The shared instance.
  static final IotWifi instance = IotWifi._();

  IotLinkPlatform get _platform => IotLinkPlatform.instance;

  DeviceWifiSession? _activeSession;
  bool _connecting = false;
  StreamSubscription<int>? _lostSubscription;
  final Set<int> _lostBeforeKnown = <int>{};

  /// Whether this platform can scan for networks with [scan]. True on
  /// Android only: iOS has no API for listing nearby networks.
  bool get canScan =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Whether this platform can report if Wi-Fi is on with [isWifiEnabled].
  /// True on Android only.
  bool get canCheckWifiEnabled => canScan;

  /// The session from the last successful [connectToDevice], until it is
  /// released or lost.
  DeviceWifiSession? get activeSession => _activeSession;

  /// Reports whether the permissions for reading Wi-Fi details are granted.
  ///
  /// On Android that is precise location, plus `NEARBY_WIFI_DEVICES` on
  /// Android 13 and later when the app declares it. On iOS it is location
  /// ("When In Use").
  Future<IotPermissionStatus> checkPermission() =>
      _platform.checkWifiPermission();

  /// Asks the user for the permissions for reading Wi-Fi details, showing the
  /// system prompt if needed.
  ///
  /// The platforms need these permissions to reveal network names (SSIDs)
  /// and to scan. Joining a device with [connectToDevice] doesn't need them.
  ///
  /// Throws a [WifiException] with [WifiErrorCode.permissionNotDeclared] when
  /// the permission is missing from the app's `AndroidManifest.xml` or
  /// `Info.plist`.
  Future<IotPermissionStatus> requestPermission() =>
      _platform.requestWifiPermission();

  /// Reports whether location services are on. Android needs them on to
  /// scan and to read the current network's name.
  Future<bool> isLocationServiceEnabled() =>
      _platform.isLocationServiceEnabled();

  /// Reports whether Wi-Fi is turned on.
  ///
  /// Android only (see [canCheckWifiEnabled]); throws a [WifiException] with
  /// [WifiErrorCode.unsupported] on iOS.
  Future<bool> isWifiEnabled() => _platform.isWifiEnabled();

  /// Opens the Wi-Fi settings on Android. iOS doesn't let apps open its Wi-Fi
  /// settings directly, so this opens the app's own settings page there.
  Future<void> openWifiSettings() => _platform.openWifiSettings();

  /// Describes the Wi-Fi network the phone is on.
  ///
  /// While a [DeviceWifiSession] is active, this describes the device's
  /// network. The [WifiNetworkInfo.ssid] is `null` unless the app has the
  /// permission from [requestPermission], or (on iOS) joined the network
  /// itself.
  Future<WifiNetworkInfo> currentNetwork() => _platform.getCurrentNetwork();

  /// Scans for nearby networks, strongest signal first.
  ///
  /// Android only (see [canScan]); throws a [WifiException] with
  /// [WifiErrorCode.unsupported] on iOS.
  ///
  /// Android limits apps to four scans every two minutes. When the system
  /// refuses a new scan, this returns the results of the last one instead.
  /// Hidden networks are left out unless [includeHidden] is true.
  Future<List<WifiScanResult>> scan({
    Duration timeout = const Duration(seconds: 10),
    bool includeHidden = false,
  }) async {
    final results = await _platform.scanWifiNetworks(timeout: timeout);
    return [
      for (final result in results)
        if (includeHidden || !result.isHidden) result,
    ]..sort((a, b) => b.rssi.compareTo(a.rssi));
  }

  /// Joins the Wi-Fi network a device broadcasts and returns a session.
  ///
  /// - [security] is [WifiSecurity.wpa2] (WPA/WPA2 Personal) by default. Use
  ///   [WifiSecurity.open] with no [password] for open hotspots.
  /// - [bssid] optionally pins one access point by its MAC address.
  /// - [timeout] bounds the whole attempt, including any system prompt.
  /// - [routeTraffic] (Android only) sends all of this app's network traffic
  ///   through the device's network until the session ends. Android needs
  ///   this to reach the device, because otherwise it keeps sending traffic
  ///   over mobile data or the previous Wi-Fi. While routed, the app can't
  ///   reach the internet unless the device provides it. iOS routes traffic
  ///   to the device's local addresses on its own.
  /// - [iosJoinOnce] (iOS only) asks iOS to drop the network when the app
  ///   goes to the background.
  ///
  /// The platform shows its own prompt the first time: Android 10 and later
  /// asks the user to approve the device, and iOS asks to join the network.
  ///
  /// Any active session is released first. Call
  /// [DeviceWifiSession.release] when you're done, to restore the phone's
  /// normal connection.
  ///
  /// Throws a [WifiException]: [WifiErrorCode.invalidArgument] for bad
  /// arguments, [WifiErrorCode.userCancelled] when the user declines on iOS,
  /// [WifiErrorCode.joinFailed] or [WifiErrorCode.timeout] when the network
  /// can't be joined (including when the user declines on Android), and
  /// [WifiErrorCode.busy] while another attempt runs.
  Future<DeviceWifiSession> connectToDevice({
    required String ssid,
    String? password,
    WifiSecurity security = WifiSecurity.wpa2,
    String? bssid,
    Duration timeout = const Duration(seconds: 30),
    bool routeTraffic = true,
    bool iosJoinOnce = false,
  }) async {
    validateConnectArguments(
      ssid: ssid,
      password: password,
      security: security,
      bssid: bssid,
      timeout: timeout,
    );
    if (_connecting) {
      throw const WifiException(
        WifiErrorCode.busy,
        'Another connection attempt is already running.',
      );
    }
    _connecting = true;
    try {
      await _activeSession?.release();
      _listenForLostSessions();
      final data = await _platform.connectToDevice(
        ssid: ssid,
        password: security == WifiSecurity.open ? null : password,
        security: security,
        bssid: bssid?.toLowerCase(),
        timeout: timeout,
        routeTraffic: routeTraffic,
        iosJoinOnce: iosJoinOnce,
      );
      final session = DeviceWifiSession._(this, data);
      if (_lostBeforeKnown.remove(data.id)) {
        session._finish(WifiSessionEndReason.lost);
      } else {
        _activeSession = session;
      }
      return session;
    } finally {
      _connecting = false;
    }
  }

  /// Removes a network this app joined earlier, by [ssid].
  ///
  /// Use it at startup to clean up after an app that was closed while
  /// connected to a device. It ends the active session too, if it is on that
  /// network. On Android 10 and later there is nothing to clean up, because
  /// those connections end with the app.
  Future<void> forgetNetwork(String ssid) async {
    final session = _activeSession;
    if (session != null && session.ssid == ssid) {
      await session.release();
    }
    await _platform.forgetWifiNetwork(ssid);
  }

  void _listenForLostSessions() {
    _lostSubscription ??= _platform.wifiSessionLost.listen(
      _onSessionLost,
      onError: (Object _) {},
    );
  }

  void _onSessionLost(int id) {
    final session = _activeSession;
    if (session != null && session.id == id) {
      _activeSession = null;
      session._finish(WifiSessionEndReason.lost);
    } else if (_connecting) {
      _lostBeforeKnown.add(id);
    }
  }

  Future<void> _release(DeviceWifiSession session, bool forget) {
    if (identical(_activeSession, session)) _activeSession = null;
    return _platform.releaseWifiSession(session.id, forget: forget);
  }

  /// Forgets all state, so tests start clean. Don't call this in apps.
  @visibleForTesting
  Future<void> resetForTesting() async {
    await _lostSubscription?.cancel();
    _lostSubscription = null;
    _activeSession = null;
    _connecting = false;
    _lostBeforeKnown.clear();
  }
}

/// A connection to a device's Wi-Fi network, made by
/// [IotWifi.connectToDevice].
///
/// While the session is active the phone stays on the device's network and
/// (on Android, by default) the app's traffic goes to it. Call [release]
/// when you're done. Watch [ended] to find out if the connection drops.
class DeviceWifiSession {
  DeviceWifiSession._(this._wifi, WifiSessionData data)
    : id = data.id,
      ssid = data.ssid,
      bssid = data.bssid,
      ipAddress = data.ipAddress,
      gateway = data.gateway;

  final IotWifi _wifi;
  final Completer<WifiSessionEndReason> _ended =
      Completer<WifiSessionEndReason>();
  Future<void>? _releasing;

  /// Identifies this session.
  final int id;

  /// The device network's name.
  final String ssid;

  /// The device's access point MAC address, if the platform revealed it.
  final String? bssid;

  /// The phone's IPv4 address on the device's network, if known.
  final String? ipAddress;

  /// The device network's IPv4 gateway, which is usually the device itself.
  /// Android only; `null` on iOS.
  final String? gateway;

  /// Whether the session is still connected and not being released.
  bool get isActive => !_ended.isCompleted && _releasing == null;

  /// Completes when the session ends, with the reason.
  Future<WifiSessionEndReason> get ended => _ended.future;

  /// Leaves the device's network and restores the phone's normal connection.
  ///
  /// When [forget] is true (the default), the network is also removed from
  /// the phone so it doesn't rejoin it later. Calling this more than once is
  /// safe.
  Future<void> release({bool forget = true}) {
    if (_ended.isCompleted) return Future<void>.value();
    return _releasing ??= _wifi
        ._release(this, forget)
        .whenComplete(() => _finish(WifiSessionEndReason.released));
  }

  void _finish(WifiSessionEndReason reason) {
    if (!_ended.isCompleted) _ended.complete(reason);
  }

  @override
  String toString() =>
      'DeviceWifiSession(id: $id, ssid: $ssid, active: $isActive)';
}
