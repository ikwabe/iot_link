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

  /// The device didn't answer in time.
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
