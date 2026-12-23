/// The default [IotLinkPlatform], which talks to the Android and iOS code
/// over platform channels.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'iot_link_platform_interface.dart';
import 'src/errors.dart';
import 'src/permission_status.dart';
import 'src/wifi/wifi_models.dart';
import 'src/wifi/wifi_utils.dart';

/// An [IotLinkPlatform] that uses method and event channels.
class MethodChannelIotLink extends IotLinkPlatform {
  /// Carries method calls to the platform.
  @visibleForTesting
  final MethodChannel methodChannel = const MethodChannel('iot_link');

  /// Carries Wi-Fi session events from the platform.
  @visibleForTesting
  final EventChannel wifiEventChannel = const EventChannel(
    'iot_link/wifi_events',
  );

  Stream<int>? _wifiSessionLost;

  Future<T?> _wifi<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await methodChannel.invokeMethod<T>('wifi.$method', arguments);
    } on PlatformException catch (error) {
      throw wifiExceptionFromPlatform(error);
    } on MissingPluginException {
      throw const WifiException(
        WifiErrorCode.unsupported,
        'iot_link Wi-Fi features work on Android and iOS only.',
      );
    }
  }

  @override
  Future<IotPermissionStatus> checkWifiPermission() async =>
      IotPermissionStatus.parse(await _wifi<String>('checkPermission'));

  @override
  Future<IotPermissionStatus> requestWifiPermission() async =>
      IotPermissionStatus.parse(await _wifi<String>('requestPermission'));

  @override
  Future<bool> isLocationServiceEnabled() async =>
      await _wifi<bool>('isLocationServiceEnabled') ?? false;

  @override
  Future<bool> isWifiEnabled() async => await _wifi<bool>('isEnabled') ?? false;

  @override
  Future<void> openWifiSettings() => _wifi<void>('openSettings');

  @override
  Future<WifiNetworkInfo> getCurrentNetwork() async {
    final map = await _wifi<Map<Object?, Object?>>('currentNetwork') ?? {};
    return WifiNetworkInfo(
      ssid: _nonEmpty(map['ssid']),
      bssid: normalizeBssid(_nonEmpty(map['bssid'])),
      ipAddress: _nonEmpty(map['ipAddress']),
      gateway: _nonEmpty(map['gateway']),
    );
  }

  @override
  Future<List<WifiScanResult>> scanWifiNetworks({
    required Duration timeout,
  }) async {
    final list = await _wifi<List<Object?>>('scan', {
      'timeoutMs': timeout.inMilliseconds,
    });
    return [
      for (final item in list ?? const <Object?>[])
        if (item is Map)
          WifiScanResult(
            ssid: _nonEmpty(item['ssid']) ?? '',
            bssid:
                normalizeBssid(_nonEmpty(item['bssid'])) ??
                _nonEmpty(item['bssid']) ??
                '',
            rssi: (item['rssi'] as num?)?.toInt() ?? -100,
            frequency: (item['frequency'] as num?)?.toInt() ?? 0,
            security: WifiSecurity.parse(item['security'] as String?),
          ),
    ];
  }

  @override
  Future<WifiSessionData> connectToDevice({
    required String ssid,
    required String? password,
    required WifiSecurity security,
    required String? bssid,
    required Duration timeout,
    required bool routeTraffic,
    required bool iosJoinOnce,
  }) async {
    final map = await _wifi<Map<Object?, Object?>>('connect', {
      'ssid': ssid,
      'password': password,
      'security': security.name,
      'bssid': bssid,
      'timeoutMs': timeout.inMilliseconds,
      'routeTraffic': routeTraffic,
      'joinOnce': iosJoinOnce,
    });
    final id = map?['sessionId'];
    if (map == null || id is! int) {
      throw const WifiException(
        WifiErrorCode.failed,
        'The platform joined the network but returned no session.',
      );
    }
    return WifiSessionData(
      id: id,
      ssid: _nonEmpty(map['ssid']) ?? ssid,
      bssid: normalizeBssid(_nonEmpty(map['bssid'])),
      ipAddress: _nonEmpty(map['ipAddress']),
      gateway: _nonEmpty(map['gateway']),
    );
  }

  @override
  Future<void> releaseWifiSession(int sessionId, {required bool forget}) =>
      _wifi<void>('release', {'sessionId': sessionId, 'forget': forget});

  @override
  Future<void> forgetWifiNetwork(String ssid) =>
      _wifi<void>('forget', {'ssid': ssid});

  @override
  Stream<int> get wifiSessionLost => _wifiSessionLost ??= wifiEventChannel
      .receiveBroadcastStream()
      .where((event) => event is Map && event['event'] == 'sessionLost')
      .map((event) => (event as Map)['sessionId'])
      .where((id) => id is int)
      .cast<int>();
}

/// Converts a platform error from a Wi-Fi call into a [WifiException].
@visibleForTesting
WifiException wifiExceptionFromPlatform(PlatformException error) =>
    WifiException(
      WifiErrorCode.values.asNameMap()[error.code] ?? WifiErrorCode.failed,
      error.message ?? error.code,
      details: error.details,
    );

String? _nonEmpty(Object? value) =>
    value is String && value.isNotEmpty ? value : null;
