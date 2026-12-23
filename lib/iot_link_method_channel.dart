/// The default [IotLinkPlatform], which talks to the Android and iOS code
/// over platform channels.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'iot_link_platform_interface.dart';
import 'src/ble/ble_models.dart';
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

  // Bluetooth Low Energy

  /// Carries Bluetooth events from the platform.
  @visibleForTesting
  final EventChannel bleEventChannel = const EventChannel(
    'iot_link/ble_events',
  );

  Stream<BleEvent>? _bleEvents;

  Future<T?> _ble<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await methodChannel.invokeMethod<T>('ble.$method', arguments);
    } on PlatformException catch (error) {
      throw bleExceptionFromPlatform(error);
    } on MissingPluginException {
      throw const BleException(
        BleErrorCode.unsupported,
        'iot_link Bluetooth features work on Android and iOS only.',
      );
    }
  }

  Map<String, Object?> _attribute(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) => {
    'deviceId': deviceId,
    'service': serviceUuid,
    'characteristic': characteristicUuid,
  };

  @override
  Future<IotPermissionStatus> checkBlePermission() async =>
      IotPermissionStatus.parse(await _ble<String>('checkPermission'));

  @override
  Future<IotPermissionStatus> requestBlePermission() async =>
      IotPermissionStatus.parse(await _ble<String>('requestPermission'));

  @override
  Future<BleAdapterState> getBleAdapterState() async =>
      BleAdapterState.parse(await _ble<String>('adapterState'));

  @override
  Future<void> startBleScan({
    required List<String> serviceUuids,
    required bool allowDuplicates,
  }) => _ble<void>('startScan', {
    'serviceUuids': serviceUuids,
    'allowDuplicates': allowDuplicates,
  });

  @override
  Future<void> stopBleScan() => _ble<void>('stopScan');

  @override
  Future<BleConnectionData> connectBle(
    String deviceId, {
    required Duration timeout,
  }) async {
    final map = await _ble<Map<Object?, Object?>>('connect', {
      'deviceId': deviceId,
      'timeoutMs': timeout.inMilliseconds,
    });
    return BleConnectionData(
      mtu: _int(map?['mtu']) ?? 23,
      services: _parseServices(map?['services']),
    );
  }

  @override
  Future<void> disconnectBle(String deviceId) =>
      _ble<void>('disconnect', {'deviceId': deviceId});

  @override
  Future<List<BleService>> discoverBleServices(String deviceId) async =>
      _parseServices(
        await _ble<List<Object?>>('discoverServices', {'deviceId': deviceId}),
      );

  @override
  Future<int> requestBleMtu(String deviceId, int mtu) async =>
      await _ble<int>('requestMtu', {'deviceId': deviceId, 'mtu': mtu}) ?? 23;

  @override
  Future<Uint8List> readBleCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async =>
      await _ble<Uint8List>(
        'read',
        _attribute(deviceId, serviceUuid, characteristicUuid),
      ) ??
      Uint8List(0);

  @override
  Future<void> writeBleCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  }) => _ble<void>('write', {
    ..._attribute(deviceId, serviceUuid, characteristicUuid),
    'value': value,
    'withResponse': withResponse,
  });

  @override
  Future<void> setBleNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enabled,
  }) => _ble<void>('setNotify', {
    ..._attribute(deviceId, serviceUuid, characteristicUuid),
    'enabled': enabled,
  });

  @override
  Future<int> readBleRssi(String deviceId) async =>
      await _ble<int>('readRssi', {'deviceId': deviceId}) ?? 0;

  @override
  Stream<BleEvent> get bleEvents => _bleEvents ??= bleEventChannel
      .receiveBroadcastStream()
      .map(parseBleEvent)
      .where((event) => event != null)
      .cast<BleEvent>();
}

/// Converts a platform error from a Bluetooth call into a [BleException].
@visibleForTesting
BleException bleExceptionFromPlatform(PlatformException error) => BleException(
  BleErrorCode.values.asNameMap()[error.code] ?? BleErrorCode.failed,
  error.message ?? error.code,
  details: error.details,
);

