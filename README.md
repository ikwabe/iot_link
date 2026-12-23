# iot_link

Connect Flutter apps to IoT devices over Wi-Fi. Join the hotspot a device
broadcasts, send the app's traffic to it, and talk to it over local HTTP.

This is how many devices are set up and controlled locally: air conditioners,
smart plugs, cameras and sensors in "AP mode" or "SoftAP mode". `iot_link`
covers the parts every such app has to get right on both platforms:

- **Join the device's network** and get a session back. When you release
  the session, the phone returns to its normal connection.
- **Route traffic to the device on Android.** Otherwise Android keeps sending
  requests over mobile data, because the device's network has no internet.
- **Find out when the connection drops** instead of waiting for requests to
  time out.
- **Talk HTTP the way small device web servers expect**, with exact header
  case, a `Content-Length` on every body, and a fresh connection per request.
- **Read the phone's Wi-Fi state**: the current network, permissions, and
  (on Android) nearby networks.

## Platform support

| Feature | Android | iOS |
| --- | --- | --- |
| Join a device's network (`connectToDevice`) | 7.0+ (API 24) | 15.0+ |
| Route the app's traffic to the device | Yes (`routeTraffic`) | Automatic |
| Notice a lost connection | Yes | Yes, while the app is in the foreground |
| Current network (`currentNetwork`) | Name, BSSID, IP, gateway | Name, BSSID, IP |
| Scan for networks (`scan`) | Yes | No: iOS has no API for it |
| Check whether Wi-Fi is on (`isWifiEnabled`) | Yes | No |
| HTTP to the device (`DeviceHttpClient`) | Yes | Yes |

Joining networks doesn't work in the iOS Simulator; use an iPhone.

## Setup

### Android

The plugin declares the network permissions it needs. Add location
permissions to `android/app/src/main/AndroidManifest.xml` only if the app
scans for networks or reads network names:

```xml
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />
```

### iOS

1. In Xcode, open the **Runner** target, go to **Signing & Capabilities**, and
   add the **Hotspot Configuration** and **Access Wi-Fi Information**
   capabilities. `connectToDevice` needs both: it joins with the first and
   checks the result with the second. These capabilities need a paid Apple
   Developer Program membership; personal (free) teams can't use them.
2. Add these keys to `ios/Runner/Info.plist`:

   ```xml
   <!-- Explains the prompt iOS shows the first time the app talks to the device. -->
   <key>NSLocalNetworkUsageDescription</key>
   <string>Talks to your device on the local network to set it up.</string>
   <!-- Needed only if you call requestPermission() to read network names. -->
   <key>NSLocationWhenInUseUsageDescription</key>
   <string>Shows the name of the Wi-Fi network you're on.</string>
   ```

`DeviceHttpClient` uses `dart:io` sockets, so it doesn't need Android
cleartext-traffic settings or iOS App Transport Security exceptions.

## Usage

### Join a device and talk to it

```dart
import 'package:iot_link/iot_link.dart';

Future<void> readStatus() async {
  final session = await IotWifi.instance.connectToDevice(
    ssid: 'Device-1234',
    password: 'device-password',
  );
  // The gateway is usually the device itself (Android only). Otherwise use
  // the address from the device's documentation.
  final device = DeviceHttpClient(host: session.gateway ?? '192.168.4.1');
  try {
    final response = await device.get('/status');
    if (response.isSuccess) print(response.jsonMap());

    await device.post('/settings', json: {'mode': 'cool', 'temperature': 24});
  } finally {
    device.close();
    await session.release();
  }
}
```

The first time, the system asks the user to approve the connection. Android
10 and later shows a dialog for picking the device's network, and iOS asks
whether to join it.

Use `WifiSecurity.open` and no password for open hotspots, and
`WifiSecurity.wpa3` for WPA3 devices. Pass `bssid` to pin one device when
several share a name.

### Handle errors

Every failure throws a subclass of `IotLinkException`. Wi-Fi operations throw
a `WifiException`, and device requests throw a `DeviceHttpException`. Both
have a `code` you can switch on and a `message` you can show:

```dart
try {
  final session = await IotWifi.instance.connectToDevice(
    ssid: ssid,
    password: password,
  );
  // ...
} on WifiException catch (error) {
  final message = switch (error.code) {
    WifiErrorCode.userCancelled => 'Setup was cancelled.',
    WifiErrorCode.joinFailed || WifiErrorCode.timeout =>
      "Couldn't connect. Check the password and move closer to the device.",
    _ => error.message,
  };
  showMessage(message);
}
```

