import CoreLocation
import Flutter
import Foundation
import Network
import NetworkExtension
import UIKit

/// Joins device hotspots with `NEHotspotConfiguration` and reports the
/// phone's Wi-Fi state.
///
/// iOS routes traffic for the device's local addresses over Wi-Fi on its own,
/// so there is nothing to bind. iOS has no callback for "left this network",
/// so a session watches Wi-Fi path changes and then checks the current SSID.
///
/// Everything here runs on the main thread.
final class WifiController: NSObject, FlutterStreamHandler {
  private final class Session {
    let id: Int
    let ssid: String
    let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    var checkScheduled = false
    var missedChecks = 0
    var activeObserver: NSObjectProtocol?

    init(id: Int, ssid: String) {
      self.id = id
      self.ssid = ssid
    }
  }

  private final class ConnectAttempt {
    let ssid: String
    let result: FlutterResult
    var settled = false
    var timer: DispatchWorkItem?

    init(ssid: String, result: @escaping FlutterResult) {
      self.ssid = ssid
      self.result = result
    }
  }

  private var eventSink: FlutterEventSink?
  private var session: Session?
  private var attempt: ConnectAttempt?
  private var nextSessionId = 1
  private let location = LocationPermission()
  private let monitorQueue = DispatchQueue(label: "com.ikwabe.iot_link.wifi-monitor")

  // MARK: - Events

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  // MARK: - Methods

