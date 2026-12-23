import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:iot_link/iot_link.dart';
import 'package:iot_link/iot_link_platform_interface.dart';
import 'package:iot_link/src/ble/improv.dart';

const deviceId = 'AA:BB:CC:DD:EE:FF';
const heartRate = '0000180d-0000-1000-8000-00805f9b34fb';
const measurement = '00002a37-0000-1000-8000-00805f9b34fb';
const control = '00002a39-0000-1000-8000-00805f9b34fb';

const heartRateService = BleService(
  uuid: heartRate,
  characteristics: [
    BleCharacteristic(
      serviceUuid: heartRate,
      uuid: measurement,
      properties: BleCharacteristicProperties(notify: true),
    ),
    BleCharacteristic(
      serviceUuid: heartRate,
      uuid: control,
      properties: BleCharacteristicProperties(
        read: true,
        write: true,
        writeWithoutResponse: true,
      ),
    ),
  ],
);

BleService improvService() {
  BleCharacteristic characteristic(
    String uuid,
    BleCharacteristicProperties properties,
  ) => BleCharacteristic(
    serviceUuid: ImprovProvisioner.serviceUuid,
    uuid: uuid,
    properties: properties,
  );
  const readNotify = BleCharacteristicProperties(read: true, notify: true);
  return BleService(
    uuid: ImprovProvisioner.serviceUuid,
    characteristics: [
      characteristic(ImprovProvisioner.currentStateUuid, readNotify),
      characteristic(ImprovProvisioner.errorStateUuid, readNotify),
      characteristic(
        ImprovProvisioner.rpcCommandUuid,
        const BleCharacteristicProperties(write: true),
      ),
      characteristic(ImprovProvisioner.rpcResultUuid, readNotify),
      characteristic(
        ImprovProvisioner.capabilitiesUuid,
        const BleCharacteristicProperties(read: true),
      ),
    ],
  );
}

class FakeBlePlatform extends IotLinkPlatform {
  final StreamController<BleEvent> events =
      StreamController<BleEvent>.broadcast();
  final List<String> calls = [];
  final List<Uint8List> writes = [];
  final Map<String, List<int>> reads = {};
  BleConnectionData connectData = const BleConnectionData(
    mtu: 23,
    services: [heartRateService],
  );
  Completer<void>? connectGate;
  Completer<void>? writeGate;
  void Function(String characteristic, Uint8List value)? onWrite;

  void notify(String service, String characteristic, List<int> value) =>
      events.add(
        BleNotificationReceived(
          deviceId: deviceId,
          serviceUuid: service,
          characteristicUuid: characteristic,
          value: Uint8List.fromList(value),
        ),
      );

  @override
  Stream<BleEvent> get bleEvents => events.stream;

  @override
  Future<void> startBleScan({
    required List<String> serviceUuids,
    required bool allowDuplicates,
  }) async => calls.add('startScan:${serviceUuids.join(',')}');

  @override
  Future<void> stopBleScan() async => calls.add('stopScan');

  @override
  Future<BleConnectionData> connectBle(
    String deviceId, {
    required Duration timeout,
  }) async {
    calls.add('connect:$deviceId');
    await connectGate?.future;
    return connectData;
  }

  @override
  Future<void> disconnectBle(String deviceId) async =>
      calls.add('disconnect:$deviceId');

  @override
  Future<Uint8List> readBleCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    calls.add('read:$characteristicUuid');
    return Uint8List.fromList(reads[characteristicUuid] ?? const []);
  }

  @override
  Future<void> writeBleCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  }) async {
    calls.add('write:$characteristicUuid:${value.length}:$withResponse');
    writes.add(Uint8List.fromList(value));
    await writeGate?.future;
    onWrite?.call(characteristicUuid, value);
  }

  @override
  Future<void> setBleNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enabled,
  }) async => calls.add('notify:$characteristicUuid:$enabled');

  @override
  Future<int> requestBleMtu(String deviceId, int mtu) async {
    calls.add('mtu:$mtu');
    return mtu;
  }
}

