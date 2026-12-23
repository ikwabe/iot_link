import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../iot_link_platform_interface.dart';
import '../errors.dart';
import '../permission_status.dart';
import 'ble_models.dart';

/// Scans for and connects to Bluetooth Low Energy devices.
///
/// ```dart
/// final ble = IotBle.instance;
/// await ble.requestPermission();
/// final result = await ble
///     .scan(withServices: ['180d'], timeout: const Duration(seconds: 5))
///     .first;
/// final connection = await ble.connect(result.deviceId);
/// try {
///   final value = await connection.read('180d', '2a38');
///   print(value);
/// } finally {
///   await connection.disconnect();
/// }
/// ```
///
/// Use the single [instance].
class IotBle {
  IotBle._();

  /// The shared instance.
  static final IotBle instance = IotBle._();

  IotLinkPlatform get _platform => IotLinkPlatform.instance;

  StreamSubscription<BleEvent>? _events;
  final StreamController<BleAdapterState> _adapterStates =
      StreamController<BleAdapterState>.broadcast();
  final Map<String, BleConnection> _connections = {};
  final Set<String> _connecting = {};
  final Set<String> _lostWhileConnecting = {};
  _BleScan? _scan;

  /// Reports whether the Bluetooth permissions are granted.
  ///
  /// On Android 12 and later these are `BLUETOOTH_SCAN` and
  /// `BLUETOOTH_CONNECT`, plus location unless the app declares
  /// `BLUETOOTH_SCAN` with `neverForLocation`. Earlier versions need
  /// location. On iOS it is the Bluetooth permission.
  Future<IotPermissionStatus> checkPermission() =>
      _platform.checkBlePermission();

  /// Asks the user for the Bluetooth permissions, showing the system prompt
  /// if needed.
  ///
  /// Throws a [BleException] with [BleErrorCode.permissionNotDeclared] when a
  /// permission is missing from the app's `AndroidManifest.xml` or
  /// `Info.plist`.
  Future<IotPermissionStatus> requestPermission() =>
      _platform.requestBlePermission();

  /// Reports whether Bluetooth is on.
  ///
  /// On iOS, the first call starts Bluetooth for the app, which shows the
  /// permission prompt if the app hasn't asked yet.
  Future<BleAdapterState> adapterState() {
    _listen();
    return _platform.getBleAdapterState();
  }

  /// Emits the new state whenever Bluetooth is turned on or off.
  Stream<BleAdapterState> get adapterStateChanges {
    _listen();
    return _adapterStates.stream;
  }

  /// Whether a scan is running.
  bool get isScanning => _scan != null;

  /// The devices connected through `iot_link`.
  List<BleConnection> get connections => List.unmodifiable(_connections.values);

  /// Scans for devices and emits each one found. The stream closes after
  /// [timeout]; cancel the subscription to stop sooner.
  ///
  /// - [withServices] keeps devices that advertise one of these services.
  ///   The phone filters them, which saves battery, and iOS can only find
  ///   devices in the background this way.
  /// - [namePrefix] keeps devices whose name starts with it.
  /// - [manufacturerId] keeps devices that send manufacturer data with this
  ///   Bluetooth SIG company ID.
  /// - [allowDuplicates] emits a device every time it is seen (to follow its
  ///   signal strength) instead of once.
  ///
  /// Only one scan runs at a time: starting one stops the previous one.
  /// Errors, such as [BleErrorCode.bluetoothOff] or
  /// [BleErrorCode.permissionDenied], arrive on the stream as
  /// [BleException]s. Android ignores apps that start more than five scans
  /// in 30 seconds.
  Stream<BleScanResult> scan({
    List<String> withServices = const [],
    String? namePrefix,
    int? manufacturerId,
    Duration timeout = const Duration(seconds: 10),
    bool allowDuplicates = false,
  }) {
    late final _BleScan scan;
    final controller = StreamController<BleScanResult>(
      onListen: () => unawaited(_startScan(scan, withServices, timeout)),
      onCancel: () => scan.stop(),
    );
    scan = _BleScan(
      this,
      controller,
      namePrefix: namePrefix,
      manufacturerId: manufacturerId,
      allowDuplicates: allowDuplicates,
    );
    return controller.stream;
  }

  /// Stops the running scan, if any, and closes its stream.
  Future<void> stopScan() async => _scan?.stop();

