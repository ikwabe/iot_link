
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iot_link/iot_link.dart';
import 'package:iot_link/iot_link_method_channel.dart';
import 'package:iot_link/iot_link_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final platform = MethodChannelIotLink();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  void answer(Object? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(platform.methodChannel, (call) async {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(calls.clear);
  tearDown(
    () => messenger.setMockMethodCallHandler(platform.methodChannel, null),
  );

  test('connectBle sends the device ID and reads the services', () async {
    answer(
      (_) => {
        'mtu': 185,
        'services': [
          {
            'uuid': '180D',
            'characteristics': [
              {
                'uuid': '2A37',
                'properties': ['notify', 'read'],
              },
              {'uuid': 'not-a-uuid', 'properties': <String>[]},
            ],
          },
        ],
      },
    );

    final data = await platform.connectBle(
      'AA:BB:CC:DD:EE:FF',
      timeout: const Duration(seconds: 12),
    );

    expect(calls.single.method, 'ble.connect');
    expect(calls.single.arguments, {
      'deviceId': 'AA:BB:CC:DD:EE:FF',
      'timeoutMs': 12000,
    });
    expect(data.mtu, 185);
    final characteristic = data.services.single.characteristics.single;
    expect(characteristic.uuid, '00002a37-0000-1000-8000-00805f9b34fb');
    expect(characteristic.serviceUuid, '0000180d-0000-1000-8000-00805f9b34fb');
    expect(characteristic.properties.notify, isTrue);
    expect(characteristic.properties.write, isFalse);
  });

  test('writes send bytes and the write type', () async {
    answer((_) => null);

    await platform.writeBleCharacteristic(
      'ID',
      's',
      'c',
      Uint8List.fromList([1, 2, 3]),
      withResponse: false,
    );

    expect(calls.single.method, 'ble.write');
    expect(calls.single.arguments, {
      'deviceId': 'ID',
      'service': 's',
      'characteristic': 'c',
      'value': [1, 2, 3],
      'withResponse': false,
    });
  });

  test('platform error codes become BleErrorCodes', () async {
    answer(
      (_) => throw PlatformException(code: 'bluetoothOff', message: 'Off'),
    );
    await expectLater(
      platform.getBleAdapterState(),
      throwsA(
        isA<BleException>()
            .having((e) => e.code, 'code', BleErrorCode.bluetoothOff)
            .having((e) => e.message, 'message', 'Off'),
      ),
    );

    answer((_) => throw PlatformException(code: 'gattError', details: 133));
    await expectLater(
      platform.readBleRssi('ID'),
      throwsA(
        isA<BleException>()
            .having((e) => e.code, 'code', BleErrorCode.gattError)
            .having((e) => e.details, 'details', 133),
      ),
    );
  });

  test('parseBleEvent reads scan results', () {
    final event = parseBleEvent({
      'event': 'scanResult',
      'deviceId': 'AA:BB:CC:DD:EE:FF',
      'name': 'Sensor',
      'rssi': -61,
      'serviceUuids': ['180D', 'bogus'],
      'manufacturerData': {
        0x004c: Uint8List.fromList([1, 2]),
      },
      'serviceData': {
        'feaa': Uint8List.fromList([3]),
      },
      'connectable': true,
      'txPowerLevel': -8,
    });

    final result = (event! as BleScanResultReceived).result;
    expect(result.deviceId, 'AA:BB:CC:DD:EE:FF');
    expect(result.name, 'Sensor');
    expect(result.rssi, -61);
    expect(result.serviceUuids, ['0000180d-0000-1000-8000-00805f9b34fb']);
    expect(result.manufacturerData[0x004c], [1, 2]);
    expect(result.serviceData.keys, ['0000feaa-0000-1000-8000-00805f9b34fb']);
    expect(result.connectable, isTrue);
    expect(result.txPowerLevel, -8);
  });

  test('parseBleEvent reads the other events', () {
    expect(
      (parseBleEvent({'event': 'adapterState', 'state': 'off'})!
              as BleAdapterStateChanged)
          .state,
      BleAdapterState.off,
    );
    expect(
      (parseBleEvent({'event': 'disconnected', 'deviceId': 'X'})!
              as BleDeviceDisconnected)
          .deviceId,
      'X',
    );
    final notification =
        parseBleEvent({
              'event': 'notification',
              'deviceId': 'X',
              'service': '180D',
              'characteristic': '2A37',
              'value': Uint8List.fromList([9]),
            })!
            as BleNotificationReceived;
    expect(notification.characteristicUuid, startsWith('00002a37'));
    expect(notification.value, [9]);
    final failure =
        parseBleEvent({'event': 'scanFailed', 'code': 6, 'message': 'Slow'})!
            as BleScanFailed;
    expect(failure.error.message, 'Slow');
  });

  test('parseBleEvent ignores unknown and malformed events', () {
    expect(parseBleEvent('scanResult'), isNull);
    expect(parseBleEvent({'event': 'somethingNew'}), isNull);
    expect(parseBleEvent({'event': 'disconnected'}), isNull);
    expect(parseBleEvent({'event': 'scanResult', 'rssi': -40}), isNull);
    expect(parseBleEvent({'event': 'notification', 'deviceId': 'X'}), isNull);
  });

  test('a missing platform implementation is reported as unsupported', () {
    expect(
      platform.checkBlePermission(),
      throwsA(
        isA<BleException>().having(
          (e) => e.code,
          'code',
          BleErrorCode.unsupported,
        ),
      ),
    );
  });
}
