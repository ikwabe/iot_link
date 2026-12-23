import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../errors.dart';
import 'iot_ble.dart';

/// The provisioning state an Improv device reports.
enum ImprovState {
  /// The device needs authorization first, usually a button press on it.
  authorizationRequired(0x01),

  /// The device is ready to receive Wi-Fi credentials.
  authorized(0x02),

  /// The device is joining the Wi-Fi network.
  provisioning(0x03),

  /// The device is on the Wi-Fi network.
  provisioned(0x04),

  /// The device reported a state this version doesn't know.
  unknown(0x00);

  const ImprovState(this.value);

  /// The byte the device sends for this state.
  final int value;

  /// Reads the state byte a device sends.
  static ImprovState fromByte(int? value) {
    for (final state in values) {
      if (state != unknown && state.value == value) return state;
    }
    return unknown;
  }
}

/// The outcome of [ImprovProvisioner.provision].
@immutable
class ImprovResult {
  /// Creates a result.
  const ImprovResult({this.urls = const []});

  /// Addresses the device sent back, such as a page for finishing its
  /// setup. Often empty.
  final List<String> urls;
}

/// Sends Wi-Fi credentials to a new device over Bluetooth, using the open
/// [Improv Wi-Fi](https://www.improv-wifi.com/) protocol. ESPHome, WLED and
/// many other ESP32 firmwares support it.
///
/// ```dart
/// final connection = await IotBle.instance.connect(deviceId);
/// final improv = ImprovProvisioner(connection);
/// if (improv.isSupported) {
///   final result = await improv.provision(ssid: 'Home', password: 'secret');
///   print('Provisioned. ${result.urls}');
/// }
/// await connection.disconnect();
/// ```
class ImprovProvisioner {
  /// Creates a provisioner for a device connected with `IotBle.connect`.
  ImprovProvisioner(this.connection);

  /// The connection to the device.
  final BleConnection connection;

  /// The Improv service UUID, which Improv devices advertise. Scan with
  /// `IotBle.scan(withServices: [ImprovProvisioner.serviceUuid])` to find
  /// them.
  static const String serviceUuid = '00467768-6228-2272-4663-277478268000';

  /// The characteristic with the current [ImprovState].
  static const String currentStateUuid = '00467768-6228-2272-4663-277478268001';

  /// The characteristic with the last error.
  static const String errorStateUuid = '00467768-6228-2272-4663-277478268002';

  /// The characteristic commands are written to.
  static const String rpcCommandUuid = '00467768-6228-2272-4663-277478268003';

  /// The characteristic command results arrive on.
  static const String rpcResultUuid = '00467768-6228-2272-4663-277478268004';

  /// The characteristic that describes optional features.
  static const String capabilitiesUuid = '00467768-6228-2272-4663-277478268005';

  static const int _wifiSettingsCommand = 0x01;
  static const int _identifyCommand = 0x02;

  /// Whether the device offers the Improv service.
  bool get isSupported =>
      connection.characteristic(serviceUuid, rpcCommandUuid) != null &&
      connection.characteristic(serviceUuid, currentStateUuid) != null;

  /// Reads the device's current state.
  Future<ImprovState> readState() async {
    _requireSupport();
    final value = await connection.read(serviceUuid, currentStateUuid);
    return ImprovState.fromByte(value.isEmpty ? null : value.first);
  }

  /// Whether the device supports [identify].
  Future<bool> supportsIdentify() async {
    _requireSupport();
    if (connection.characteristic(serviceUuid, capabilitiesUuid) == null) {
      return false;
    }
    final value = await connection.read(serviceUuid, capabilitiesUuid);
    return value.isNotEmpty && value.first & 0x01 != 0;
  }

  /// Asks the device to make itself known, for example by blinking a light.
  Future<void> identify() async {
    _requireSupport();
    await _send(encodeImprovCommand(_identifyCommand, const []));
  }

