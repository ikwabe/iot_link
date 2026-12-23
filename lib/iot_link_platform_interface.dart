/// The platform interface behind `package:iot_link`.
///
/// Apps don't need this library. It's for platform implementations, and for
/// tests that replace [IotLinkPlatform.instance] with a fake.
library;

import 'dart:typed_data';

import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'iot_link_method_channel.dart';
import 'src/ble/ble_models.dart';
import 'src/permission_status.dart';
import 'src/wifi/wifi_models.dart';

// Types that only platform implementations (and fakes) need.
export 'src/ble/ble_models.dart'
    show
        BleAdapterStateChanged,
        BleConnectionData,
        BleDeviceDisconnected,
        BleEvent,
        BleNotificationReceived,
        BleScanFailed,
        BleScanResultReceived;
export 'src/wifi/wifi_models.dart' show WifiSessionData;

/// The interface that platform implementations of `iot_link` extend.
///
/// Every method throws [UnimplementedError] by default, so a fake only has
/// to override what a test uses.
abstract class IotLinkPlatform extends PlatformInterface {
  /// Constructs the platform interface. Subclasses must call this.
  IotLinkPlatform() : super(token: _token);

  static final Object _token = Object();

  static IotLinkPlatform _instance = MethodChannelIotLink();

  /// The implementation in use. Defaults to [MethodChannelIotLink].
  static IotLinkPlatform get instance => _instance;

  /// Replaces the implementation, for example with a fake in tests.
  static set instance(IotLinkPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  /// Reports whether the permissions for reading Wi-Fi details are granted.
  Future<IotPermissionStatus> checkWifiPermission() =>
      throw UnimplementedError('checkWifiPermission() is not implemented.');

  /// Asks the user for the permissions for reading Wi-Fi details.
  Future<IotPermissionStatus> requestWifiPermission() =>
      throw UnimplementedError('requestWifiPermission() is not implemented.');

  /// Reports whether location services are on.
  Future<bool> isLocationServiceEnabled() => throw UnimplementedError(
    'isLocationServiceEnabled() is not implemented.',
  );

  /// Reports whether Wi-Fi is on.
  Future<bool> isWifiEnabled() =>
      throw UnimplementedError('isWifiEnabled() is not implemented.');

  /// Opens the system's Wi-Fi settings, or the app's settings where that
  /// isn't possible.
  Future<void> openWifiSettings() =>
      throw UnimplementedError('openWifiSettings() is not implemented.');

  /// Describes the Wi-Fi network the phone is on.
  Future<WifiNetworkInfo> getCurrentNetwork() =>
      throw UnimplementedError('getCurrentNetwork() is not implemented.');

  /// Scans for nearby Wi-Fi networks, waiting at most [timeout] for results.
  Future<List<WifiScanResult>> scanWifiNetworks({required Duration timeout}) =>
      throw UnimplementedError('scanWifiNetworks() is not implemented.');

  /// Joins a device's network and returns the new session.
  Future<WifiSessionData> connectToDevice({
    required String ssid,
    required String? password,
    required WifiSecurity security,
    required String? bssid,
    required Duration timeout,
    required bool routeTraffic,
    required bool iosJoinOnce,
  }) => throw UnimplementedError('connectToDevice() is not implemented.');

  /// Ends the session with [sessionId]. When [forget] is true, the network
  /// is also removed from the phone.
  Future<void> releaseWifiSession(int sessionId, {required bool forget}) =>
      throw UnimplementedError('releaseWifiSession() is not implemented.');

  /// Removes a network this app added earlier, by [ssid].
  Future<void> forgetWifiNetwork(String ssid) =>
      throw UnimplementedError('forgetWifiNetwork() is not implemented.');

  /// Emits the id of each session whose connection is lost.
  Stream<int> get wifiSessionLost =>
      throw UnimplementedError('wifiSessionLost is not implemented.');

  /// Reports whether the Bluetooth permissions are granted.
  Future<IotPermissionStatus> checkBlePermission() =>
      throw UnimplementedError('checkBlePermission() is not implemented.');

  /// Asks the user for the Bluetooth permissions.
  Future<IotPermissionStatus> requestBlePermission() =>
      throw UnimplementedError('requestBlePermission() is not implemented.');

  /// Reports whether Bluetooth is on.
  Future<BleAdapterState> getBleAdapterState() =>
      throw UnimplementedError('getBleAdapterState() is not implemented.');

  /// Starts scanning. Results arrive through [bleEvents]. Starting a scan
  /// stops any scan already running.
  Future<void> startBleScan({
    required List<String> serviceUuids,
    required bool allowDuplicates,
  }) => throw UnimplementedError('startBleScan() is not implemented.');

  /// Stops the running scan, if any.
  Future<void> stopBleScan() =>
      throw UnimplementedError('stopBleScan() is not implemented.');

  /// Connects to [deviceId] and discovers its services.
  Future<BleConnectionData> connectBle(
    String deviceId, {
    required Duration timeout,
  }) => throw UnimplementedError('connectBle() is not implemented.');

  /// Disconnects from [deviceId], completing once it is disconnected.
  Future<void> disconnectBle(String deviceId) =>
      throw UnimplementedError('disconnectBle() is not implemented.');

  /// Discovers the services of [deviceId] again.
  Future<List<BleService>> discoverBleServices(String deviceId) =>
      throw UnimplementedError('discoverBleServices() is not implemented.');

  /// Asks for a larger ATT MTU and returns the one in use.
  Future<int> requestBleMtu(String deviceId, int mtu) =>
      throw UnimplementedError('requestBleMtu() is not implemented.');

  /// Reads a characteristic's value.
  Future<Uint8List> readBleCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) => throw UnimplementedError('readBleCharacteristic() is not implemented.');

  /// Writes a characteristic's value.
  Future<void> writeBleCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  }) =>
      throw UnimplementedError('writeBleCharacteristic() is not implemented.');

  /// Turns notifications or indications for a characteristic on or off.
  Future<void> setBleNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enabled,
  }) => throw UnimplementedError('setBleNotify() is not implemented.');

  /// Reads the signal strength of a connected device, in dBm.
  Future<int> readBleRssi(String deviceId) =>
      throw UnimplementedError('readBleRssi() is not implemented.');

  /// Bluetooth events: adapter state, scan results, disconnections and
  /// notifications.
  Stream<BleEvent> get bleEvents =>
      throw UnimplementedError('bleEvents is not implemented.');
}