  Future<void> _startScan(
    _BleScan scan,
    List<String> withServices,
    Duration timeout,
  ) async {
    final List<String> services;
    try {
      if (timeout <= Duration.zero) {
        throw const BleException(
          BleErrorCode.invalidArgument,
          'The scan timeout must be positive.',
        );
      }
      services = [for (final uuid in withServices) normalizeBleUuid(uuid)];
    } on BleException catch (error, stack) {
      scan.fail(error, stack);
      return;
    }

    final previous = _scan;
    _scan = scan;
    previous?.close();
    _listen();
    try {
      await _platform.startBleScan(
        serviceUuids: services,
        allowDuplicates: scan.allowDuplicates,
      );
    } on Object catch (error, stack) {
      scan.fail(error, stack);
      return;
    }
    if (scan.isStopped) {
      // Cancelled while the platform was starting; stop what it started.
      if (_scan == null) await _stopPlatformScan();
      return;
    }
    scan.timer = Timer(timeout, () => unawaited(scan.stop()));
  }

  Future<void> _stopPlatformScan() async {
    try {
      await _platform.stopBleScan();
    } on Object {
      // Stopping is best effort; Bluetooth may already be off.
    }
  }

  /// Connects to the device with [deviceId] (from a [BleScanResult]) and
  /// discovers its services.
  ///
  /// Returns the existing connection if the device is already connected.
  /// On iOS, the device must have been found by a scan, or connected
  /// before, since the app started.
  ///
  /// Throws a [BleException]: [BleErrorCode.timeout] when the device doesn't
  /// answer within [timeout], [BleErrorCode.connectionFailed] when the
  /// connection fails, and [BleErrorCode.busy] while another attempt to
  /// connect to the same device runs. Android sometimes fails a first
  /// attempt with status 133; trying again usually works.
  Future<BleConnection> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final id = deviceId.trim().toUpperCase();
    if (id.isEmpty) {
      throw const BleException(
        BleErrorCode.invalidArgument,
        'The device ID is empty.',
      );
    }
    if (timeout < const Duration(seconds: 1)) {
      throw const BleException(
        BleErrorCode.invalidArgument,
        'The timeout must be at least one second.',
      );
    }
    final existing = _connections[id];
    if (existing != null && existing.isConnected) return existing;
    if (!_connecting.add(id)) {
      throw BleException(BleErrorCode.busy, 'Already connecting to $id.');
    }
    _listen();
    _lostWhileConnecting.remove(id);
    try {
      final data = await _platform.connectBle(id, timeout: timeout);
      final connection = BleConnection._(this, id, data);
      if (_lostWhileConnecting.remove(id)) {
        connection._finish(BleDisconnectReason.lost);
      } else {
        _connections[id] = connection;
      }
      return connection;
    } finally {
      _connecting.remove(id);
    }
  }

  void _listen() {
    _events ??= _platform.bleEvents.listen(_onEvent, onError: (Object _) {});
  }

  void _onEvent(BleEvent event) {
    switch (event) {
      case BleAdapterStateChanged(:final state):
        _adapterStates.add(state);
        if (!state.isOn) {
          _scan?.fail(
            const BleException(
              BleErrorCode.bluetoothOff,
              'Bluetooth was turned off.',
            ),
          );
        }
      case BleScanResultReceived(:final result):
        _scan?.add(result);
      case BleScanFailed(:final error):
        _scan?.fail(error);
      case BleDeviceDisconnected(:final deviceId):
        final id = deviceId.toUpperCase();
        final connection = _connections.remove(id);
        if (connection != null) {
          connection._finish(
            connection._disconnecting
                ? BleDisconnectReason.requested
                : BleDisconnectReason.lost,
          );
        } else if (_connecting.contains(id)) {
          _lostWhileConnecting.add(id);
        }
      case BleNotificationReceived():
        _connections[event.deviceId.toUpperCase()]?._notify(event);
    }
  }

  /// Forgets all state, so tests start clean. Don't call this in apps.
  @visibleForTesting
  Future<void> resetForTesting() async {
    await _events?.cancel();
    _events = null;
    _scan?.close();
    _scan = null;
    for (final connection in _connections.values.toList()) {
      connection._finish(BleDisconnectReason.requested);
    }
    _connections.clear();
    _connecting.clear();
    _lostWhileConnecting.clear();
  }
}

