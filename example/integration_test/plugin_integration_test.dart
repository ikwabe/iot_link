// Runs the plugin's platform code on a real device or emulator:
//
//   cd example && flutter test integration_test
//
// The connection test needs a network to join, given with
//
//   --dart-define=IOT_LINK_TEST_SSID=<name>
//   --dart-define=IOT_LINK_TEST_PASSWORD=<password>   (leave out if open)
//   --dart-define=IOT_LINK_TEST_URL=http://<host>:<port>/<path>   (optional)
//
// and someone (or a script) to accept the system's join prompt. The Bluetooth
// tests need no device nearby; grant the app Bluetooth permission first to
// include the adapter-state test.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:iot_link/iot_link.dart';
import 'package:iot_link/iot_link_platform_interface.dart';

const _testSsid = String.fromEnvironment('IOT_LINK_TEST_SSID');
const _testPassword = String.fromEnvironment('IOT_LINK_TEST_PASSWORD');
const _testUrl = String.fromEnvironment('IOT_LINK_TEST_URL');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final wifi = IotWifi.instance;

  testWidgets('reports permission and location state', (tester) async {
    expect(IotPermissionStatus.values, contains(await wifi.checkPermission()));
    expect(await wifi.isLocationServiceEnabled(), isA<bool>());
  });

  testWidgets('describes the current network', (tester) async {
    final network = await wifi.currentNetwork();
    if (network.bssid != null) {
      expect(network.bssid, matches(r'^[0-9a-f]{2}(:[0-9a-f]{2}){5}$'));
    }
    if (network.ipAddress != null) {
      expect(InternetAddress.tryParse(network.ipAddress!), isNotNull);
    }
  });

  testWidgets('isWifiEnabled works on Android only', (tester) async {
    if (Platform.isAndroid) {
      expect(await wifi.isWifiEnabled(), isA<bool>());
    } else {
      await expectLater(
        wifi.isWifiEnabled(),
        throwsA(
          isA<WifiException>().having(
            (e) => e.code,
            'code',
            WifiErrorCode.unsupported,
          ),
        ),
      );
    }
  });

  testWidgets('releasing an unknown session is harmless', (tester) async {
    await IotLinkPlatform.instance.releaseWifiSession(987654, forget: false);
  });

  group('Bluetooth', () {
    final ble = IotBle.instance;
    // An ID in the platform's format that nothing is connected to.
    final unknownId = Platform.isIOS
        ? '00000000-0000-0000-0000-000000000001'
        : '00:11:22:33:44:55';

    testWidgets('reports the permission', (tester) async {
      expect(IotPermissionStatus.values, contains(await ble.checkPermission()));
    });

    testWidgets('reports the adapter state once permitted', (tester) async {
      // On iOS, asking for the state first would show the permission prompt.
      if (!(await ble.checkPermission()).isGranted) return;
      expect(BleAdapterState.values, contains(await ble.adapterState()));
    });

    testWidgets('operations on an unconnected device fail cleanly', (
      tester,
    ) async {
      await expectLater(
        IotLinkPlatform.instance.readBleRssi(unknownId),
        throwsA(
          isA<BleException>().having(
            (e) => e.code,
            'code',
            BleErrorCode.disconnected,
          ),
        ),
      );
      await IotLinkPlatform.instance.disconnectBle(unknownId);
    });
  });

  testWidgets('joins a network, reaches it over HTTP, and leaves it', (
    tester,
  ) async {
    final open = _testPassword.isEmpty;
    final session = await wifi.connectToDevice(
      ssid: _testSsid,
      password: open ? null : _testPassword,
      security: open ? WifiSecurity.open : WifiSecurity.wpa2,
      timeout: const Duration(seconds: 90),
    );
    try {
      expect(session.isActive, isTrue);
      expect(session.ssid, _testSsid);
      expect(wifi.activeSession, same(session));

      final network = await wifi.currentNetwork();
      expect(network.ipAddress, isNotNull);

      if (_testUrl.isNotEmpty) {
        final url = Uri.parse(_testUrl);
        final device = DeviceHttpClient(host: url.host, port: url.port);
        try {
          final response = await device.get(url.path.isEmpty ? '/' : url.path);
          expect(response.statusCode, 200);
        } finally {
          device.close();
        }
      }
    } finally {
      await session.release();
    }
    expect(session.isActive, isFalse);
    expect(await session.ended, WifiSessionEndReason.released);
    expect(wifi.activeSession, isNull);
  }, skip: _testSsid.isEmpty);
}