Matcher bleError(BleErrorCode code) =>
    throwsA(isA<BleException>().having((e) => e.code, 'code', code));

BleScanResult found(
  String id, {
  String? name,
  Map<int, Uint8List> manufacturerData = const {},
}) => BleScanResult(
  deviceId: id,
  rssi: -50,
  name: name,
  manufacturerData: manufacturerData,
);

/// Lets pending events and microtasks run.
Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeBlePlatform platform;
  final ble = IotBle.instance;

  setUp(() async {
    platform = FakeBlePlatform();
    IotLinkPlatform.instance = platform;
    await ble.resetForTesting();
  });

  group('normalizeBleUuid', () {
    test('expands short UUIDs with the Bluetooth base UUID', () {
      expect(normalizeBleUuid('180D'), heartRate);
      expect(normalizeBleUuid('0x180d'), heartRate);
      expect(normalizeBleUuid('0000180d'), heartRate);
    });

    test('lowercases and adds dashes to 128-bit UUIDs', () {
      expect(
        normalizeBleUuid('00467768-6228-2272-4663-277478268000'),
        ImprovProvisioner.serviceUuid,
      );
      expect(
        normalizeBleUuid('0046776862282272466327747826800A'),
        '00467768-6228-2272-4663-27747826800a',
      );
    });

    test('rejects anything else', () {
      for (final bad in ['', '18', '180g', '1234-5678', 'heart-rate']) {
        expect(
          () => normalizeBleUuid(bad),
          bleError(BleErrorCode.invalidArgument),
        );
      }
    });
  });

  group('scan', () {
    test('filters by name and manufacturer, once per device', () async {
      final ids = <String>[];
      final done = Completer<void>();
      ble
          .scan(
            namePrefix: 'Dev',
            manufacturerId: 0x02e5,
            withServices: ['180d'],
          )
          .listen((result) => ids.add(result.deviceId), onDone: done.complete);
      await settle();
      final data = {0x02e5: Uint8List(1)};
      for (final result in [
        found('A', name: 'Device A', manufacturerData: data),
        found('A', name: 'Device A', manufacturerData: data),
        found('B', name: 'Other', manufacturerData: data),
        found('C', name: 'Device C'),
        found('D'),
      ]) {
        platform.events.add(BleScanResultReceived(result));
      }
      await settle();
      await ble.stopScan();
      await done.future;

      expect(ids, ['A']);
      expect(platform.calls, ['startScan:$heartRate', 'stopScan']);
      expect(ble.isScanning, isFalse);
    });

    test('allowDuplicates reports every sighting', () async {
      final ids = <String>[];
      final subscription = ble
          .scan(allowDuplicates: true)
          .listen((result) => ids.add(result.deviceId));
      await settle();
      platform.events
        ..add(BleScanResultReceived(found('A')))
        ..add(BleScanResultReceived(found('A')));
      await settle();
      await subscription.cancel();

      expect(ids, ['A', 'A']);
      expect(platform.calls.last, 'stopScan');
    });

    test('stops by itself after the timeout', () async {
      final done = Completer<void>();
      ble
          .scan(timeout: const Duration(milliseconds: 50))
          .listen(null, onDone: done.complete);

      await done.future.timeout(const Duration(seconds: 2));
      expect(platform.calls, ['startScan:', 'stopScan']);
    });

    test('a new scan ends the previous one', () async {
      var firstDone = false;
      ble.scan().listen(null, onDone: () => firstDone = true);
      await settle();
      final second = ble.scan().listen(null);
      await settle();

      expect(firstDone, isTrue);
      expect(ble.isScanning, isTrue);
      await second.cancel();
      expect(platform.calls, ['startScan:', 'startScan:', 'stopScan']);
    });

    test('reports platform failures and Bluetooth turning off', () async {
      final errors = <Object>[];
      ble.scan().listen(null, onError: errors.add);
      await settle();
      platform.events.add(const BleAdapterStateChanged(BleAdapterState.off));
      await settle();

      expect(errors.single, isA<BleException>());
      expect((errors.single as BleException).code, BleErrorCode.bluetoothOff);
      expect(ble.isScanning, isFalse);
    });

    test('rejects malformed service UUIDs on the stream', () async {
      await expectLater(
        ble.scan(withServices: ['nope']),
        emitsError(isA<BleException>()),
      );
      expect(platform.calls, isEmpty);
    });
  });

  group('connect', () {
    test('returns a connection with the discovered services', () async {
      final connection = await ble.connect('aa:bb:cc:dd:ee:ff');

      expect(connection.deviceId, deviceId);
      expect(connection.isConnected, isTrue);
      expect(connection.mtu, 23);
      expect(connection.maxWriteLength, 20);
      expect(
        connection.characteristic('180D', '2A37')?.properties.notify,
        isTrue,
      );
      expect(await ble.connect(deviceId), same(connection));
      expect(platform.calls, ['connect:$deviceId']);
      expect(ble.connections, [connection]);
    });

    test('a second attempt while connecting is busy', () async {
      platform.connectGate = Completer<void>();
      final first = ble.connect(deviceId);

      await expectLater(ble.connect(deviceId), bleError(BleErrorCode.busy));
      platform.connectGate!.complete();
      await first;
    });

    test('a dropped connection ends as lost', () async {
      final connection = await ble.connect(deviceId);
      final states = <BleConnectionState>[];
      connection.stateChanges.listen(states.add);

      platform.events.add(const BleDeviceDisconnected(deviceId));

      expect(await connection.disconnected, BleDisconnectReason.lost);
      await settle();
      expect(states, [BleConnectionState.disconnected]);
      expect(connection.state, BleConnectionState.disconnected);
      expect(ble.connections, isEmpty);
      await expectLater(
        connection.read(heartRate, control),
        bleError(BleErrorCode.disconnected),
      );
    });

    test('disconnect ends the connection as requested', () async {
      final connection = await ble.connect(deviceId);

      await connection.disconnect();
      await connection.disconnect();

      expect(await connection.disconnected, BleDisconnectReason.requested);
      expect(platform.calls, ['connect:$deviceId', 'disconnect:$deviceId']);
    });

    test('a drop during connecting is reported once connected', () async {
      platform.connectGate = Completer<void>();
      final pending = ble.connect(deviceId);
      await settle();
      platform.events.add(const BleDeviceDisconnected(deviceId));
      await settle();
      platform.connectGate!.complete();

      final connection = await pending;
      expect(connection.isConnected, isFalse);
      expect(await connection.disconnected, BleDisconnectReason.lost);
      expect(ble.connections, isEmpty);
    });
  });

  group('operations', () {
    late BleConnection connection;

    setUp(() async {
      connection = await ble.connect(deviceId);
      platform.calls.clear();
    });

    test('run one at a time, in order', () async {
      platform.writeGate = Completer<void>();
      final write = connection.write(heartRate, control, [1]);
      final read = connection.read(heartRate, control);
      await settle();
      expect(platform.calls, ['write:$control:1:true']);

      platform.writeGate!.complete();
      await write;
      await read;
      expect(platform.calls, ['write:$control:1:true', 'read:$control']);
    });

    test('writeInChunks splits at maxWriteLength', () async {
      final value = List<int>.generate(50, (i) => i);

      await connection.writeInChunks(
        heartRate,
        control,
        value,
        withResponse: false,
      );

      expect(platform.writes.map((chunk) => chunk.length), [20, 20, 10]);
      expect(platform.writes.expand((chunk) => chunk), value);
    });

    test('writeInChunks keeps its chunks together', () async {
      final chunks = connection.writeInChunks(
        heartRate,
        control,
        List.filled(9, 7),
        chunkSize: 4,
      );
      final read = connection.read(heartRate, control);
      await Future.wait([chunks, read]);

      expect(platform.calls, [
        'write:$control:4:true',
        'write:$control:4:true',
        'write:$control:1:true',
        'read:$control',
      ]);
    });

    test('requestMtu updates the write limit', () async {
      expect(await connection.requestMtu(185), 185);
      expect(connection.maxWriteLength, 182);
      await expectLater(
        connection.requestMtu(600),
        bleError(BleErrorCode.invalidArgument),
      );
    });

    test('check lengths, UUIDs and characteristic properties', () async {
      await expectLater(
        connection.write(
          heartRate,
          control,
          List.filled(21, 0),
          withResponse: false,
        ),
        bleError(BleErrorCode.invalidArgument),
      );
      await expectLater(
        connection.write(heartRate, control, List.filled(513, 0)),
        bleError(BleErrorCode.invalidArgument),
      );
      await expectLater(
        connection.write(heartRate, measurement, [1]),
        bleError(BleErrorCode.operationNotSupported),
      );
      await expectLater(
        connection.read(heartRate, '2a00'),
        bleError(BleErrorCode.attributeNotFound),
      );
      await expectLater(
        connection.read('heart', control),
        bleError(BleErrorCode.invalidArgument),
      );
      expect(platform.calls, isEmpty);
    });

    test('subscribe turns notifications on once and off after the last '
        'listener', () async {
      final first = <int>[];
      final second = <int>[];
      final a = connection
          .subscribe('180d', '2a37')
          .listen((value) => first.add(value.single));
      final b = connection
          .subscribe(heartRate, measurement)
          .listen((value) => second.add(value.single));
      await settle();
      platform.notify(heartRate, measurement, [72]);
      await settle();

      await a.cancel();
      expect(platform.calls, ['notify:$measurement:true']);
      await b.cancel();
      expect(platform.calls, [
        'notify:$measurement:true',
        'notify:$measurement:false',
      ]);
      expect(first, [72]);
      expect(second, [72]);
    });

    test('subscribe rejects characteristics without notifications', () async {
      await expectLater(
        connection.subscribe(heartRate, control),
        emitsError(
          isA<BleException>().having(
            (e) => e.code,
            'code',
            BleErrorCode.operationNotSupported,
          ),
        ),
      );
    });

    test('subscriptions close when the device disconnects', () async {
      final done = Completer<void>();
      connection
          .subscribe(heartRate, measurement)
          .listen(null, onDone: done.complete);
      await settle();

      platform.events.add(const BleDeviceDisconnected(deviceId));

      await done.future.timeout(const Duration(seconds: 1));
    });
  });

  group('Improv', () {
    test('encodes Wi-Fi settings with a checksum', () {
      final packet = encodeImprovWifiSettings('Home', 'secret12');

      expect(packet.sublist(0, 2), [0x01, 1 + 4 + 1 + 8]);
      expect(packet.sublist(2, packet.length - 1), [
        4,
        ...utf8.encode('Home'),
        8,
        ...utf8.encode('secret12'),
      ]);
      final sum = packet
          .sublist(0, packet.length - 1)
          .fold<int>(0, (total, byte) => total + byte);
      expect(packet.last, sum & 0xff);
      expect(encodeImprovCommand(0x02, const []), [0x02, 0x00, 0x02]);
    });

    test('rejects SSIDs and passwords that are too long', () {
      expect(
        () => encodeImprovWifiSettings('', 'x'),
        bleError(BleErrorCode.invalidArgument),
      );
      expect(
        () => encodeImprovWifiSettings('x' * 33, 'x'),
        bleError(BleErrorCode.invalidArgument),
      );
      expect(
        () => encodeImprovWifiSettings('Home', 'x' * 65),
        bleError(BleErrorCode.invalidArgument),
      );
    });

    test('decodes results and rejects bad checksums', () {
      final url = utf8.encode('http://192.168.1.50');
      final body = [0x01, url.length + 1, url.length, ...url];
      final checksum = body.fold<int>(0, (total, byte) => total + byte) & 0xff;

      final result = decodeImprovResult([...body, checksum]);
      expect(result?.command, 0x01);
      expect(result?.strings, ['http://192.168.1.50']);
      expect(decodeImprovResult([...body, checksum ^ 1]), isNull);
      expect(decodeImprovResult([0x01, 9, 1]), isNull);
    });

    group('provision', () {
      late BleConnection connection;
      late List<int> received;

      List<int> resultPacket(List<String> strings) {
        final data = [
          for (final value in strings) ...[
            utf8.encode(value).length,
            ...utf8.encode(value),
          ],
        ];
        final body = [0x01, data.length, ...data];
        return [...body, body.fold<int>(0, (total, b) => total + b) & 0xff];
      }

      setUp(() async {
        platform.connectData = BleConnectionData(
          mtu: 23,
          services: [improvService()],
        );
        platform.reads[ImprovProvisioner.currentStateUuid] = [0x02];
        received = [];
        connection = await ble.connect(deviceId);
      });

      /// Calls [whenComplete] once the whole command has been written.
      void onCommand(void Function() whenComplete) {
        platform.onWrite = (characteristic, value) {
          if (characteristic != ImprovProvisioner.rpcCommandUuid) return;
          received.addAll(value);
          if (received.length >= 3 && received.length == received[1] + 3) {
            whenComplete();
          }
        };
      }

      test('sends the credentials and returns the device URL', () async {
        onCommand(() {
          platform
            ..notify(
              ImprovProvisioner.serviceUuid,
              ImprovProvisioner.currentStateUuid,
              [0x03],
            )
            ..notify(
              ImprovProvisioner.serviceUuid,
              ImprovProvisioner.currentStateUuid,
              [0x04],
            )
            ..notify(
              ImprovProvisioner.serviceUuid,
              ImprovProvisioner.rpcResultUuid,
              resultPacket(['http://192.168.1.50']),
            );
        });

        final result = await ImprovProvisioner(
          connection,
        ).provision(ssid: 'Home', password: 'secret12');

        expect(result.urls, ['http://192.168.1.50']);
        expect(received, encodeImprovWifiSettings('Home', 'secret12'));
        expect(platform.writes.every((chunk) => chunk.length <= 20), isTrue);
        final notifyCalls = platform.calls.where((c) => c.startsWith('notify'));
        expect(notifyCalls.where((c) => c.endsWith('true')), hasLength(3));
        expect(notifyCalls.where((c) => c.endsWith('false')), hasLength(3));
      });

      test('reports a device that can\'t join the network', () async {
        onCommand(() {
          platform.notify(
            ImprovProvisioner.serviceUuid,
            ImprovProvisioner.errorStateUuid,
            [0x03],
          );
        });

        await expectLater(
          ImprovProvisioner(
            connection,
          ).provision(ssid: 'Home', password: 'wrong-password'),
          throwsA(
            isA<ImprovException>().having(
              (e) => e.code,
              'code',
              ImprovErrorCode.unableToConnect,
            ),
          ),
        );
      });

      test('waits for authorization before sending', () async {
        platform.reads[ImprovProvisioner.currentStateUuid] = [0x01];
        onCommand(() {
          platform.notify(
            ImprovProvisioner.serviceUuid,
            ImprovProvisioner.currentStateUuid,
            [0x04],
          );
        });

        final pending = ImprovProvisioner(
          connection,
        ).provision(ssid: 'Home', password: 'secret12');
        await settle();
        expect(received, isEmpty);

        platform.notify(
          ImprovProvisioner.serviceUuid,
          ImprovProvisioner.currentStateUuid,
          [0x02],
        );
        final result = await pending;
        expect(result.urls, isEmpty);
        expect(received, isNotEmpty);
      });

      test('times out when the device never confirms', () async {
        await expectLater(
          ImprovProvisioner(connection).provision(
            ssid: 'Home',
            password: 'secret12',
            timeout: const Duration(milliseconds: 100),
          ),
          bleError(BleErrorCode.timeout),
        );
      });

      test('refuses devices without the Improv service', () async {
        await connection.disconnect();
        platform.connectData = const BleConnectionData(
          mtu: 23,
          services: [heartRateService],
        );
        final other = await ble.connect(deviceId);

        expect(ImprovProvisioner(other).isSupported, isFalse);
        await expectLater(
          ImprovProvisioner(other).provision(ssid: 'Home', password: 'x'),
          bleError(BleErrorCode.attributeNotFound),
        );
      });
    });
  });
}
