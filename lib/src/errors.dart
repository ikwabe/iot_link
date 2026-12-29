/// Base class for every error thrown by `iot_link`.
///
/// Catch a subclass to handle one area:
/// [WifiException] for joining and managing Wi-Fi, and
/// [DeviceHttpException] for talking to a device over HTTP.
abstract class IotLinkException implements Exception {
  /// Creates an exception with a human-readable [message].
  const IotLinkException(this.message, {this.details});

  /// What went wrong, in plain language.
  final String message;

  /// Extra information from the platform or the underlying error, if any.
  final Object? details;
}

/// Why a Wi-Fi operation failed.
enum WifiErrorCode {
  /// The platform doesn't offer this operation, for example scanning on iOS.
  unsupported,

  /// The user hasn't granted a permission the operation needs.
  permissionDenied,

  /// The app doesn't declare a permission the operation needs in its
  /// `AndroidManifest.xml` or `Info.plist`.
  permissionNotDeclared,

  /// Location services are off. Android needs them on to scan for networks
  /// and to read the current network's name.
  locationServiceDisabled,

  /// Wi-Fi is turned off.
  wifiDisabled,

  /// An argument was invalid, such as an empty SSID or a password that is
  /// too short.
  invalidArgument,

  /// The user declined the system prompt to join the network.
  ///
  /// iOS only. Android doesn't say why a request failed, so a declined
  /// prompt there is reported as [joinFailed].
  userCancelled,

  /// The phone couldn't join the network: it wasn't found, the password
  /// was wrong, or the system refused the request.
  joinFailed,

  /// The operation didn't finish in time.
  timeout,

  /// Another operation of the same kind is already running.
  busy,

  /// Any other failure. See [IotLinkException.message] for details.
  failed,
}

/// An error from `IotWifi` or a `DeviceWifiSession`.
class WifiException extends IotLinkException {
  /// Creates a Wi-Fi error with a [code] and a [message].
  const WifiException(this.code, super.message, {super.details});

  /// The kind of failure, for handling specific cases in code.
  final WifiErrorCode code;

  @override
  String toString() => 'WifiException(${code.name}): $message';
}

/// Why a request to a device failed.
enum DeviceHttpErrorCode {
  /// The device's address can't be reached. Usually the phone isn't on the
  /// device's network, or (on Android) the app's traffic isn't routed to it.
  unreachable,

  /// The device answered but refused the connection, usually because
  /// nothing is listening on that port.
  connectionRefused,

  /// Connecting took longer than the client's `connectTimeout` (or its
  /// `timeout`, when no connection limit is set). Nothing was sent, so the
  /// request is safe to send again.
  connectTimeout,

  /// The connection was made, but the device didn't answer in time.
  timeout,

  /// The connection failed or was closed before a full response arrived.
  connectionFailed,

  /// The response couldn't be read the way it was requested, for example
  /// a body that isn't valid JSON.
  badResponse,
}

/// An error from `DeviceHttpClient` or `DeviceResponse`.
class DeviceHttpException extends IotLinkException {
  /// Creates a device request error with a [code] and a [message].
  const DeviceHttpException(
    this.code,
    super.message, {
    this.statusCode,
    super.details,
  });

  /// The kind of failure, for handling specific cases in code.
  final DeviceHttpErrorCode code;

  /// The HTTP status code, when the device sent a response.
  final int? statusCode;

  @override
  String toString() => 'DeviceHttpException(${code.name}): $message';
}

/// Why a Bluetooth Low Energy operation failed.
enum BleErrorCode {
  /// The phone or platform can't do this, for example a phone without
  /// Bluetooth Low Energy.
  unsupported,

  /// The user hasn't granted the Bluetooth permissions.
  permissionDenied,

  /// The app doesn't declare a permission the operation needs in its
  /// `AndroidManifest.xml` or `Info.plist`.
  permissionNotDeclared,

  /// Bluetooth is turned off.
  bluetoothOff,

  /// Location services are off. Android needs them on to scan, except on
  /// Android 12+ for apps that declare `BLUETOOTH_SCAN` with
  /// `neverForLocation`.
  locationServiceDisabled,

  /// An argument was invalid, such as a malformed UUID or device ID.
  invalidArgument,

  /// Another operation of the same kind is already running, such as a second
  /// attempt to connect to the same device.
  busy,

  /// The device isn't known. On iOS, scan for it before connecting.
  deviceNotFound,

  /// The connection couldn't be made.
  connectionFailed,

  /// The operation didn't finish in time.
  timeout,

  /// The device is disconnected, or disconnected during the operation.
  disconnected,

  /// The device has no such service or characteristic.
  attributeNotFound,

  /// The characteristic doesn't allow the operation, for example a write to
  /// a read-only characteristic.
  operationNotSupported,

  /// The device rejected the operation. [IotLinkException.details] holds the
  /// GATT status code when the platform reports one.
  gattError,

  /// Any other failure. See [IotLinkException.message] for details.
  failed,
}

/// An error from `IotBle` or a `BleConnection`.
class BleException extends IotLinkException {
  /// Creates a Bluetooth error with a [code] and a [message].
  const BleException(this.code, super.message, {super.details});

  /// The kind of failure, for handling specific cases in code.
  final BleErrorCode code;

  @override
  String toString() => 'BleException(${code.name}): $message';
}

/// Why a device refused Wi-Fi credentials sent with `ImprovProvisioner`.
enum ImprovErrorCode {
  /// The device couldn't read the command.
  invalidPacket,

  /// The device doesn't know the command.
  unknownCommand,

  /// The device couldn't join the Wi-Fi network: the name or password is
  /// wrong, or the network is out of range.
  unableToConnect,

  /// The device needs authorization first, usually a button press on it.
  notAuthorized,

  /// The device reported an error it didn't explain.
  unknown,
}

/// An error reported by a device during Improv Wi-Fi provisioning.
class ImprovException extends IotLinkException {
  /// Creates an Improv error with a [code] and a [message].
  const ImprovException(this.code, super.message, {super.details});

  /// The kind of failure.
  final ImprovErrorCode code;

  @override
  String toString() => 'ImprovException(${code.name}): $message';
}
