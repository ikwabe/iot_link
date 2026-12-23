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
