## 0.3.0

- `DeviceHttpClient` takes a `connectTimeout`, for every request or just one.
  It limits only connecting, so an unreachable device fails quickly while a
  slow answer still gets the whole `timeout`.
- A slow connection now fails with the new `DeviceHttpErrorCode.connectTimeout`
  instead of `timeout`. Nothing was sent in that case, so the request is safe
  to send again. `timeout` now means the device was reached but didn't answer
  in time.

## 0.2.0

Adds Bluetooth Low Energy, for Android 7.0+ and iOS 15+.

- `IotBle` checks and requests the Bluetooth permissions (Android 12+, older
  Android, and iOS), reports whether Bluetooth is on, and scans for devices by
  service, name prefix or manufacturer, with a timeout.
- `IotBle.connect` returns a `BleConnection` with the device's services. It
  reads, writes and subscribes to notifications, one operation at a time in
  call order, and reports lost connections through `disconnected` and
  `stateChanges`.
- `BleConnection.requestMtu` asks Android for larger packets, and
  `writeInChunks` splits long values into a series of writes.
- `ImprovProvisioner` sends Wi-Fi credentials to a device over Bluetooth with
  the open Improv Wi-Fi protocol.
- Errors are `BleException` and `ImprovException`, each with a `code`.
- The example app has a Bluetooth tab: a scanner, and a device page for
  reading, writing, notifications and Improv setup.

## 0.1.0

First release, for Android 7.0+ and iOS 15+.

- `IotWifi.connectToDevice` joins a device's Wi-Fi hotspot and returns a
  `DeviceWifiSession`. On Android, the app's traffic is routed to the device
  by default. `release()` restores the phone's normal connection, and
  `ended` reports a lost connection.
- `IotWifi` also reads the current network, checks and requests the
  permissions for reading network names, and scans for networks on Android.
- `DeviceHttpClient` sends HTTP requests the way small device web servers
  expect: exact header case, `Content-Length` bodies, a fresh connection per
  request, timeouts and optional retries.
- Errors are `WifiException` and `DeviceHttpException`, each with a `code`.
