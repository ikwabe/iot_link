import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:iot_link/iot_link.dart';
import 'package:iot_link/iot_link_platform_interface.dart';
// WifiSessionData is for platform implementations, so it isn't exported by
// the main library.
import 'package:iot_link/src/wifi/wifi_models.dart' show WifiSessionData;

class FakeIotLinkPlatform extends IotLinkPlatform {
  final List<String> calls = [];
  final StreamController<int> lost = StreamController<int>.broadcast();
  List<WifiScanResult> scanResults = [];
  Object? connectError;
  Completer<void>? connectGate;
  int _nextId = 1;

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
    calls.add('connect:$ssid:${security.name}:$password:$bssid:$routeTraffic');
    await connectGate?.future;
    final error = connectError;
    if (error != null) throw error;
    return WifiSessionData(id: _nextId++, ssid: ssid, gateway: '192.168.4.1');
  }

  @override
  Future<void> releaseWifiSession(int sessionId, {required bool forget}) async {
    calls.add('release:$sessionId:$forget');
  }

  @override
  Future<void> forgetWifiNetwork(String ssid) async {
    calls.add('forget:$ssid');
  }

  @override
  Future<List<WifiScanResult>> scanWifiNetworks({
    required Duration timeout,
  }) async => scanResults;

  @override
  Stream<int> get wifiSessionLost => lost.stream;
}

Matcher _wifiError(WifiErrorCode code) =>
    isA<WifiException>().having((e) => e.code, 'code', code);

void main() {
  late FakeIotLinkPlatform platform;
  final wifi = IotWifi.instance;

  setUp(() async {
    platform = FakeIotLinkPlatform();
    IotLinkPlatform.instance = platform;
    await wifi.resetForTesting();
  });

  group('connectToDevice validation', () {
    final cases = <String, Future<DeviceWifiSession> Function()>{
      'empty SSID': () => wifi.connectToDevice(ssid: '', password: 'password1'),
      'SSID over 32 bytes': () =>
          wifi.connectToDevice(ssid: 'x' * 33, password: 'password1'),
      'missing password': () => wifi.connectToDevice(ssid: 'Device'),
      'short password': () =>
          wifi.connectToDevice(ssid: 'Device', password: 'short'),
      'password over 63 characters': () =>
          wifi.connectToDevice(ssid: 'Device', password: 'p' * 64),
      'non-ASCII password': () =>
          wifi.connectToDevice(ssid: 'Device', password: 'pässword1'),
      'password on an open network': () => wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
        security: WifiSecurity.open,
      ),
      'WEP network': () => wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
        security: WifiSecurity.wep,
      ),
      'malformed BSSID': () => wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
        bssid: 'aa:bb:cc',
      ),
      'timeout under a second': () => wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
        timeout: const Duration(milliseconds: 500),
      ),
    };

    for (final entry in cases.entries) {
      test('rejects ${entry.key}', () async {
        await expectLater(
          entry.value(),
          throwsA(_wifiError(WifiErrorCode.invalidArgument)),
        );
        expect(platform.calls, isEmpty);
      });
    }

    test('accepts an open network without a password', () async {
      await wifi.connectToDevice(ssid: 'Device', security: WifiSecurity.open);
      expect(platform.calls, ['connect:Device:open:null:null:true']);
    });

    test('lowercases the BSSID', () async {
      await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
        bssid: 'AA:BB:CC:DD:EE:FF',
        routeTraffic: false,
      );
      expect(platform.calls, [
        'connect:Device:wpa2:password1:aa:bb:cc:dd:ee:ff:false',
      ]);
    });
  });

  group('sessions', () {
    test('connect returns an active session', () async {
      final session = await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
      );

      expect(session.ssid, 'Device');
      expect(session.gateway, '192.168.4.1');
      expect(session.isActive, isTrue);
      expect(wifi.activeSession, same(session));
    });

    test('release ends the session once, forgetting by default', () async {
      final session = await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
      );

      await session.release();
      await session.release();

      expect(platform.calls.where((c) => c.startsWith('release')), [
        'release:1:true',
      ]);
      expect(session.isActive, isFalse);
      expect(await session.ended, WifiSessionEndReason.released);
      expect(wifi.activeSession, isNull);
    });

    test('release can keep the network', () async {
      final session = await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
      );

      await session.release(forget: false);

      expect(platform.calls.last, 'release:1:false');
    });

    test('a new connection releases the previous session first', () async {
      final first = await wifi.connectToDevice(
        ssid: 'A',
        password: 'password1',
      );
      final second = await wifi.connectToDevice(
        ssid: 'B',
        password: 'password1',
      );

      expect(platform.calls, [
        'connect:A:wpa2:password1:null:true',
        'release:1:true',
        'connect:B:wpa2:password1:null:true',
      ]);
      expect(first.isActive, isFalse);
      expect(wifi.activeSession, same(second));
    });

    test('a lost connection ends the session without releasing it', () async {
      final session = await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
      );

      platform.lost.add(session.id);

      expect(await session.ended, WifiSessionEndReason.lost);
      expect(session.isActive, isFalse);
      expect(wifi.activeSession, isNull);
      expect(platform.calls.where((c) => c.startsWith('release')), isEmpty);
    });

    test('events for other sessions are ignored', () async {
      final session = await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
      );

      platform.lost.add(99);
      await Future<void>.delayed(Duration.zero);

      expect(session.isActive, isTrue);
    });

    test('a second attempt while one is running is busy', () async {
      platform.connectGate = Completer<void>();
      final first = wifi.connectToDevice(ssid: 'A', password: 'password1');

      await expectLater(
        wifi.connectToDevice(ssid: 'B', password: 'password1'),
        throwsA(_wifiError(WifiErrorCode.busy)),
      );

      platform.connectGate!.complete();
      await first;
    });

    test('a failed attempt can be retried', () async {
      platform.connectError = const WifiException(
        WifiErrorCode.joinFailed,
        'not found',
      );

      await expectLater(
        wifi.connectToDevice(ssid: 'Device', password: 'password1'),
        throwsA(_wifiError(WifiErrorCode.joinFailed)),
      );

      platform.connectError = null;
      final session = await wifi.connectToDevice(
        ssid: 'Device',
        password: 'password1',
      );
      expect(session.isActive, isTrue);
    });

    test('forgetNetwork releases a session on that network first', () async {
      await wifi.connectToDevice(ssid: 'Device', password: 'password1');

      await wifi.forgetNetwork('Device');

      expect(platform.calls.skip(1), ['release:1:true', 'forget:Device']);
      expect(wifi.activeSession, isNull);
    });
  });

  test('scan drops hidden networks and sorts by signal', () async {
    WifiScanResult result(String ssid, int rssi) => WifiScanResult(
      ssid: ssid,
      bssid: '00:11:22:33:44:55',
      rssi: rssi,
      frequency: 2437,
      security: WifiSecurity.wpa2,
    );
    platform.scanResults = [
      result('Weak', -80),
      result('', -40),
      result('Strong', -45),
    ];

    final visible = await wifi.scan();
    final all = await wifi.scan(includeHidden: true);

    expect(visible.map((r) => r.ssid), ['Strong', 'Weak']);
    expect(all.map((r) => r.ssid), ['', 'Strong', 'Weak']);
    expect(visible.first.is24GHz, isTrue);
  });
}
