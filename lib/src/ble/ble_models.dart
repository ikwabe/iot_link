import 'package:flutter/foundation.dart';

import '../errors.dart';

final RegExp _fullUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
final RegExp _shortUuid = RegExp(r'^(?:0x)?([0-9a-f]{4}|[0-9a-f]{8})$');
final RegExp _bareUuid = RegExp(r'^[0-9a-f]{32}$');

/// Returns [uuid] in the full lowercase form used throughout `iot_link`,
/// such as `0000180d-0000-1000-8000-00805f9b34fb`.
///
/// Accepts 16-bit (`180D`, `0x180d`), 32-bit and 128-bit UUIDs, with or
/// without dashes. Short UUIDs are expanded with the Bluetooth base UUID.
/// Throws a [BleException] with [BleErrorCode.invalidArgument] for anything
/// else.
String normalizeBleUuid(String uuid) {
  final value = uuid.trim().toLowerCase();
  if (_fullUuid.hasMatch(value)) return value;
  final short = _shortUuid.firstMatch(value);
  if (short != null) {
    return '${short.group(1)!.padLeft(8, '0')}-0000-1000-8000-00805f9b34fb';
  }
  if (_bareUuid.hasMatch(value)) {
    return '${value.substring(0, 8)}-${value.substring(8, 12)}-'
        '${value.substring(12, 16)}-${value.substring(16, 20)}-'
        '${value.substring(20)}';
  }
  throw BleException(
    BleErrorCode.invalidArgument,
    '"$uuid" is not a Bluetooth UUID like 180d or '
    '0000180d-0000-1000-8000-00805f9b34fb.',
  );
}

/// Whether Bluetooth is available and on.
enum BleAdapterState {
  /// Not known yet. On iOS this lasts until Bluetooth has started up.
  unknown,

  /// The phone doesn't support Bluetooth Low Energy.
  unsupported,

  /// The app may not use Bluetooth (iOS).
  unauthorized,

  /// Bluetooth is off.
  off,

  /// Bluetooth is turning on (Android).
  turningOn,

  /// Bluetooth is on and ready.
  on,

  /// Bluetooth is turning off (Android).
  turningOff;

  /// Whether Bluetooth is ready to use.
  bool get isOn => this == on;

  /// Parses the value sent by the platform. Unknown values become [unknown].
  static BleAdapterState parse(String? value) =>
      values.asNameMap()[value] ?? unknown;
}

/// A device found by `IotBle.scan`.
@immutable
class BleScanResult {
  /// Creates a scan result.
  const BleScanResult({
    required this.deviceId,
    required this.rssi,
    this.name,
    this.serviceUuids = const [],
    this.manufacturerData = const {},
    this.serviceData = const {},
    this.connectable,
    this.txPowerLevel,
  });

  /// Identifies the device for `IotBle.connect`.
  ///
  /// On Android this is the device's address (`AA:BB:CC:DD:EE:FF`). iOS
  /// hides addresses and gives each device a UUID instead, which stays the
  /// same for this app on this phone.
  final String deviceId;

  /// The advertised name, if any.
  final String? name;

  /// Signal strength in dBm. Closer to zero is stronger.
  final int rssi;

  /// The advertised service UUIDs, in full lowercase form.
  final List<String> serviceUuids;

  /// Manufacturer-specific data, keyed by the Bluetooth SIG company ID.
  final Map<int, Uint8List> manufacturerData;

  /// Service data, keyed by full lowercase service UUID.
  final Map<String, Uint8List> serviceData;

  /// Whether the device accepts connections, when the platform says.
  final bool? connectable;

  /// The advertised transmit power in dBm, if any.
  final int? txPowerLevel;

  @override
  String toString() =>
      'BleScanResult(deviceId: $deviceId, name: $name, rssi: $rssi)';
}

/// What a characteristic allows.
@immutable
class BleCharacteristicProperties {
  /// Creates a set of properties.
  const BleCharacteristicProperties({
    this.read = false,
    this.write = false,
    this.writeWithoutResponse = false,
    this.notify = false,
    this.indicate = false,
  });