/// Reads one event from the Bluetooth event channel, or returns `null` for
/// events it doesn't know.
@visibleForTesting
BleEvent? parseBleEvent(Object? raw) {
  if (raw is! Map) return null;
  switch (raw['event']) {
    case 'adapterState':
      return BleAdapterStateChanged(
        BleAdapterState.parse(_string(raw['state'])),
      );
    case 'scanResult':
      final result = _parseScanResult(raw);
      return result == null ? null : BleScanResultReceived(result);
    case 'scanFailed':
      return BleScanFailed(
        BleException(
          BleErrorCode.failed,
          _string(raw['message']) ?? 'The scan stopped because of an error.',
          details: raw['code'],
        ),
      );
    case 'disconnected':
      final deviceId = _string(raw['deviceId']);
      return deviceId == null ? null : BleDeviceDisconnected(deviceId);
    case 'notification':
      final deviceId = _string(raw['deviceId']);
      final service = _uuidOrNull(raw['service']);
      final characteristic = _uuidOrNull(raw['characteristic']);
      final value = raw['value'];
      if (deviceId == null || service == null || characteristic == null) {
        return null;
      }
      return BleNotificationReceived(
        deviceId: deviceId,
        serviceUuid: service,
        characteristicUuid: characteristic,
        value: value is Uint8List ? value : Uint8List(0),
      );
  }
  return null;
}

BleScanResult? _parseScanResult(Map<Object?, Object?> raw) {
  final deviceId = _string(raw['deviceId']);
  if (deviceId == null) return null;
  final manufacturerData = <int, Uint8List>{};
  final rawManufacturer = raw['manufacturerData'];
  if (rawManufacturer is Map) {
    for (final entry in rawManufacturer.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is int && value is Uint8List) manufacturerData[key] = value;
    }
  }
  final serviceData = <String, Uint8List>{};
  final rawServiceData = raw['serviceData'];
  if (rawServiceData is Map) {
    for (final entry in rawServiceData.entries) {
      final key = _uuidOrNull(entry.key);
      final value = entry.value;
      if (key != null && value is Uint8List) serviceData[key] = value;
    }
  }
  final rawServices = raw['serviceUuids'];
  return BleScanResult(
    deviceId: deviceId,
    name: _nonEmpty(raw['name']),
    rssi: _int(raw['rssi']) ?? -127,
    serviceUuids: [
      if (rawServices is List)
        for (final uuid in rawServices.map(_uuidOrNull)) ?uuid,
    ],
    manufacturerData: manufacturerData,
    serviceData: serviceData,
    connectable: raw['connectable'] is bool ? raw['connectable'] as bool : null,
    txPowerLevel: _int(raw['txPowerLevel']),
  );
}

List<BleService> _parseServices(Object? raw) {
  if (raw is! List) return const [];
  final services = <BleService>[];
  for (final service in raw) {
    if (service is! Map) continue;
    final serviceUuid = _uuidOrNull(service['uuid']);
    if (serviceUuid == null) continue;
    final rawCharacteristics = service['characteristics'];
    services.add(
      BleService(
        uuid: serviceUuid,
        characteristics: [
          if (rawCharacteristics is List)
            for (final characteristic in rawCharacteristics)
              if (characteristic is Map &&
                  _uuidOrNull(characteristic['uuid']) != null)
                BleCharacteristic(
                  serviceUuid: serviceUuid,
                  uuid: _uuidOrNull(characteristic['uuid'])!,
                  properties: BleCharacteristicProperties.fromNames(
                    characteristic['properties'] is List
                        ? characteristic['properties'] as List
                        : const [],
                  ),
                ),
        ],
      ),
    );
  }
  return services;
}

String? _uuidOrNull(Object? value) {
  if (value is! String) return null;
  try {
    return normalizeBleUuid(value);
  } on BleException {
    return null;
  }
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) => value is num ? value.toInt() : null;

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
