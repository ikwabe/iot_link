import CoreLocation
import Flutter
import Foundation

/// Checks and requests "When In Use" location access, which iOS requires
/// before it reveals the name of a Wi-Fi network the app didn't join itself.
final class LocationPermission: NSObject, CLLocationManagerDelegate {
  private lazy var manager: CLLocationManager = CLLocationManager()
  private var pending: [FlutterResult] = []

  func currentStatus() -> String {
    Self.map(manager.authorizationStatus)
  }

  func request(_ result: @escaping FlutterResult) {
    guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil
    else {
      result(
        iotError(
          "permissionNotDeclared",
          "Add NSLocationWhenInUseUsageDescription to your app's Info.plist."))
      return
    }
    let status = manager.authorizationStatus
    guard status == .notDetermined else {
      result(Self.map(status))
      return
    }
    pending.append(result)
    manager.delegate = self
    manager.requestWhenInUseAuthorization()
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    // iOS also calls this when the delegate is set, before the user answers.
    guard status != .notDetermined else { return }
    let waiting = pending
    pending.removeAll()
    let mapped = Self.map(status)
    waiting.forEach { $0(mapped) }
  }

  private static func map(_ status: CLAuthorizationStatus) -> String {
    switch status {
    case .authorizedAlways, .authorizedWhenInUse:
      return "granted"
    case .denied, .restricted:
      // iOS never asks twice; the user has to change it in Settings.
      return "permanentlyDenied"
    case .notDetermined:
      return "denied"
    @unknown default:
      return "denied"
    }
  }
}