class _BleScan {
  _BleScan(
    this._ble,
    this._controller, {
    required this.namePrefix,
    required this.manufacturerId,
    required this.allowDuplicates,
  });

  final IotBle _ble;
  final StreamController<BleScanResult> _controller;
  final String? namePrefix;
  final int? manufacturerId;
  final bool allowDuplicates;
  final Set<String> _seen = {};
  Timer? timer;
  bool isStopped = false;

  void add(BleScanResult result) {
    if (isStopped) return;
    final prefix = namePrefix;
    if (prefix != null && !(result.name?.startsWith(prefix) ?? false)) return;
    final company = manufacturerId;
    if (company != null && !result.manufacturerData.containsKey(company)) {
      return;
    }
    if (!allowDuplicates && !_seen.add(result.deviceId)) return;
    _controller.add(result);
  }

  void fail(Object error, [StackTrace? stack]) {
    if (isStopped) return;
    _controller.addError(error, stack);
    unawaited(stop());
  }

  /// Ends this scan and stops the platform's scan if it is the current one.
  Future<void> stop() async {
    final wasCurrent = identical(_ble._scan, this);
    close();
    if (wasCurrent) await _ble._stopPlatformScan();
  }

  /// Ends this scan without touching the platform.
  void close() {
    if (isStopped) return;
    isStopped = true;
    timer?.cancel();
    if (identical(_ble._scan, this)) _ble._scan = null;
    unawaited(_controller.close());
  }
}

/// A connection to a Bluetooth Low Energy device, made by
/// [IotBle.connect].
///
/// Services and characteristics are named by UUID, in any form
/// [normalizeBleUuid] accepts. Operations run one at a time, in the order
/// they are called, because the devices and platforms handle one at a time.
class BleConnection {
  BleConnection._(this._ble, this.deviceId, BleConnectionData data)
    : _mtu = data.mtu,
      _services = data.services;

  final IotBle _ble;
  final Completer<BleDisconnectReason> _ended =
      Completer<BleDisconnectReason>();
  final StreamController<BleConnectionState> _stateChanges =
      StreamController<BleConnectionState>.broadcast();
  final Map<String, Set<StreamController<Uint8List>>> _listeners = {};
  Future<void> _queue = Future<void>.value();
  bool _disconnecting = false;
  int _mtu;
  List<BleService> _services;

  IotLinkPlatform get _platform => IotLinkPlatform.instance;

  /// The device's ID, as given to [IotBle.connect] (in upper case).
  final String deviceId;

  /// The ATT MTU in bytes: the largest packet the connection carries. A
  /// single write without response can carry `mtu - 3` bytes.
  int get mtu => _mtu;

  /// The largest value a single write without response can carry.
  int get maxWriteLength => _mtu - 3;

  /// The device's services, as last discovered.
  List<BleService> get services => _services;

  /// Whether the connection is still open.
  bool get isConnected => !_ended.isCompleted;

  /// The current state.
  BleConnectionState get state => isConnected
      ? BleConnectionState.connected
      : BleConnectionState.disconnected;

  /// Emits [BleConnectionState.disconnected] when the connection ends, then
  /// closes.
  Stream<BleConnectionState> get stateChanges => _stateChanges.stream;

  /// Completes when the connection ends, with the reason.
  Future<BleDisconnectReason> get disconnected => _ended.future;

  /// Finds a service by UUID, or returns `null`.
  BleService? service(String serviceUuid) {
    final uuid = normalizeBleUuid(serviceUuid);
    for (final service in _services) {
      if (service.uuid == uuid) return service;
    }
    return null;
  }

  /// Finds a characteristic by service and characteristic UUID, or returns
  /// `null`.
  BleCharacteristic? characteristic(
    String serviceUuid,
    String characteristicUuid,
  ) {
    final uuid = normalizeBleUuid(characteristicUuid);
    for (final characteristic
        in service(serviceUuid)?.characteristics ??
            const <BleCharacteristic>[]) {
      if (characteristic.uuid == uuid) return characteristic;
    }
    return null;
  }

  /// Discovers the device's services again, for devices that change them.
  Future<List<BleService>> discoverServices() => _serial(() async {
    return _services = await _platform.discoverBleServices(deviceId);
  });

