/// Connect Flutter apps to IoT devices over Wi-Fi and Bluetooth Low Energy.
///
/// - [IotWifi] joins a device's own Wi-Fi hotspot, routes the app's traffic
///   to it, and reads the phone's Wi-Fi state.
/// - [DeviceHttpClient] talks to the device over HTTP the way small device
///   web servers expect.
/// - [IotBle] scans for and connects to Bluetooth Low Energy devices, and
///   [BleConnection] reads, writes and subscribes to their characteristics.
/// - [ImprovProvisioner] sends Wi-Fi credentials to a new device over
///   Bluetooth.
library;

import 'src/ble/improv.dart';
import 'src/ble/iot_ble.dart';
import 'src/http/device_http_client.dart';
import 'src/wifi/iot_wifi.dart';

export 'src/ble/ble_models.dart'
    show
        BleAdapterState,
        BleCharacteristic,
        BleCharacteristicProperties,
        BleConnectionState,
        BleDisconnectReason,
        BleScanResult,
        BleService,
        normalizeBleUuid;
export 'src/ble/improv.dart' show ImprovProvisioner, ImprovResult, ImprovState;
export 'src/ble/iot_ble.dart';
export 'src/errors.dart';
export 'src/http/device_http_client.dart';
export 'src/http/device_response.dart';
export 'src/permission_status.dart';
export 'src/wifi/iot_wifi.dart';
export 'src/wifi/wifi_models.dart'
    show WifiNetworkInfo, WifiScanResult, WifiSecurity, WifiSessionEndReason;
