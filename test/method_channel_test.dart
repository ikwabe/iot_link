import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iot_link/iot_link.dart';
import 'package:iot_link/iot_link_method_channel.dart';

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

  tearDown(() {
    messenger.setMockMethodCallHandler(platform.methodChannel, null);
    messenger.setMockStreamHandler(platform.wifiEventChannel, null);
  });

  test('connectToDevice sends every argument and reads the session', () async {
    answer(
      (_) => {
        'sessionId': 4,
        'ssid': 'Device',
        'bssid': 'A:B:C:D:E:F',
        'ipAddress': '192.168.4.2',
        'gateway': '192.168.4.1',
      },
    );

    final session = await platform.connectToDevice(
      ssid: 'Device',
      password: 'password1',
      security: WifiSecurity.wpa3,
      bssid: 'aa:bb:cc:dd:ee:ff',
      timeout: const Duration(seconds: 20),
      routeTraffic: false,
      iosJoinOnce: true,
    );

    expect(calls.single.method, 'wifi.connect');
    expect(calls.single.arguments, {
      'ssid': 'Device',
      'password': 'password1',
      'security': 'wpa3',
      'bssid': 'aa:bb:cc:dd:ee:ff',
      'timeoutMs': 20000,
      'routeTraffic': false,
      'joinOnce': true,
    });
    expect(session.id, 4);
    expect(session.bssid, '0a:0b:0c:0d:0e:0f');
    expect(session.ipAddress, '192.168.4.2');
    expect(session.gateway, '192.168.4.1');
  });

  test(
    'getCurrentNetwork treats empty and placeholder values as unknown',
    () async {
      answer(
        (_) => {
          'ssid': '',
          'bssid': '02:00:00:00:00:00',
          'ipAddress': '10.0.0.5',
          'gateway': null,
        },
      );

      final network = await platform.getCurrentNetwork();

      expect(network, const WifiNetworkInfo(ipAddress: '10.0.0.5'));
      expect(network.isConnected, isTrue);
    },
  );

  test('scanWifiNetworks reads each result', () async {
    answer(
      (call) => [
        {
          'ssid': 'Device',
          'bssid': 'AA:BB:CC:DD:EE:FF',
          'rssi': -52,
          'frequency': 2412,
          'security': 'wpa2',
        },
        {'ssid': 'Cafe', 'bssid': 'aa:bb:cc:dd:ee:00', 'security': 'something'},
      ],
    );

    final results = await platform.scanWifiNetworks(
      timeout: const Duration(seconds: 8),
    );

    expect(calls.single.arguments, {'timeoutMs': 8000});
    expect(results.first.bssid, 'aa:bb:cc:dd:ee:ff');
    expect(results.first.rssi, -52);
    expect(results.first.security, WifiSecurity.wpa2);
    expect(results.last.security, WifiSecurity.unknown);
    expect(results.last.rssi, -100);
  });

  test('permission statuses are parsed', () async {
    answer((_) => 'permanentlyDenied');
    expect(
      await platform.requestWifiPermission(),
      IotPermissionStatus.permanentlyDenied,
    );
    answer((_) => 'granted');
    expect(await platform.checkWifiPermission(), IotPermissionStatus.granted);
  });

  test('platform error codes become WifiErrorCodes', () async {
    answer(
      (_) => throw PlatformException(code: 'userCancelled', message: 'No'),
    );
    await expectLater(
      platform.getCurrentNetwork(),
      throwsA(
        isA<WifiException>()
            .having((e) => e.code, 'code', WifiErrorCode.userCancelled)
            .having((e) => e.message, 'message', 'No'),
      ),
    );

    answer((_) => throw PlatformException(code: 'somethingNew'));
    await expectLater(
      platform.getCurrentNetwork(),
      throwsA(
        isA<WifiException>().having(
          (e) => e.code,
          'code',
          WifiErrorCode.failed,
        ),
      ),
    );
  });

  test(
    'a missing platform implementation is reported as unsupported',
    () async {
      await expectLater(
        platform.isWifiEnabled(),
        throwsA(
          isA<WifiException>().having(
            (e) => e.code,
            'code',
            WifiErrorCode.unsupported,
          ),
        ),
      );
    },
  );

  test('wifiSessionLost emits the ids of lost sessions only', () async {
    messenger.setMockStreamHandler(
      platform.wifiEventChannel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.success({'event': 'somethingElse', 'sessionId': 1});
          events.success({'event': 'sessionLost', 'sessionId': 3});
        },
      ),
    );

    expect(await platform.wifiSessionLost.first, 3);
  });
}
