# iot_link example

An app for trying `iot_link` with a real device. It has two tabs:

- **Wi-Fi** shows the phone's Wi-Fi state, scans for networks (Android), joins
  a device's hotspot, and sends the device HTTP requests from a small console.
- **Bluetooth** scans for devices and connects to one. The device page lists
  its services, reads, writes and follows characteristics, and sends Wi-Fi
  details to devices that support Improv Wi-Fi.

Run it on a phone, not a simulator. On iOS, first set a development team that
can use the Hotspot Configuration capability (see the package README).

The core of it:

```dart
import 'package:iot_link/iot_link.dart';

Future<void> talkToDevice() async {
  final session = await IotWifi.instance.connectToDevice(
    ssid: 'Device-1234',
    password: 'device-password',
  );
  final device = DeviceHttpClient(host: session.gateway ?? '192.168.4.1');
  try {
    final response = await device.get('/status');
    print('${response.statusCode}: ${response.text}');
  } on IotLinkException catch (error) {
    print(error.message);
  } finally {
    device.close();
    await session.release();
  }
}
```

The Wi-Fi tab is in [lib/main.dart](lib/main.dart) and
[lib/device_console.dart](lib/device_console.dart), and the Bluetooth tab in
[lib/ble_page.dart](lib/ble_page.dart) and
[lib/ble_device_page.dart](lib/ble_device_page.dart).