  /// Asks for an ATT MTU of [mtu] bytes (23 to 517) and returns the MTU in
  /// use afterwards, which may be lower.
  ///
  /// Android starts every connection at 23 bytes, so ask for more before
  /// sending large values. iOS negotiates the MTU itself, so there this
  /// returns the current MTU.
  Future<int> requestMtu(int mtu) {
    if (mtu < 23 || mtu > 517) {
      return Future.error(
        BleException(
          BleErrorCode.invalidArgument,
          'The MTU must be between 23 and 517; got $mtu.',
        ),
      );
    }
    return _serial(() async {
      return _mtu = await _platform.requestBleMtu(deviceId, mtu);
    });
  }

  /// Reads a characteristic's value.
  Future<Uint8List> read(String serviceUuid, String characteristicUuid) =>
      _attributeOperation(
        serviceUuid,
        characteristicUuid,
        (properties) => properties.read,
        'reading',
        (service, characteristic) =>
            _platform.readBleCharacteristic(deviceId, service, characteristic),
      );

  /// Writes [value] to a characteristic.
  ///
  /// With [withResponse] (the default) the device confirms the write, and
  /// values up to 512 bytes are sent in several packets automatically.
  /// Without it, writes are faster but unconfirmed, and [value] must fit in
  /// one packet ([maxWriteLength] bytes); use [writeInChunks] for longer
  /// values.
  Future<void> write(
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    bool withResponse = true,
  }) {
    final limit = withResponse ? 512 : maxWriteLength;
    if (value.length > limit) {
      return Future.error(
        BleException(
          BleErrorCode.invalidArgument,
          'The value is ${value.length} bytes; a single write '
          '${withResponse ? 'with' : 'without'} response takes at most '
          '$limit. Use writeInChunks.',
        ),
      );
    }
    return _attributeOperation(
      serviceUuid,
      characteristicUuid,
      (properties) =>
          withResponse ? properties.write : properties.writeWithoutResponse,
      withResponse ? 'writing' : 'writing without response',
      (service, characteristic) => _platform.writeBleCharacteristic(
        deviceId,
        service,
        characteristic,
        Uint8List.fromList(value),
        withResponse: withResponse,
      ),
    );
  }

  /// Writes [value] as a series of writes of at most [chunkSize] bytes
  /// ([maxWriteLength] by default), for devices that reassemble long values
  /// themselves.
  ///
  /// The chunks are sent back to back; no other operation on this
  /// connection runs in between.
  Future<void> writeInChunks(
    String serviceUuid,
    String characteristicUuid,
    List<int> value, {
    bool withResponse = true,
    int? chunkSize,
  }) {
    final size = chunkSize ?? maxWriteLength;
    final limit = withResponse ? 512 : maxWriteLength;
    if (size < 1 || size > limit) {
      return Future.error(
        BleException(
          BleErrorCode.invalidArgument,
          'The chunk size must be between 1 and $limit; got $size.',
        ),
      );
    }
    final bytes = Uint8List.fromList(value);
    return _attributeOperation(
      serviceUuid,
      characteristicUuid,
      (properties) =>
          withResponse ? properties.write : properties.writeWithoutResponse,
      withResponse ? 'writing' : 'writing without response',
      (service, characteristic) async {
        for (var start = 0; start < bytes.length; start += size) {
          if (!isConnected) throw _disconnectedError;
          final end = start + size < bytes.length ? start + size : bytes.length;
          await _platform.writeBleCharacteristic(
            deviceId,
            service,
            characteristic,
            Uint8List.sublistView(bytes, start, end),
            withResponse: withResponse,
          );
        }
      },
    );
  }

  /// Turns on notifications (or indications) for a characteristic and
  /// emits each value the device sends.
  ///
  /// Notifications stay on while anyone listens; cancelling the last
  /// subscription turns them off. The stream closes when the connection
  /// ends.
  Stream<Uint8List> subscribe(String serviceUuid, String characteristicUuid) {
    late final StreamController<Uint8List> controller;
    String? key;
    String? service;
    String? characteristic;
    var cancelled = false;

    Future<void> start() async {
      try {
        service = normalizeBleUuid(serviceUuid);
        characteristic = normalizeBleUuid(characteristicUuid);
        _requireProperty(
          service!,
          characteristic!,
          (properties) => properties.canSubscribe,
          'notifications',
        );
        if (!isConnected) throw _disconnectedError;
        if (cancelled) return;
        key = '$service|$characteristic';
        final listeners = _listeners.putIfAbsent(key!, () => {});
        listeners.add(controller);
        if (listeners.length == 1) {
          await _serial(
            () => _platform.setBleNotify(
              deviceId,
              service!,
              characteristic!,
              enabled: true,
            ),
          );
        }
      } on Object catch (error, stack) {
        _removeListener(key, controller);
        controller.addError(error, stack);
        unawaited(controller.close());
      }
    }

    Future<void> stop() async {
      cancelled = true;
      final lastListener = _removeListener(key, controller);
      if (lastListener && isConnected) {
        try {
          await _serial(
            () => _platform.setBleNotify(
              deviceId,
              service!,
              characteristic!,
              enabled: false,
            ),
          );
        } on Object {
          // The device may have gone; nothing left to turn off.
        }
      }
    }

    controller = StreamController<Uint8List>(
      onListen: () => unawaited(start()),
      onCancel: stop,
    );
    return controller.stream;
  }

  /// Reads the device's signal strength in dBm.
  Future<int> readRssi() => _serial(() => _platform.readBleRssi(deviceId));

  /// Disconnects from the device. Calling this more than once is safe.
  Future<void> disconnect() async {
    if (!isConnected) return;
    _disconnecting = true;
    try {
      await _platform.disconnectBle(deviceId);
    } finally {
      if (identical(_ble._connections[deviceId], this)) {
        _ble._connections.remove(deviceId);
      }
      _finish(BleDisconnectReason.requested);
    }
  }

  static const BleException _disconnectedError = BleException(
    BleErrorCode.disconnected,
    'The device is disconnected.',
  );

  /// Runs [action] after every operation queued before it.
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) {
      if (!isConnected) throw _disconnectedError;
      return action();
    });
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<T> _attributeOperation<T>(
    String serviceUuid,
    String characteristicUuid,
    bool Function(BleCharacteristicProperties properties) allowed,
    String operation,
    Future<T> Function(String service, String characteristic) action,
  ) {
    try {
      final service = normalizeBleUuid(serviceUuid);
      final characteristic = normalizeBleUuid(characteristicUuid);
      _requireProperty(service, characteristic, allowed, operation);
      return _serial(() => action(service, characteristic));
    } on BleException catch (error) {
      return Future.error(error);
    }
  }

  void _requireProperty(
    String service,
    String characteristic,
    bool Function(BleCharacteristicProperties properties) allowed,
    String operation,
  ) {
    // Without discovered services there is nothing to check against.
    if (_services.isEmpty) return;
    final found = this.characteristic(service, characteristic);
    if (found == null) {
      throw BleException(
        BleErrorCode.attributeNotFound,
        'The device has no characteristic $characteristic in service '
        '$service.',
      );
    }
    if (!allowed(found.properties)) {
      throw BleException(
        BleErrorCode.operationNotSupported,
        'Characteristic $characteristic doesn\'t allow $operation. It '
        'allows: ${found.properties}.',
      );
    }
  }

  /// Removes [controller] and reports whether it was the last listener.
  bool _removeListener(String? key, StreamController<Uint8List> controller) {
    if (key == null) return false;
    final listeners = _listeners[key];
    if (listeners == null || !listeners.remove(controller)) return false;
    if (listeners.isNotEmpty) return false;
    _listeners.remove(key);
    return true;
  }

  void _notify(BleNotificationReceived event) {
    final listeners =
        _listeners['${event.serviceUuid}|${event.characteristicUuid}'];
    if (listeners == null) return;
    for (final controller in listeners.toList()) {
      if (!controller.isClosed) controller.add(event.value);
    }
  }

  void _finish(BleDisconnectReason reason) {
    if (_ended.isCompleted) return;
    _ended.complete(reason);
    _stateChanges.add(BleConnectionState.disconnected);
    unawaited(_stateChanges.close());
    final listeners = _listeners.values.expand((set) => set).toList();
    _listeners.clear();
    for (final controller in listeners) {
      unawaited(controller.close());
    }
  }

  @override
  String toString() =>
      'BleConnection(deviceId: $deviceId, connected: $isConnected, '
      'mtu: $mtu)';
}