| `WifiErrorCode` | Meaning |
| --- | --- |
| `unsupported` | The platform can't do this, for example scanning on iOS. |
| `permissionDenied` | The user hasn't granted a permission the call needs. |
| `permissionNotDeclared` | The permission is missing from `AndroidManifest.xml` or `Info.plist`. |
| `locationServiceDisabled` | Location services are off; Android needs them to scan. |
| `wifiDisabled` | Wi-Fi is off. |
| `invalidArgument` | A bad SSID, password, BSSID or timeout. Checked before anything is sent to the platform. |
| `userCancelled` | The user declined the system prompt (iOS). Android reports a declined prompt as `joinFailed`. |
| `joinFailed` | The network wasn't found, the password was wrong, or the system refused. |
| `timeout` | The attempt took longer than `timeout` (30 seconds by default). |
| `busy` | Another connection attempt is running. |
| `failed` | Anything else; see `message`. |

| `DeviceHttpErrorCode` | Meaning |
| --- | --- |
| `unreachable` | No route to the device. Usually the phone isn't on its network. |
| `connectionRefused` | Nothing is listening on that port. |
| `timeout` | The device didn't answer in time (5 seconds by default). |
| `connectionFailed` | The connection dropped before a full response arrived. |
| `badResponse` | The body isn't what was asked for, such as invalid JSON from `json()`. |

HTTP error statuses don't throw. Check `response.isSuccess` or
`response.statusCode`.

### Notice when the connection drops

```dart
final session = await IotWifi.instance.connectToDevice(
  ssid: ssid,
  password: password,
);
session.ended.then((reason) {
  if (reason == WifiSessionEndReason.lost) {
    // The device restarted, went out of range, or the user changed networks.
  }
});
```

Only one session is active at a time. Starting a new one releases the old one
first, and `IotWifi.instance.activeSession` returns the current session.

### Read the phone's Wi-Fi state

```dart
final wifi = IotWifi.instance;

if (!(await wifi.checkPermission()).isGranted) {
  final status = await wifi.requestPermission();
  if (status == IotPermissionStatus.permanentlyDenied) {
    // Ask the user to allow location for the app in Settings.
  }
}

final network = await wifi.currentNetwork();
print('${network.ssid} ${network.ipAddress}');

if (wifi.canScan) {
  final nearby = await wifi.scan(); // Strongest signal first.
  final devices = nearby.where((n) => n.ssid.startsWith('Device-'));
  print(devices.map((n) => '${n.ssid} ${n.rssi} dBm'));
}
```

Network names (SSIDs) need location permission. On iOS, the app can also read
the name of a network it joined itself, without that permission. Android
allows four scans every two minutes; when it refuses a scan, `scan()` returns
the previous results.

### Configure the HTTP client

```dart
final device = DeviceHttpClient(
  host: '192.168.4.1',
  port: 80,
  timeout: const Duration(seconds: 8),
  retries: 2, // Off by default: many commands aren't safe to send twice.
  defaultHeaders: {'Content-Type': 'application/json', 'X-Api-Key': key},
);
final response = await device.send(
  'PUT',
  '/config',
  body: bytes,
  headers: {'Content-Type': 'application/octet-stream'},
);
```

Per-request headers replace default headers of the same name, ignoring case.
Set `keepAlive: true` to reuse connections with devices that handle it.

## How it works

**Android 10 and later** joins with `WifiNetworkSpecifier`. The connection
belongs to the app: other apps don't use it, and it ends when the app's
process does. Most phones can only be on one Wi-Fi network at a time, so they
leave their normal Wi-Fi during the session and rejoin it afterwards.

With `routeTraffic` on (the default), the app's traffic goes to the device's
network until the session ends. During that time, requests to the internet
fail unless the device's network provides it, so release the session as soon
as you're done.

**Android 7 to 9** adds the network to the phone's saved networks, joins it,
and removes it again when the session is released with `forget: true` (the
default).

**iOS** joins with `NEHotspotConfiguration` and keeps the network until it is
released with `forget: true`. With `iosJoinOnce: true`, iOS also removes it
when the app stays in the background for more than 15 seconds, the phone
sleeps, or the app quits. iOS sends traffic for the device's addresses over
Wi-Fi on its own.

If the app is closed during a session, the network can stay saved on Android 9
and earlier and on iOS. Call `IotWifi.instance.forgetNetwork(ssid)` when the
app starts to clean up.

## Testing

Replace the platform with a fake in unit tests:

```dart
import 'package:iot_link/iot_link_platform_interface.dart';

class FakeIotLink extends IotLinkPlatform {
  // Override only what the test uses; the rest throw UnimplementedError.
}

setUp(() async {
  IotLinkPlatform.instance = FakeIotLink();
  await IotWifi.instance.resetForTesting();
});
```

## Roadmap

Bluetooth Low Energy support is planned for 0.2.0.