  /// Reads the property names sent by the platform.
  factory BleCharacteristicProperties.fromNames(Iterable<Object?> names) {
    final set = names.whereType<String>().toSet();
    return BleCharacteristicProperties(
      read: set.contains('read'),
      write: set.contains('write'),
      writeWithoutResponse: set.contains('writeWithoutResponse'),
      notify: set.contains('notify'),
      indicate: set.contains('indicate'),
    );
  }

  /// The value can be read.
  final bool read;

  /// The value can be written, with the device confirming each write.
  final bool write;

  /// The value can be written without confirmation, which is faster.
  final bool writeWithoutResponse;

  /// The device can send notifications when the value changes.
  final bool notify;

  /// The device can send indications (notifications the phone confirms).
  final bool indicate;

  /// Whether `BleConnection.subscribe` works with this characteristic.
  bool get canSubscribe => notify || indicate;

  @override
  String toString() => [
    if (read) 'read',
    if (write) 'write',
    if (writeWithoutResponse) 'writeWithoutResponse',
    if (notify) 'notify',
    if (indicate) 'indicate',
  ].join(', ');
}

/// A characteristic: one value on a device that can be read, written or
/// watched.
@immutable
class BleCharacteristic {
  /// Creates a characteristic.
  const BleCharacteristic({
    required this.serviceUuid,
    required this.uuid,
    required this.properties,
  });

  /// The UUID of the service the characteristic belongs to.
  final String serviceUuid;

  /// The characteristic's UUID, in full lowercase form.
  final String uuid;

  /// What the characteristic allows.
  final BleCharacteristicProperties properties;

  @override
  String toString() => 'BleCharacteristic($uuid: $properties)';
}

/// A service: a group of related characteristics on a device.
@immutable
class BleService {
  /// Creates a service.
  const BleService({required this.uuid, required this.characteristics});

  /// The service's UUID, in full lowercase form.
  final String uuid;

  /// The service's characteristics.
  final List<BleCharacteristic> characteristics;

  @override
  String toString() =>
      'BleService($uuid, ${characteristics.length} characteristics)';
}

/// The state of a `BleConnection`.
enum BleConnectionState {
  /// Connected and ready.
  connected,

  /// Disconnected. A disconnected connection can't be used again; call
  /// `IotBle.connect` for a new one.
  disconnected,
}

/// Why a `BleConnection` ended.
enum BleDisconnectReason {
  /// The app called `BleConnection.disconnect`.
  requested,

  /// The connection dropped: the device went out of range, turned off or
  /// disconnected, or Bluetooth was turned off.
  lost,
}

/// What the platform reports after connecting to a device.
///
/// Apps get this information from `BleConnection`; this class is for
/// platform implementations.
@immutable
class BleConnectionData {
  /// Creates connection data.
  const BleConnectionData({required this.mtu, required this.services});

  /// The negotiated ATT MTU in bytes.
  final int mtu;

  /// The device's services.
  final List<BleService> services;
}

/// An event from the platform's Bluetooth code. For platform
/// implementations.
sealed class BleEvent {
  const BleEvent();
}

/// Bluetooth was turned on or off.
final class BleAdapterStateChanged extends BleEvent {
  /// Creates the event.
  const BleAdapterStateChanged(this.state);

  /// The new state.
  final BleAdapterState state;
}

/// A scan found a device.
final class BleScanResultReceived extends BleEvent {
  /// Creates the event.
  const BleScanResultReceived(this.result);

  /// The device found.
  final BleScanResult result;
}

/// A running scan stopped because of an error.
final class BleScanFailed extends BleEvent {
  /// Creates the event.
  const BleScanFailed(this.error);

  /// What went wrong.
  final BleException error;
}

/// A connected device disconnected.
final class BleDeviceDisconnected extends BleEvent {
  /// Creates the event.
  const BleDeviceDisconnected(this.deviceId);

  /// The device that disconnected.
  final String deviceId;
}

/// A device sent a notification or indication.
final class BleNotificationReceived extends BleEvent {
  /// Creates the event.
  const BleNotificationReceived({
    required this.deviceId,
    required this.serviceUuid,
    required this.characteristicUuid,
    required this.value,
  });

  /// The device that sent it.
  final String deviceId;

  /// The service of the characteristic, in full lowercase form.
  final String serviceUuid;

  /// The characteristic, in full lowercase form.
  final String characteristicUuid;

  /// The new value.
  final Uint8List value;
}
