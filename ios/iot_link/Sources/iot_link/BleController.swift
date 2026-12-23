import CoreBluetooth
import Flutter
import Foundation

/// Scans for, connects to, and talks to Bluetooth Low Energy devices with
/// CoreBluetooth.
///
/// The central manager is created on first use, because creating it shows the
/// Bluetooth permission prompt. Dart runs one GATT operation per device at a
/// time, so each connection has at most one pending operation.
///
/// Everything here runs on the main thread.
final class BleController: NSObject, FlutterStreamHandler, CBCentralManagerDelegate {
  private var central: CBCentralManager?
  private var eventSink: FlutterEventSink?
  private var stateWaiters: [(CBCentralManager) -> Void] = []
  private var peripherals: [UUID: CBPeripheral] = [:]
  private var connections: [UUID: BleConnection] = [:]
  private var scanning = false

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

  func emit(_ event: [String: Any]) {
    eventSink?(event)
  }

  // MARK: - Methods

  func handle(_ method: String, _ args: [String: Any], _ result: @escaping FlutterResult) {
    switch method {
    case "checkPermission":
      result(Self.permissionStatus())
    case "requestPermission":
      requestPermission(result)
    case "adapterState":
      withCentral(result) { central in result(Self.stateName(central.state)) }
    case "startScan":
      startScan(args, result)
    case "stopScan":
      stopScan()
      result(nil)
    case "connect":
      connect(args, result)
    case "disconnect":
      if let id = Self.deviceId(args), let connection = connections[id] {
        connection.disconnect(result)
      } else {
        result(nil)
      }
    case "discoverServices", "requestMtu", "read", "write", "setNotify", "readRssi":
      guard let id = Self.deviceId(args), let connection = connections[id], connection.isReady
      else {
        result(iotError("disconnected", "The device isn't connected."))
        return
      }
      connection.handle(method, args, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func dispose() {
    stopScan()
    for connection in Array(connections.values) {
      connection.close()
    }
    connections.removeAll()
    stateWaiters.removeAll()
    central?.delegate = nil
    central = nil
  }

  func remove(_ connection: BleConnection) {
    let id = connection.peripheral.identifier
    if connections[id] === connection {
      connections[id] = nil
    }
  }

  // MARK: - Permission and state

  private static func permissionStatus() -> String {
    switch CBManager.authorization {
    case .allowedAlways: return "granted"
    case .denied, .restricted: return "permanentlyDenied"
    case .notDetermined: return "denied"
    @unknown default: return "denied"
    }
  }

  private static func stateName(_ state: CBManagerState) -> String {
    switch state {
    case .poweredOn: return "on"
    case .poweredOff: return "off"
    case .unauthorized: return "unauthorized"
    case .unsupported: return "unsupported"
    case .resetting, .unknown: return "unknown"
    @unknown default: return "unknown"
    }
  }

  private func requestPermission(_ result: @escaping FlutterResult) {
    guard CBManager.authorization == .notDetermined else {
      result(Self.permissionStatus())
      return
    }
    // Creating the central shows the prompt.
    guard ensureCentral(result) != nil else { return }
    waitForAuthorization(result)
  }

  /// Answers once the user has responded to the prompt. iOS doesn't always
  /// report the answer to the delegate (for example while Bluetooth is off),
  /// so this polls.
  private func waitForAuthorization(_ result: @escaping FlutterResult) {
    guard CBManager.authorization == .notDetermined else {
      result(Self.permissionStatus())
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      self?.waitForAuthorization(result)
    }
  }

  /// Returns the central manager, creating it if needed, or reports an error
  /// to `result` and returns `nil` when the app can't use Bluetooth.
  private func ensureCentral(_ result: FlutterResult) -> CBCentralManager? {
    if let central {
      return central
    }
    // Without this key, iOS ends the app as soon as the central is created.
    guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    else {
      result(
        iotError(
          "permissionNotDeclared",
          "Add NSBluetoothAlwaysUsageDescription to your app's Info.plist."))
      return nil
    }
    let central = CBCentralManager(
      delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    self.central = central
    return central
  }

  /// Runs `body` once the central manager knows the Bluetooth state.
  private func withCentral(
    _ result: @escaping FlutterResult, _ body: @escaping (CBCentralManager) -> Void
  ) {
    guard let central = ensureCentral(result) else { return }
    if central.state == .unknown || central.state == .resetting {
      stateWaiters.append(body)
    } else {
      body(central)
    }
  }

  private func requirePoweredOn(_ central: CBCentralManager, _ result: FlutterResult) -> Bool {
    switch central.state {
    case .poweredOn:
      return true
    case .poweredOff:
      result(iotError("bluetoothOff", "Bluetooth is turned off."))
    case .unauthorized:
      result(
        iotError(
          "permissionDenied", "The app may not use Bluetooth. Allow it in the Settings app."))
    case .unsupported:
      result(iotError("unsupported", "This device doesn't support Bluetooth Low Energy."))
    default:
      result(iotError("failed", "Bluetooth isn't ready yet. Try again."))
    }
    return false
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    emit(["event": "adapterState", "state": Self.stateName(central.state)])
    if central.state != .poweredOn {
      // iOS stops scans, drops connections and forgets peripherals without
      // telling each one.
      scanning = false
      peripherals.removeAll()
      for connection in Array(connections.values) {
        connection.bluetoothTurnedOff()
      }
    }
    guard central.state != .unknown, central.state != .resetting else { return }
    let waiters = stateWaiters
    stateWaiters.removeAll()
    for waiter in waiters {
      waiter(central)
    }
  }

  // MARK: - Scanning

  private func startScan(_ args: [String: Any], _ result: @escaping FlutterResult) {
    let uuids = args["serviceUuids"] as? [String] ?? []
    let services = uuids.compactMap(Self.cbuuid)
    guard services.count == uuids.count else {
      result(iotError("invalidArgument", "Invalid service UUID in \(uuids)."))
      return
    }
    let allowDuplicates = args["allowDuplicates"] as? Bool ?? false
    withCentral(result) { [weak self] central in
      guard let self, self.requirePoweredOn(central, result) else { return }
      if central.isScanning {
        central.stopScan()
      }
      central.scanForPeripherals(
        withServices: services.isEmpty ? nil : services,
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: allowDuplicates])
      self.scanning = true
      result(nil)
    }
  }

  private func stopScan() {
    scanning = false
    if let central, central.state == .poweredOn, central.isScanning {
      central.stopScan()
    }
  }

  func centralManager(
    _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any], rssi RSSI: NSNumber
  ) {
    peripherals[peripheral.identifier] = peripheral
    // 127 means iOS has no reading.
    guard scanning, RSSI.intValue != 127 else { return }

    var manufacturerData: [Int: FlutterStandardTypedData] = [:]
    if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
      data.count >= 2
    {
      // The first two bytes are the company ID, least significant first.
      let bytes = [UInt8](data)
      let company = Int(bytes[0]) | (Int(bytes[1]) << 8)
      manufacturerData[company] = FlutterStandardTypedData(bytes: Data(bytes[2...]))
    }
    var serviceData: [String: FlutterStandardTypedData] = [:]
    if let map = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
      for (uuid, data) in map {
        serviceData[uuid.uuidString] = FlutterStandardTypedData(bytes: data)
      }
    }
    let services =
      (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
    let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
    let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
    let txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue

    emit([
      "event": "scanResult",
      "deviceId": peripheral.identifier.uuidString,
      "name": nullable(name),
      "rssi": RSSI.intValue,
      "serviceUuids": services,
      "manufacturerData": manufacturerData,
      "serviceData": serviceData,
      "connectable": nullable(connectable),
      "txPowerLevel": nullable(txPower),
    ])
  }

  // MARK: - Connections

  private func connect(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let id = Self.deviceId(args) else {
      result(
        iotError(
          "invalidArgument",
          "On iOS the device ID is a UUID. Use the deviceId from a scan result."))
      return
    }
    let timeoutMs = (args["timeoutMs"] as? NSNumber)?.intValue ?? 15000
    withCentral(result) { [weak self] central in
      guard let self, self.requirePoweredOn(central, result) else { return }
      if let existing = self.connections[id] {
        if existing.isReady {
          result(existing.connectionMap())
        } else {
          result(iotError("busy", "Already connecting to \(id.uuidString)."))
        }
        return
      }
      guard
        let peripheral = self.peripherals[id]
          ?? central.retrievePeripherals(withIdentifiers: [id]).first
      else {
        result(
          iotError(
            "deviceNotFound", "No device with ID \(id.uuidString) is known. Scan for it first."))
        return
      }
      self.peripherals[id] = peripheral
      let connection = BleConnection(controller: self, central: central, peripheral: peripheral)
      self.connections[id] = connection
      connection.connect(timeoutMs: timeoutMs, result: result)
    }
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    connections[peripheral.identifier]?.didConnect()
  }

  func centralManager(
    _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
  ) {
    connections[peripheral.identifier]?.didFailToConnect(error)
  }

  func centralManager(
    _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
  ) {
    connections[peripheral.identifier]?.didDisconnect()
  }

  // MARK: - UUIDs

  static func deviceId(_ args: [String: Any]) -> UUID? {
    (args["deviceId"] as? String).flatMap { UUID(uuidString: $0) }
  }

  private static let baseSuffix = "-0000-1000-8000-00805f9b34fb"

  /// Turns a full UUID from Dart into a `CBUUID`, in the short form for
  /// Bluetooth SIG UUIDs, which is how devices advertise them. Returns `nil`
  /// for anything that isn't a UUID, which `CBUUID` would crash on.
  static func cbuuid(_ uuid: String) -> CBUUID? {
    guard UUID(uuidString: uuid) != nil else { return nil }
    let lower = uuid.lowercased()
    if lower.hasSuffix(baseSuffix) {
      let prefix = String(lower.prefix(8))
      return CBUUID(string: prefix.hasPrefix("0000") ? String(prefix.dropFirst(4)) : prefix)
    }
    return CBUUID(string: uuid)
  }

  /// The full lowercase form of a UUID, as Dart's `normalizeBleUuid` writes it.
  static func normalize(_ uuid: String) -> String {
    let lower = uuid.lowercased()
    switch lower.count {
    case 4: return "0000\(lower)\(baseSuffix)"
    case 8: return "\(lower)\(baseSuffix)"
    default: return lower
    }
  }
}

/// One device connection and its pending GATT operation.
final class BleConnection: NSObject, CBPeripheralDelegate {
  private final class Pending {
    let kind: String
    let characteristic: CBCharacteristic?
    let result: FlutterResult
    var timeout: DispatchWorkItem?
    var value: Data?

    init(kind: String, characteristic: CBCharacteristic?, result: @escaping FlutterResult) {
      self.kind = kind
      self.characteristic = characteristic
      self.result = result
    }
  }

  let peripheral: CBPeripheral
  private weak var controller: BleController?
  private let central: CBCentralManager
  private var connectResult: FlutterResult?
  private var connectTimeout: DispatchWorkItem?
  private var pending: Pending?
  private var disconnectResults: [FlutterResult] = []
  private var discoveryCompletion: ((Error?) -> Void)?
  private var servicesLeft = 0
  private var discoveryError: Error?
  private var closed = false

  /// Connected, with services discovered.
  private(set) var isReady = false

  private var id: String { peripheral.identifier.uuidString }

  /// The ATT MTU in use. iOS negotiates it itself.
  private var mtu: Int { peripheral.maximumWriteValueLength(for: .withoutResponse) + 3 }

  init(controller: BleController, central: CBCentralManager, peripheral: CBPeripheral) {
    self.controller = controller
    self.central = central
    self.peripheral = peripheral
    super.init()
    peripheral.delegate = self
  }

  // MARK: Lifecycle

  func connect(timeoutMs: Int, result: @escaping FlutterResult) {
    connectResult = result
    let timeout = DispatchWorkItem { [weak self] in
      self?.failConnect(
        "timeout",
        "Couldn't connect in time. Check that the device is on, in range, and not connected "
          + "to another phone.")
    }
    connectTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: timeout)
    central.connect(peripheral, options: nil)
  }

  func didConnect() {
    guard connectResult != nil else { return }
    discover { [weak self] error in
      guard let self, let result = self.connectResult else { return }
      if let error {
        self.failConnect(
          "connectionFailed",
          "Couldn't discover the device's services: \(error.localizedDescription)")
        return
      }
      self.connectResult = nil
      self.connectTimeout?.cancel()
      self.isReady = true
      result(self.connectionMap())
    }
  }

  func didFailToConnect(_ error: Error?) {
    failConnect(
      "connectionFailed", "Couldn't connect: \(error?.localizedDescription ?? "unknown error").")
  }

  func bluetoothTurnedOff() {
    if connectResult != nil {
      failConnect("bluetoothOff", "Bluetooth was turned off.")
    } else {
      didDisconnect()
    }
  }

  func didDisconnect() {
    if connectResult != nil {
      failConnect("connectionFailed", "The device disconnected while connecting.")
      return
    }
    guard !closed else { return }
    let wasReady = isReady
    let operation = pending
    let waiting = disconnectResults
    disconnectResults.removeAll()
    close()
    operation?.result(iotError("disconnected", "The device disconnected."))
    if wasReady {
      controller?.emit(["event": "disconnected", "deviceId": id])
    }
    for result in waiting {
      result(nil)
    }
  }

  func disconnect(_ result: @escaping FlutterResult) {
    if connectResult != nil {
      failConnect("connectionFailed", "The connection attempt was cancelled.")
      result(nil)
      return
    }
    disconnectResults.append(result)
    if peripheral.state == .disconnected {
      didDisconnect()
      return
    }
    central.cancelPeripheralConnection(peripheral)
    // In case iOS never reports the disconnection; finish anyway.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      self?.didDisconnect()
    }
  }

