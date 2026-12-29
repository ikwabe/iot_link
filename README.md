# iot_link

Connect Flutter apps to IoT devices over Wi-Fi and Bluetooth Low Energy. Join
the hotspot a device broadcasts and talk to it over local HTTP, or find it over
Bluetooth and exchange data with it.

These are the two ways most devices are set up and controlled locally: air
conditioners, smart plugs, cameras and sensors. `iot_link` covers the parts
every such app has to get right on both platforms.

**Wi-Fi**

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

**Bluetooth Low Energy**

- **Ask for the right permissions** on Android 12 and later, older Android,
  and iOS, and follow whether Bluetooth is on.
- **Scan for devices** by service, name or manufacturer, with a timeout.
- **Connect, read, write and get notifications**, one operation at a time in
  the order you call them, with clear errors and a stream for lost
  connections.
- **Send values of any length**: larger packets on Android, and automatic
  splitting of long writes.
- **Give a new device your Wi-Fi network over Bluetooth** with the open
  [Improv Wi-Fi](https://www.improv-wifi.com/) protocol.

## Platform support

| Wi-Fi | Android | iOS |
| --- | --- | --- |
| Join a device's network (`connectToDevice`) | 7.0+ (API 24) | 15.0+ |
| Route the app's traffic to the device | Yes (`routeTraffic`) | Automatic |
| Notice a lost connection | Yes | Yes, while the app is in the foreground |
| Current network (`currentNetwork`) | Name, BSSID, IP, gateway | Name, BSSID, IP |
| Scan for networks (`scan`) | Yes | No: iOS has no API for it |
| Check whether Wi-Fi is on (`isWifiEnabled`) | Yes | No |
| HTTP to the device (`DeviceHttpClient`) | Yes | Yes |

| Bluetooth Low Energy | Android | iOS |
| --- | --- | --- |
| Scan, connect, read, write, notifications | 7.0+ (API 24) | 15.0+ |
| Larger packets (`requestMtu`) | Yes | Automatic |
| Device ID | The MAC address, like `AA:BB:CC:DD:EE:FF` | A UUID the iPhone assigns, different on each phone |
| Wi-Fi setup over Bluetooth (`ImprovProvisioner`) | Yes | Yes |

The iOS Simulator can't join networks or use Bluetooth; use an iPhone. Use a
real Android phone for Bluetooth too.

## Setup

### Android

The plugin declares the network permissions Wi-Fi needs. Add the rest to
`android/app/src/main/AndroidManifest.xml`, depending on what the app uses.

**Wi-Fi.** Location permissions, only if the app scans for networks or reads
network names:

```xml
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />
```

**Bluetooth.** The plugin doesn't declare these, so apps that use only Wi-Fi
don't ask for Bluetooth access:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">

    <!-- Android 12 and later. -->
    <uses-permission
        android:name="android.permission.BLUETOOTH_SCAN"
        android:usesPermissionFlags="neverForLocation"
        tools:targetApi="31" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />

    <!-- Android 11 and earlier, which also need location to scan. -->
    <uses-permission
        android:name="android.permission.BLUETOOTH"
        android:maxSdkVersion="30" />
    <uses-permission
        android:name="android.permission.BLUETOOTH_ADMIN"
        android:maxSdkVersion="30" />
    <uses-permission
        android:name="android.permission.ACCESS_FINE_LOCATION"
        android:maxSdkVersion="30" />
```

`neverForLocation` tells Android that the app doesn't use scan results to work
out where the phone is, so scanning on Android 12 and later doesn't need
location permission. Android then leaves some beacons out of the results. If
the app needs them, drop the flag and the `maxSdkVersion` on
`ACCESS_FINE_LOCATION`: `requestPermission()` then asks for location as well.
If the app also scans for Wi-Fi networks or reads their names, declare
`ACCESS_FINE_LOCATION` once, without `maxSdkVersion`.

### iOS

**Wi-Fi.**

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

**Bluetooth.** Add this key to `ios/Runner/Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Finds and connects to your devices nearby.</string>
```

iOS ends any app that uses Bluetooth without this key. `iot_link` checks for it
first and throws a `BleException` with `permissionNotDeclared` instead.

`DeviceHttpClient` uses `dart:io` sockets, so it doesn't need Android
cleartext-traffic settings or iOS App Transport Security exceptions.

## Wi-Fi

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
| `connectTimeout` | Connecting took longer than `connectTimeout`. Nothing was sent, so it's safe to try again. |
| `timeout` | The device was reached but didn't answer within `timeout` (5 seconds by default). |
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
  timeout: const Duration(seconds: 30), // The whole request.
  connectTimeout: const Duration(seconds: 3), // Just connecting.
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

`timeout` limits each attempt from connecting to the last byte of the answer.
`connectTimeout` limits only connecting, which takes milliseconds on a local
network. A short `connectTimeout` with a longer `timeout` reports an
unreachable device quickly and still waits for slow answers, such as a Wi-Fi
scan. Both can also be set for a single request.

Per-request headers replace default headers of the same name, ignoring case.
Set `keepAlive: true` to reuse connections with devices that handle it.

## Bluetooth Low Energy

### Find a device and connect

```dart
import 'package:iot_link/iot_link.dart';

Future<void> readBattery() async {
  final ble = IotBle.instance;
  if (!(await ble.requestPermission()).isGranted) return;
  if (await ble.adapterState() != BleAdapterState.on) {
    // Ask the user to turn on Bluetooth.
    return;
  }

  BleScanResult? found;
  await for (final result in ble.scan(namePrefix: 'Device-')) {
    found = result;
    break; // Leaving the loop stops the scan.
  }
  if (found == null) return; // Nothing within the scan's 10 seconds.

  final connection = await ble.connect(found.deviceId);
  try {
    final level = await connection.read('180f', '2a19');
    print('Battery: ${level.first}%');
  } finally {
    await connection.disconnect();
  }
}
```

`connect` discovers the device's services before it returns; see
`connection.services`. Services and characteristics are named by UUID, as
16-bit (`'180f'`), 32-bit or 128-bit values in any case.
`normalizeBleUuid` turns them into the full lowercase form that
`BleService.uuid` and `BleCharacteristic.uuid` use.

Scan with `withServices` when you know the service your devices advertise.
The phone then filters the results itself, which saves battery. `scan` emits
each device once; pass `allowDuplicates: true` to follow signal strength.

On iOS, asking for the Bluetooth state the first time shows the permission
prompt, so call `requestPermission()` first, at a moment that makes sense to
the user.

### Read, write and get notifications

```dart
await connection.write(serviceUuid, characteristicUuid, [0x01, 0x02]);

final subscription = connection
    .subscribe(serviceUuid, statusUuid)
    .listen((value) => print('Status: $value'));
// Notifications stay on while anyone listens.
await subscription.cancel();
```

Operations on a connection run one at a time, in the order you call them,
because the devices and the phone's Bluetooth stack handle one at a time.
Calls fail with `operationNotSupported` when the characteristic doesn't allow
them, before anything is sent.

### Send long values

Android starts every connection with packets of 23 bytes, which carry 20 bytes
of data. Ask for more after connecting:

```dart
await connection.requestMtu(517); // Returns the size in use, which may be lower.
```

iOS negotiates the size itself; there, `requestMtu` returns the current size.

A `write` with response (the default) takes up to 512 bytes, and the phone
splits it into packets. A write without response must fit in one packet,
`connection.maxWriteLength` bytes. For longer values, `writeInChunks` sends a
series of writes back to back, for devices that put the value together
themselves:

```dart
await connection.writeInChunks(serviceUuid, characteristicUuid, firmwareBlock);
```

### Notice when the connection drops

```dart
connection.disconnected.then((reason) {
  if (reason == BleDisconnectReason.lost) {
    // The device turned off, restarted or went out of range.
  }
});
```

`connection.stateChanges` emits `BleConnectionState.disconnected` at the same
moment. Once a connection has ended, its operations throw `disconnected` and its notification streams
close; call `IotBle.instance.connect` again to reconnect.

### Set up a device's Wi-Fi over Bluetooth

Many devices join the user's Wi-Fi network after the app sends them its name
and password over Bluetooth. `ImprovProvisioner` does this with the open
[Improv Wi-Fi](https://www.improv-wifi.com/) protocol, which ESPHome, WLED and
other ESP32 firmware support:

```dart
final ble = IotBle.instance;
BleScanResult? found;
await for (final result in ble.scan(
  withServices: [ImprovProvisioner.serviceUuid],
)) {
  found = result;
  break;
}
if (found == null) return;

final connection = await ble.connect(found.deviceId);
try {
  final result = await ImprovProvisioner(connection).provision(
    ssid: 'Home',
    password: 'wifi-password',
  );
  if (result.urls.isNotEmpty) print('Finish setup at ${result.urls.first}');
} on ImprovException catch (error) {
  // unableToConnect usually means a wrong password.
  showMessage(error.message);
} finally {
  await connection.disconnect();
}
```

`provision` waits until the device has joined the network, for up to 60
seconds by default. If the device needs authorization first, it waits for
that too; ask the user to press the device's button.

Devices with their own setup protocol need no special support: send what
their documentation describes with `write` and `subscribe`.

### Bluetooth errors

Bluetooth calls throw a `BleException`, and `provision` can also throw an
`ImprovException`. Both extend `IotLinkException` and have a `code`:

| `BleErrorCode` | Meaning |
| --- | --- |
| `unsupported` | The phone has no Bluetooth Low Energy. |
| `permissionDenied` | The user hasn't granted Bluetooth permission. |
| `permissionNotDeclared` | A permission is missing from `AndroidManifest.xml`, or the usage description from `Info.plist`. |
| `bluetoothOff` | Bluetooth is off, or was turned off during a scan. |
| `locationServiceDisabled` | Location services are off; Android 11 and earlier need them to scan. |
| `invalidArgument` | A bad UUID, device ID, value length or timeout. |
| `busy` | Another attempt to connect to the same device is running. |
| `deviceNotFound` | iOS doesn't know the device ID; scan for the device first. |
| `connectionFailed` | The connection failed. Android often fails a first attempt with status 133; try again. |
| `timeout` | The device didn't answer in time. |
| `disconnected` | The device isn't connected, or disconnected during the call. |
| `attributeNotFound` | The device has no such service or characteristic. |
| `operationNotSupported` | The characteristic doesn't allow the operation, such as writing to a read-only value. |
| `gattError` | The device refused the operation. On Android, `details` has the GATT status. |
| `failed` | Anything else; see `message`. |

| `ImprovErrorCode` | Meaning |
| --- | --- |
| `unableToConnect` | The device couldn't join the network: a wrong password, or the network is out of range. |
| `notAuthorized` | The device needs authorization first, usually a button press. |
| `invalidPacket`, `unknownCommand` | The device didn't understand the command; its firmware may use another Improv version. |
| `unknown` | Another error; `details` has the device's code. |

## How it works

**Wi-Fi on Android 10 and later** joins with `WifiNetworkSpecifier`. The
connection belongs to the app: other apps don't use it, and it ends when the
app's process does. Most phones can only be on one Wi-Fi network at a time, so
they leave their normal Wi-Fi during the session and rejoin it afterwards.

With `routeTraffic` on (the default), the app's traffic goes to the device's
network until the session ends. During that time, requests to the internet
fail unless the device's network provides it, so release the session as soon
as you're done.

**Wi-Fi on Android 7 to 9** adds the network to the phone's saved networks,
joins it, and removes it again when the session is released with
`forget: true` (the default).

**Wi-Fi on iOS** joins with `NEHotspotConfiguration` and keeps the network
until it is released with `forget: true`. With `iosJoinOnce: true`, iOS also
removes it when the app stays in the background for more than 15 seconds, the
phone sleeps, or the app quits. iOS sends traffic for the device's addresses
over Wi-Fi on its own.

If the app is closed during a session, the network can stay saved on Android 9
and earlier and on iOS. Call `IotWifi.instance.forgetNetwork(ssid)` when the
app starts to clean up.

**Bluetooth** uses `BluetoothGatt` over the LE transport on Android and
CoreBluetooth on iOS, in the foreground. Each operation has 15 seconds to
finish. Android lets an app start at most five scans in 30 seconds and ignores
the rest. On iOS, `connect` works for devices the phone has seen before; scan
first when it throws `deviceNotFound`.

## Not included

Bluetooth Classic, pairing, background Bluetooth, acting as a Bluetooth
device, mDNS discovery, MQTT, and web or desktop platforms.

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
  await IotBle.instance.resetForTesting();
});
```
