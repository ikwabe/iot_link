import Flutter
import UIKit

/// iOS side of iot_link.
///
/// Method calls arrive on the `iot_link` channel as `<area>.<name>`, for
/// example `wifi.connect` or `ble.read`. Errors go back to Dart as codes that
/// match the Dart error enums, such as `joinFailed`.
public class IotLinkPlugin: NSObject, FlutterPlugin {
  private let wifi = WifiController()
  private let ble = BleController()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = IotLinkPlugin()
    let channel = FlutterMethodChannel(name: "iot_link", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: channel)
    let wifiEvents = FlutterEventChannel(
      name: "iot_link/wifi_events", binaryMessenger: registrar.messenger())
    wifiEvents.setStreamHandler(instance.wifi)
    let bleEvents = FlutterEventChannel(
      name: "iot_link/ble_events", binaryMessenger: registrar.messenger())
    bleEvents.setStreamHandler(instance.ble)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    let method = call.method
    if method.hasPrefix("wifi.") {
      wifi.handle(String(method.dropFirst("wifi.".count)), arguments, result)
    } else if method.hasPrefix("ble.") {
      ble.handle(String(method.dropFirst("ble.".count)), arguments, result)
    } else {
      result(FlutterMethodNotImplemented)
    }
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    wifi.dispose()
    ble.dispose()
  }
}