  func close() {
    guard !closed else { return }
    closed = true
    isReady = false
    connectTimeout?.cancel()
    pending?.timeout?.cancel()
    pending = nil
    discoveryCompletion = nil
    controller?.remove(self)
    if peripheral.state != .disconnected {
      central.cancelPeripheralConnection(peripheral)
    }
  }

  private func failConnect(_ code: String, _ message: String) {
    guard let result = connectResult else { return }
    connectResult = nil
    close()
    result(iotError(code, message))
  }

  func connectionMap() -> [String: Any] {
    ["mtu": mtu, "services": servicesList()]
  }

  private func servicesList() -> [[String: Any]] {
    (peripheral.services ?? []).map { service -> [String: Any] in
      let characteristics = (service.characteristics ?? []).map {
        characteristic -> [String: Any] in
        [
          "uuid": characteristic.uuid.uuidString,
          "properties": Self.propertyNames(characteristic.properties),
        ]
      }
      return ["uuid": service.uuid.uuidString, "characteristics": characteristics]
    }
  }

  private static func propertyNames(_ properties: CBCharacteristicProperties) -> [String] {
    var names: [String] = []
    if properties.contains(.read) { names.append("read") }
    if properties.contains(.write) { names.append("write") }
    if properties.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
    if properties.contains(.notify) { names.append("notify") }
    if properties.contains(.indicate) { names.append("indicate") }
    return names
  }

