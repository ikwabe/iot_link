/// Connect Flutter apps to IoT devices over Wi-Fi.
///
/// - [IotWifi] joins a device's own Wi-Fi hotspot, routes the app's traffic
///   to it, and reads the phone's Wi-Fi state.
/// - [DeviceHttpClient] talks to the device over HTTP the way small device
///   web servers expect.
library;

import 'src/http/device_http_client.dart';
import 'src/wifi/iot_wifi.dart';

export 'src/errors.dart';
export 'src/http/device_http_client.dart';
export 'src/http/device_response.dart';
export 'src/permission_status.dart';
export 'src/wifi/iot_wifi.dart';
export 'src/wifi/wifi_models.dart'
    show WifiNetworkInfo, WifiScanResult, WifiSecurity, WifiSessionEndReason;