  func handle(_ method: String, _ args: [String: Any], _ result: @escaping FlutterResult) {
    switch method {
    case "checkPermission":
      result(location.currentStatus())
    case "requestPermission":
      location.request(result)
    case "isLocationServiceEnabled":
      // Apple asks apps not to call this on the main thread.
      DispatchQueue.global(qos: .userInitiated).async {
        let enabled = CLLocationManager.locationServicesEnabled()
        DispatchQueue.main.async { result(enabled) }
      }
    case "isEnabled":
      result(iotError("unsupported", "iOS doesn't let apps check whether Wi-Fi is on."))
    case "openSettings":
      openSettings(result)
    case "currentNetwork":
      currentNetwork(result)
    case "scan":
      result(iotError("unsupported", "iOS doesn't let apps scan for Wi-Fi networks."))
    case "connect":
      connect(args, result)
    case "release":
      release(args, result)
    case "forget":
      forget(args, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func dispose() {
    if let attempt = attempt {
      finish(attempt, iotError("failed", "The plugin was detached before the connection finished."))
    }
    if let session = session {
      endSession(session, lost: false, forget: true)
    }
  }

  // MARK: - Connecting

  private func connect(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let ssid = args["ssid"] as? String, !ssid.isEmpty else {
      result(iotError("invalidArgument", "Missing argument 'ssid'."))
      return
    }
    let password = args["password"] as? String
    let security = args["security"] as? String ?? "wpa2"
    let timeoutMs = (args["timeoutMs"] as? NSNumber)?.intValue ?? 30_000
    let joinOnce = args["joinOnce"] as? Bool ?? false

    #if targetEnvironment(simulator)
      result(
        iotError(
          "unsupported", "Joining Wi-Fi networks doesn't work in the iOS Simulator. Use an iPhone."))
    #else
      if attempt != nil {
        result(iotError("busy", "Another connection attempt is already running."))
        return
      }

      let configuration: NEHotspotConfiguration
      switch security {
      case "open":
        configuration = NEHotspotConfiguration(ssid: ssid)
      case "wpa2", "wpa3":
        guard let password = password, !password.isEmpty else {
          result(iotError("invalidArgument", "A \(security) network needs a password."))
          return
        }
        configuration = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
      default:
        result(iotError("invalidArgument", "Unsupported security type '\(security)'."))
        return
      }
      configuration.joinOnce = joinOnce

      if let current = session {
        endSession(current, lost: false, forget: true)
      }

      let attempt = ConnectAttempt(ssid: ssid, result: result)
      self.attempt = attempt
      let seconds = Double(max(timeoutMs, 1000)) / 1000
      let deadline = Date().addingTimeInterval(seconds)
      let timer = DispatchWorkItem { [weak self] in
        self?.finish(
          attempt,
          iotError(
            "timeout",
            "Couldn't join \"\(ssid)\" within \(Int(seconds)) s. Check that the device is on and in range."
          ))
      }
      attempt.timer = timer
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)

      NEHotspotConfigurationManager.shared.apply(configuration) { [weak self] error in
        DispatchQueue.main.async {
          guard let self = self else { return }
          if attempt.settled {
            // The caller already got an answer, so don't leave the phone on the
            // device's network without a session.
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            return
          }
          attempt.timer?.cancel()
          if let error = error as NSError?, !Self.isAlreadyAssociated(error) {
            self.finish(attempt, self.hotspotError(error, ssid: ssid))
            return
          }
          // `apply` can succeed without joining (for example with a wrong
          // password), so confirm the phone is really on the network.
          let verifyUntil = max(deadline, Date().addingTimeInterval(3))
          self.waitUntilJoined(attempt, until: verifyUntil)
        }
      }
    #endif
  }

  private func waitUntilJoined(_ attempt: ConnectAttempt, until: Date) {
    NEHotspotNetwork.fetchCurrent { [weak self] network in
      DispatchQueue.main.async {
        guard let self = self, !attempt.settled else { return }
        if let network = network, network.ssid == attempt.ssid {
          let session = self.startSession(ssid: attempt.ssid)
          self.finish(
            attempt,
            [
              "sessionId": session.id,
              "ssid": network.ssid,
              "bssid": nullable(network.bssid.isEmpty ? nil : network.bssid),
              "ipAddress": nullable(WifiController.wifiIPv4Address()),
              "gateway": NSNull(),
            ] as [String: Any])
          return
        }
        if Date() >= until {
          NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: attempt.ssid)
          self.finish(
            attempt,
            iotError(
              "joinFailed",
              "Couldn't confirm that the phone joined \"\(attempt.ssid)\". Check the password and that "
                + "the device is in range. The app also needs the Access Wi-Fi Information entitlement."
            ))
          return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          self.waitUntilJoined(attempt, until: until)
        }
      }
    }
  }

  private func finish(_ attempt: ConnectAttempt, _ value: Any) {
    guard !attempt.settled else { return }
    attempt.settled = true
    attempt.timer?.cancel()
    if self.attempt === attempt {
      self.attempt = nil
    }
    attempt.result(value)
  }

  private static func isAlreadyAssociated(_ error: NSError) -> Bool {
    error.domain == NEHotspotConfigurationErrorDomain
      && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue
  }

  private func hotspotError(_ error: NSError, ssid: String) -> FlutterError {
    guard error.domain == NEHotspotConfigurationErrorDomain else {
      return iotError("joinFailed", "Couldn't join \"\(ssid)\": \(error.localizedDescription)")
    }
    switch error.code {
    case NEHotspotConfigurationError.userDenied.rawValue:
      return iotError("userCancelled", "The user declined to join \"\(ssid)\".")
    case NEHotspotConfigurationError.invalidSSID.rawValue,
      NEHotspotConfigurationError.invalidSSIDPrefix.rawValue:
      return iotError("invalidArgument", "\"\(ssid)\" isn't a valid network name.")
    case NEHotspotConfigurationError.invalidWPAPassphrase.rawValue,
      NEHotspotConfigurationError.invalidWEPPassphrase.rawValue:
      return iotError("invalidArgument", "The password isn't valid for this kind of network.")
    case NEHotspotConfigurationError.applicationIsNotInForeground.rawValue:
      return iotError("failed", "The app has to be in the foreground to join a Wi-Fi network.")
    case NEHotspotConfigurationError.pending.rawValue:
      return iotError("busy", "iOS is still handling an earlier request to join a network.")
    case NEHotspotConfigurationError.internal.rawValue:
      return iotError(
        "joinFailed",
        "iOS couldn't join \"\(ssid)\". Check that the app has the Hotspot Configuration entitlement.")
    default:
      return iotError("joinFailed", "Couldn't join \"\(ssid)\": \(error.localizedDescription)")
    }
  }

  // MARK: - Sessions

  private func startSession(ssid: String) -> Session {
    let session = Session(id: nextSessionId, ssid: ssid)
    nextSessionId += 1
    self.session = session
    session.monitor.pathUpdateHandler = { [weak self, weak session] _ in
      DispatchQueue.main.async {
        guard let self = self, let session = session else { return }
        self.scheduleCheck(session)
      }
    }
    session.monitor.start(queue: monitorQueue)
    session.activeObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self, weak session] _ in
      guard let self = self, let session = session else { return }
      self.scheduleCheck(session)
    }
    return session
  }

  /// Checks, shortly after a Wi-Fi change, that the phone is still on the
  /// session's network. Two misses in a row end the session, so a brief
  /// hiccup doesn't.
  private func scheduleCheck(_ session: Session) {
    guard self.session === session, !session.checkScheduled else { return }
    session.checkScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak session] in
      guard let self = self, let session = session, self.session === session else { return }
      session.checkScheduled = false
      // The SSID isn't reliable in the background; check again when active.
      guard UIApplication.shared.applicationState == .active else { return }
      NEHotspotNetwork.fetchCurrent { network in
        DispatchQueue.main.async {
          guard self.session === session else { return }
          if network?.ssid == session.ssid {
            session.missedChecks = 0
            return
          }
          session.missedChecks += 1
          if session.missedChecks >= 2 {
            self.endSession(session, lost: true, forget: true)
          } else {
            self.scheduleCheck(session)
          }
        }
      }
    }
  }

  private func endSession(_ session: Session, lost: Bool, forget: Bool) {
    guard self.session === session else { return }
    self.session = nil
    session.monitor.cancel()
    if let observer = session.activeObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    if forget {
      NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: session.ssid)
    }
    if lost {
      eventSink?(["event": "sessionLost", "sessionId": session.id])
    }
  }

  private func release(_ args: [String: Any], _ result: @escaping FlutterResult) {
    let id = (args["sessionId"] as? NSNumber)?.intValue
    let forget = args["forget"] as? Bool ?? true
    if let session = session, session.id == id {
      endSession(session, lost: false, forget: forget)
    }
    result(nil)
  }

  private func forget(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let ssid = args["ssid"] as? String, !ssid.isEmpty else {
      result(iotError("invalidArgument", "Missing argument 'ssid'."))
      return
    }
    if let session = session, session.ssid == ssid {
      endSession(session, lost: false, forget: true)
    } else {
      NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }
    result(nil)
  }

  // MARK: - Network info

  private func currentNetwork(_ result: @escaping FlutterResult) {
    NEHotspotNetwork.fetchCurrent { network in
      DispatchQueue.main.async {
        result(
          [
            "ssid": nullable(network?.ssid),
            "bssid": nullable(network.flatMap { $0.bssid.isEmpty ? nil : $0.bssid }),
            "ipAddress": nullable(WifiController.wifiIPv4Address()),
            "gateway": NSNull(),
          ] as [String: Any])
      }
    }
  }

  private func openSettings(_ result: @escaping FlutterResult) {
    guard let url = URL(string: UIApplication.openSettingsURLString) else {
      result(nil)
      return
    }
    UIApplication.shared.open(url, options: [:]) { _ in result(nil) }
  }

  /// The phone's IPv4 address on Wi-Fi (`en0`), if it has one.
  static func wifiIPv4Address() -> String? {
    var addresses: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
    defer { freeifaddrs(addresses) }
    for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let interface = pointer.pointee
      guard let address = interface.ifa_addr,
        address.pointee.sa_family == UInt8(AF_INET),
        (Int32(interface.ifa_flags) & IFF_UP) != 0,
        String(cString: interface.ifa_name) == "en0"
      else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let status = getnameinfo(
        address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
        NI_NUMERICHOST)
      if status == 0 {
        return host.withUnsafeBufferPointer { buffer in
          buffer.baseAddress.map { String(cString: $0) }
        }
      }
    }
    return nil
  }
}