  // MARK: Discovery

  private func discover(_ completion: @escaping (Error?) -> Void) {
    discoveryCompletion = completion
    discoveryError = nil
    peripheral.discoverServices(nil)
  }

  private func finishDiscovery(_ error: Error?) {
    let completion = discoveryCompletion
    discoveryCompletion = nil
    completion?(error)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    if let error {
      finishDiscovery(error)
      return
    }
    let services = peripheral.services ?? []
    servicesLeft = services.count
    if services.isEmpty {
      finishDiscovery(nil)
      return
    }
    for service in services {
      peripheral.discoverCharacteristics(nil, for: service)
    }
  }

  func peripheral(
    _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
  ) {
    if let error, discoveryError == nil {
      discoveryError = error
    }
    servicesLeft -= 1
    if servicesLeft == 0 {
      finishDiscovery(discoveryError)
    }
  }

  // MARK: Operations

  func handle(_ method: String, _ args: [String: Any], _ result: @escaping FlutterResult) {
    guard pending == nil else {
      result(iotError("busy", "Another operation on this device is still running."))
      return
    }
    switch method {
    case "discoverServices":
      start("discoverServices", nil, result)
      discover { [weak self] error in
        guard let self else { return }
        let services = self.servicesList()
        self.finish("discoverServices", nil) { reply in
          if let error {
            reply(
              iotError(
                "gattError", "Couldn't discover the services: \(error.localizedDescription)"))
          } else {
            reply(services)
          }
        }
      }
    case "requestMtu":
      // iOS negotiates the MTU itself; report the one in use.
      result(mtu)
    case "readRssi":
      start("readRssi", nil, result)
      peripheral.readRSSI()
    case "read":
      guard let characteristic = characteristic(args, result) else { return }
      start("read", characteristic, result)
      peripheral.readValue(for: characteristic)
    case "write":
      guard let characteristic = characteristic(args, result) else { return }
      guard let value = (args["value"] as? FlutterStandardTypedData)?.data else {
        result(iotError("invalidArgument", "Missing argument 'value'."))
        return
      }
      if args["withResponse"] as? Bool ?? true {
        start("write", characteristic, result)
        peripheral.writeValue(value, for: characteristic, type: .withResponse)
      } else if peripheral.canSendWriteWithoutResponse {
        peripheral.writeValue(value, for: characteristic, type: .withoutResponse)
        result(nil)
      } else {
        // Wait until CoreBluetooth has room; see peripheralIsReady.
        start("writeWithoutResponse", characteristic, result).value = value
      }
    case "setNotify":
      guard let characteristic = characteristic(args, result) else { return }
      start("setNotify", characteristic, result)
      peripheral.setNotifyValue(args["enabled"] as? Bool ?? true, for: characteristic)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @discardableResult
  private func start(
    _ kind: String, _ characteristic: CBCharacteristic?, _ result: @escaping FlutterResult
  ) -> Pending {
    let operation = Pending(kind: kind, characteristic: characteristic, result: result)
    let timeout = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.pending === operation else { return }
      self.pending = nil
      operation.result(iotError("timeout", "The device didn't answer in time."))
    }
    operation.timeout = timeout
    pending = operation
    DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
    return operation
  }

  /// Finishes the pending operation if it is a `kind` on `characteristic`.
  private func finish(
    _ kind: String, _ characteristic: CBCharacteristic?, _ reply: (@escaping FlutterResult) -> Void
  ) {
    guard let operation = pending, operation.kind == kind,
      characteristic == nil || operation.characteristic === characteristic
    else { return }
    pending = nil
    operation.timeout?.cancel()
    reply(operation.result)
  }

  private func characteristic(_ args: [String: Any], _ result: FlutterResult) -> CBCharacteristic?
  {
    guard let serviceUuid = args["service"] as? String,
      let characteristicUuid = args["characteristic"] as? String
    else {
      result(iotError("invalidArgument", "Missing service or characteristic."))
      return nil
    }
    let wantedService = BleController.normalize(serviceUuid)
    let wantedCharacteristic = BleController.normalize(characteristicUuid)
    guard
      let service = peripheral.services?.first(where: {
        BleController.normalize($0.uuid.uuidString) == wantedService
      })
    else {
      result(iotError("attributeNotFound", "The device has no service \(serviceUuid)."))
      return nil
    }
    guard
      let characteristic = service.characteristics?.first(where: {
        BleController.normalize($0.uuid.uuidString) == wantedCharacteristic
      })
    else {
      result(
        iotError(
          "attributeNotFound", "Service \(serviceUuid) has no characteristic \(characteristicUuid)."
        ))
      return nil
    }
    return characteristic
  }

  // MARK: CBPeripheralDelegate

  func peripheral(
    _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
  ) {
    if let operation = pending, operation.kind == "read",
      operation.characteristic === characteristic
    {
      finish("read", characteristic) { reply in
        if let error {
          reply(iotError("gattError", "Couldn't read the value: \(error.localizedDescription)"))
        } else {
          reply(FlutterStandardTypedData(bytes: characteristic.value ?? Data()))
        }
      }
      return
    }
    guard error == nil, let value = characteristic.value, let service = characteristic.service
    else { return }
    controller?.emit([
      "event": "notification",
      "deviceId": id,
      "service": service.uuid.uuidString,
      "characteristic": characteristic.uuid.uuidString,
      "value": FlutterStandardTypedData(bytes: value),
    ])
  }

  func peripheral(
    _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?
  ) {
    finish("write", characteristic) { reply in
      if let error {
        reply(iotError("gattError", "Couldn't write the value: \(error.localizedDescription)"))
      } else {
        reply(nil)
      }
    }
  }

  func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
    guard let operation = pending, operation.kind == "writeWithoutResponse",
      let characteristic = operation.characteristic, let value = operation.value
    else { return }
    peripheral.writeValue(value, for: characteristic, type: .withoutResponse)
    finish("writeWithoutResponse", characteristic) { reply in reply(nil) }
  }

  func peripheral(
    _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    finish("setNotify", characteristic) { reply in
      if let error {
        reply(
          iotError(
            "gattError", "Couldn't change notifications: \(error.localizedDescription)"))
      } else {
        reply(nil)
      }
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
    finish("readRssi", nil) { reply in
      if let error {
        reply(
          iotError(
            "gattError", "Couldn't read the signal strength: \(error.localizedDescription)"))
      } else {
        reply(RSSI.intValue)
      }
    }
  }
}
