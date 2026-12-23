import Flutter
import Foundation

/// An error reported to Dart as a `PlatformException` with `code`.
func iotError(_ code: String, _ message: String) -> FlutterError {
  FlutterError(code: code, message: message, details: nil)
}

/// Wraps an optional for a platform-channel map, where `nil` must be `NSNull`.
func nullable(_ value: Any?) -> Any {
  value ?? NSNull()
}
