# iot_link example

An app for trying `iot_link` with a real device. It shows the phone's Wi-Fi
state, scans for networks (Android), joins a device's hotspot, and sends the
device HTTP requests from a small console.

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

The app's code is in [lib/main.dart](lib/main.dart) and
[lib/device_console.dart](lib/device_console.dart).