  /// Sends the Wi-Fi network's [ssid] and [password] and waits until the
  /// device has joined the network.
  ///
  /// If the device needs authorization first, this waits for it; ask the
  /// user to press the device's button. [timeout] bounds the whole process.
  ///
  /// Throws an [ImprovException] when the device reports an error (most
  /// often [ImprovErrorCode.unableToConnect] for a wrong password), and a
  /// [BleException] with [BleErrorCode.timeout] or
  /// [BleErrorCode.disconnected] when it doesn't finish.
  Future<ImprovResult> provision({
    required String ssid,
    required String password,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    _requireSupport();
    final packet = encodeImprovWifiSettings(ssid, password);
    final authorized = Completer<void>();
    final done = Completer<ImprovResult>();
    // Errors may arrive before anyone waits for them.
    done.future.ignore();
    Timer? grace;

    void succeed(List<String> urls) {
      grace?.cancel();
      if (!done.isCompleted) done.complete(ImprovResult(urls: urls));
    }

    void fail(Object error) {
      grace?.cancel();
      if (!done.isCompleted) done.completeError(error);
    }

    final subscriptions = <StreamSubscription<Uint8List>>[
      connection.subscribe(serviceUuid, currentStateUuid).listen((value) {
        final state = ImprovState.fromByte(value.isEmpty ? null : value.first);
        if (state != ImprovState.authorizationRequired &&
            state != ImprovState.unknown &&
            !authorized.isCompleted) {
          authorized.complete();
        }
        if (state == ImprovState.provisioned) {
          // Devices send the result, which may hold a URL, right after.
          grace ??= Timer(const Duration(seconds: 2), () => succeed(const []));
        }
      }, onError: fail),
      if (connection.characteristic(serviceUuid, errorStateUuid) != null)
        connection.subscribe(serviceUuid, errorStateUuid).listen((value) {
          final code = value.isEmpty ? 0 : value.first;
          if (code != 0) fail(improvError(code));
        }, onError: fail),
      if (connection.characteristic(serviceUuid, rpcResultUuid) != null)
        connection.subscribe(serviceUuid, rpcResultUuid).listen((value) {
          final result = decodeImprovResult(value);
          if (result != null && result.command == _wifiSettingsCommand) {
            succeed(result.strings);
          }
        }, onError: fail),
    ];
    unawaited(
      connection.disconnected.then(
        (_) => fail(
          const BleException(
            BleErrorCode.disconnected,
            'The device disconnected during provisioning.',
          ),
        ),
      ),
    );

    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    }

    BleException timedOut(String message) =>
        BleException(BleErrorCode.timeout, message);

    try {
      final state = await readState();
      if (state == ImprovState.authorizationRequired) {
        await Future.any([authorized.future, done.future]).timeout(
          remaining(),
          onTimeout: () => throw timedOut(
            'The device is waiting for authorization. Press its button and '
            'try again.',
          ),
        );
      }
      if (!done.isCompleted) await _send(packet);
      return await done.future.timeout(
        remaining(),
        onTimeout: () => throw timedOut(
          "The device didn't confirm joining \"$ssid\" within "
          '${timeout.inSeconds} s.',
        ),
      );
    } finally {
      grace?.cancel();
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    }
  }

  Future<void> _send(Uint8List packet) {
    final properties = connection
        .characteristic(serviceUuid, rpcCommandUuid)
        ?.properties;
    return connection.writeInChunks(
      serviceUuid,
      rpcCommandUuid,
      packet,
      withResponse: properties?.write ?? true,
    );
  }

  void _requireSupport() {
    if (!isSupported) {
      throw const BleException(
        BleErrorCode.attributeNotFound,
        "The device doesn't offer the Improv Wi-Fi service.",
      );
    }
  }
}

/// Builds an Improv command: the command byte, the data length, the data,
/// and a checksum (the sum of the other bytes, modulo 256).
@visibleForTesting
Uint8List encodeImprovCommand(int command, List<int> data) {
  if (data.length > 255) {
    throw const BleException(
      BleErrorCode.invalidArgument,
      'An Improv command carries at most 255 bytes of data.',
    );
  }
  final packet = Uint8List(data.length + 3);
  packet[0] = command;
  packet[1] = data.length;
  packet.setRange(2, 2 + data.length, data);
  var sum = 0;
  for (var i = 0; i < packet.length - 1; i++) {
    sum += packet[i];
  }
  packet[packet.length - 1] = sum & 0xff;
  return packet;
}

/// Builds the Improv command that sends Wi-Fi credentials.
@visibleForTesting
Uint8List encodeImprovWifiSettings(String ssid, String password) {
  final ssidBytes = utf8.encode(ssid);
  final passwordBytes = utf8.encode(password);
  if (ssidBytes.isEmpty || ssidBytes.length > 32) {
    throw BleException(
      BleErrorCode.invalidArgument,
      'The SSID must be 1 to 32 bytes long; this one has '
      '${ssidBytes.length}.',
    );
  }
  if (passwordBytes.length > 64) {
    throw BleException(
      BleErrorCode.invalidArgument,
      'The password must be at most 64 bytes long; this one has '
      '${passwordBytes.length}.',
    );
  }
  return encodeImprovCommand(0x01, [
    ssidBytes.length,
    ...ssidBytes,
    passwordBytes.length,
    ...passwordBytes,
  ]);
}

/// Reads an Improv command result: the command it answers and its strings.
/// Returns `null` for a malformed packet or a wrong checksum.
@visibleForTesting
({int command, List<String> strings})? decodeImprovResult(List<int> packet) {
  if (packet.length < 3) return null;
  final length = packet[1];
  if (packet.length < length + 3) return null;
  var sum = 0;
  for (var i = 0; i < length + 2; i++) {
    sum += packet[i];
  }
  if (sum & 0xff != packet[length + 2]) return null;
  final strings = <String>[];
  var offset = 2;
  final end = 2 + length;
  while (offset < end) {
    final size = packet[offset++];
    if (offset + size > end) return null;
    strings.add(
      utf8.decode(packet.sublist(offset, offset + size), allowMalformed: true),
    );
    offset += size;
  }
  return (command: packet[0], strings: strings);
}

/// The [ImprovException] for an Improv error byte.
@visibleForTesting
ImprovException improvError(int code) => switch (code) {
  0x01 => const ImprovException(
    ImprovErrorCode.invalidPacket,
    "The device couldn't read the command.",
  ),
  0x02 => const ImprovException(
    ImprovErrorCode.unknownCommand,
    "The device doesn't support the command.",
  ),
  0x03 => const ImprovException(
    ImprovErrorCode.unableToConnect,
    "The device couldn't join the Wi-Fi network. Check the network name and "
    'password, and that the network is in range.',
  ),
  0x04 => const ImprovException(
    ImprovErrorCode.notAuthorized,
    'The device needs authorization first. Press its button and try again.',
  ),
  _ => ImprovException(
    ImprovErrorCode.unknown,
    'The device reported error $code.',
    details: code,
  ),
};
