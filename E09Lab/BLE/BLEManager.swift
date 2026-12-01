import CoreBluetooth
import E09Core
import Foundation
import Observation

// MARK: - Public types of the BLE layer

/// A Bluetooth device seen during a scan.
struct DiscoveredDevice: Identifiable, Equatable {
    /// CoreBluetooth peripheral identifier (stable per phone, not the hardware address).
    let id: UUID
    var name: String
    var rssi: Int
    /// How strongly the advertisement looks like an E09 (see ``E09Advertisement``).
    var match: E09Advertisement.Match
    /// Raw manufacturer data in hex (company identifier first).
    var manufacturerHex: String
    /// Service UUIDs present in the advertisement. The E09 advertises **none**.
    var advertisedServices: [String]
    var lastSeen: Date
}

/// Lifecycle of the connection to the glasses.
enum ConnectionState: Equatable {
    /// Nothing in progress.
    case idle
    /// Scanning for advertisements.
    case scanning
    /// `connect` issued, waiting for the link.
    case connecting
    /// Link up, discovering services and characteristics, enabling notifications.
    case discovering
    /// Notifications on both characteristics are confirmed and the handshake has been sent.
    case ready
    /// The last attempt failed (the associated text says why).
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "Not connected"
        case .scanning: return "Scanning…"
        case .connecting: return "Connecting…"
        case .discovering: return "Discovering services…"
        case .ready: return "Connected"
        case .failed(let reason): return "Failed: \(reason)"
        }
    }
}

/// Something received from the glasses, delivered to observers (see ``BLEManager/addObserver(_:)``).
enum GlassesNotification {
    /// A command-channel frame (`AA14`). `uptime` is `ProcessInfo.systemUptime` at reception.
    case command(CommandFrame, uptime: TimeInterval)
    /// A file-channel frame (`AA15`), i.e. part of a BLE photo.
    case file(FileFrame, uptime: TimeInterval)
    /// The standard Battery Service level (0–100).
    case standardBattery(Int)
    /// The link dropped.
    case connectionLost(reason: String?)
}

// MARK: - BLEManager

/// Owns the CoreBluetooth stack and speaks the E09 protocol over it.
///
/// ## Responsibilities
/// * **Scanning** without a service filter (the `AA12` service is not advertised, so the glasses can only be
///   recognised by name and manufacturer data). *Consequence for background use:* iOS only delivers scan results to
///   a backgrounded app when a service filter is given, so after the first connection the app **reconnects by
///   peripheral identifier** (`retrievePeripherals`) and keeps a pending connection instead of scanning.
/// * **Connection** and **state restoration** (`CBCentralManagerOptionRestoreIdentifierKey`): if iOS terminates the
///   app while a connection is up, it relaunches it in the background when the glasses send data.
/// * **Writes**: serialised, at least 50 ms apart (a documented requirement; skipping it produced connections that
///   look alive but drop commands).
/// * **Requests**: ``request(_:payload:expect:timeout:)`` sends a command and awaits the matching answer.
/// * **Observers**: every notification is fanned out to registered closures; experiments use them to watch the
///   microphone stream, photo frames and button events without owning the Bluetooth stack.
///
/// The class is `@MainActor`: CoreBluetooth is created on the main queue, so every delegate callback already runs
/// there and the SwiftUI views can read the observable properties directly.
@MainActor
@Observable
final class BLEManager: NSObject {

    // MARK: Observable state (read by the UI)

    private(set) var state: ConnectionState = .idle
    private(set) var bluetoothState: CBManagerState = .unknown
    private(set) var devices: [DiscoveredDevice] = []
    private(set) var connectedName: String?
    private(set) var identity = DeviceIdentity()
    /// Battery level from the proprietary `GET_BATTERY` answer.
    private(set) var batteryPercent: Int?
    private(set) var charging = false
    /// GATT layout of the connected device (services → characteristics → properties), for the identity report.
    private(set) var gatt: [[String: Any]] = []
    /// The advertisement that led to the current connection (name, manufacturer data, rssi, services).
    private(set) var connectedAdvertisement: [String: Any] = [:]
    /// Number of unexpected disconnections since launch (a background-endurance indicator).
    private(set) var disconnectCount = 0
    /// Whether the app was relaunched by iOS through state restoration.
    private(set) var restoredByIOS = false

    var isReady: Bool { state == .ready }

    // MARK: Dependencies

    @ObservationIgnored private let log: LabLog
    @ObservationIgnored private let settings: LabSettings

    // MARK: CoreBluetooth objects

    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var knownPeripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var active: CBPeripheral?
    @ObservationIgnored private var commandWrite: CBCharacteristic?
    @ObservationIgnored private var commandNotify: CBCharacteristic?
    @ObservationIgnored private var fileNotify: CBCharacteristic?
    @ObservationIgnored private var manualDisconnect = false
    @ObservationIgnored private var scanStopTask: Task<Void, Never>?

    private static let serviceUUID = CBUUID(string: E09.GATT.service)
    private static let writeUUID = CBUUID(string: E09.GATT.commandWrite)
    private static let notifyUUID = CBUUID(string: E09.GATT.commandNotify)
    private static let fileUUID = CBUUID(string: E09.GATT.fileNotify)
    private static let batteryServiceUUID = CBUUID(string: E09.GATT.batteryService)
    private static let batteryLevelUUID = CBUUID(string: E09.GATT.batteryLevel)
    private static let auxServiceUUID = CBUUID(string: E09.GATT.auxiliaryService)

    /// Identifier iOS uses to hand the connection back to the app after it was terminated in the background.
    private static let restoreIdentifier = "org.eu.sctg-development.e09lab.central"

    // MARK: Write queue / requests / observers

    private struct PendingWrite {
        let data: Data
        let continuation: CheckedContinuation<Bool, Never>
    }

    /// Awaiting the answer to one request.
    private final class Waiter {
        let expect: UInt8
        let startedAt: TimeInterval
        var continuation: CheckedContinuation<(payload: [UInt8], latency: TimeInterval)?, Never>?
        init(expect: UInt8, startedAt: TimeInterval, continuation: CheckedContinuation<(payload: [UInt8], latency: TimeInterval)?, Never>) {
            self.expect = expect
            self.startedAt = startedAt
            self.continuation = continuation
        }
    }

    @ObservationIgnored private var writeQueue: [PendingWrite] = []
    @ObservationIgnored private var currentWrite: PendingWrite?
    @ObservationIgnored private var waiters: [Waiter] = []
    @ObservationIgnored private var observers: [UUID: (GlassesNotification) -> Void] = [:]

    // MARK: Init

    /// Creates the manager and the underlying `CBCentralManager` (which starts Bluetooth and, if the app was
    /// relaunched by iOS, immediately delivers ``centralManager(_:willRestoreState:)``).
    init(log: LabLog, settings: LabSettings) {
        self.log = log
        self.settings = settings
        super.init()
        central = CBCentralManager(
            delegate: self, queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier])
    }

    // MARK: - Scanning and connecting

    /// Starts a 20-second scan and fills ``devices``.
    ///
    /// The scan has **no service filter**, which is why it only works in the foreground (see the class comment).
    func startScan() {
        guard central.state == .poweredOn else {
            log.warn("ble", "cannot scan: Bluetooth state is \(central.state.rawValue)")
            return
        }
        devices.removeAll()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        state = .scanning
        log.log("ble", "scan started (no service filter)")
        scanStopTask?.cancel()
        scanStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled else { return }
            self?.stopScan()
        }
    }

    /// Stops scanning (no effect on an existing connection).
    func stopScan() {
        scanStopTask?.cancel()
        central.stopScan()
        if state == .scanning { state = .idle }
        log.log("ble", "scan stopped, \(devices.count) device(s) listed")
    }

    /// Connects to a device found by the scan.
    func connect(to device: DiscoveredDevice) {
        guard let peripheral = knownPeripherals[device.id] else { return }
        begin(peripheral, advertisement: [
            "peripheralName": device.name, "rssi": device.rssi,
            "manufacturerDataHex": device.manufacturerHex, "advertisedServices": device.advertisedServices,
        ])
    }

    /// Connects to the peripheral remembered from the last session, **without scanning**.
    ///
    /// `connect` on a known peripheral is a *pending* connection: iOS keeps it alive indefinitely and completes it
    /// when the glasses appear, including while the app is in the background. This is the only reliable way to
    /// reach an E09 from the background because its advertisement carries no service UUID to filter on.
    func reconnectToLastDevice() {
        guard central.state == .poweredOn, let text = settings.lastPeripheralID, let uuid = UUID(uuidString: text) else { return }
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first else {
            log.warn("ble", "remembered peripheral \(text) is unknown to iOS now (scan again)")
            return
        }
        log.log("ble", "reconnecting to the remembered peripheral without scanning")
        begin(peripheral, advertisement: [:])
    }

    private func begin(_ peripheral: CBPeripheral, advertisement: [String: Any]) {
        stopScanQuietly()
        manualDisconnect = false
        knownPeripherals[peripheral.identifier] = peripheral
        active = peripheral
        peripheral.delegate = self
        connectedAdvertisement = advertisement
        settings.lastPeripheralID = peripheral.identifier.uuidString
        state = .connecting
        log.log("ble", "connecting to \(peripheral.name ?? peripheral.identifier.uuidString)")
        central.connect(peripheral, options: nil)
    }

    private func stopScanQuietly() {
        scanStopTask?.cancel()
        central.stopScan()
    }

    /// Disconnects and disables automatic reconnection until the next `connect`.
    func disconnect() {
        manualDisconnect = true
        if let active { central.cancelPeripheralConnection(active) }
        state = .idle
    }

    // MARK: - Sending

    /// Queues one command for writing.
    ///
    /// Writes are serialised and spaced by 50 ms. The call returns when CoreBluetooth confirmed the write
    /// (the characteristic uses write-with-response).
    ///
    /// - Returns: `true` if the write was acknowledged; `false` if not connected or the write failed.
    @discardableResult
    func send(_ command: UInt8, payload: [UInt8] = []) async -> Bool {
        guard active != nil, commandWrite != nil, state == .ready || state == .discovering else { return false }
        let data = Data(FrameCodec.makeCommand(command, payload: payload))
        return await withCheckedContinuation { continuation in
            writeQueue.append(PendingWrite(data: data, continuation: continuation))
            pumpWrites()
        }
    }

    private func pumpWrites() {
        guard currentWrite == nil, !writeQueue.isEmpty, let active, let characteristic = commandWrite else { return }
        let item = writeQueue.removeFirst()
        currentWrite = item
        active.writeValue(item.data, for: characteristic, type: .withResponse)
    }

    /// Sends a command and waits for the answer.
    ///
    /// - Parameters:
    ///   - command: command to send.
    ///   - payload: parameter bytes.
    ///   - expect: identifier of the answer; defaults to the command itself (most answers reuse it).
    ///   - timeout: seconds to wait.
    /// - Returns: the answer's payload and the delay from the call to the answer, or `nil` on timeout/failure.
    ///   Stale answers to earlier, timed-out requests with the same identifier can satisfy a later request.
    func request(_ command: UInt8, payload: [UInt8] = [], expect: UInt8? = nil,
                 timeout: TimeInterval = 5) async -> (payload: [UInt8], latency: TimeInterval)? {
        let wanted = expect ?? command
        return await withCheckedContinuation { continuation in
            let waiter = Waiter(expect: wanted, startedAt: ProcessInfo.processInfo.systemUptime, continuation: continuation)
            waiters.append(waiter)
            Task { [weak self] in
                let sent = await self?.send(command, payload: payload) ?? false
                if !sent { self?.finish(waiter, with: nil) }
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finish(waiter, with: nil)
            }
        }
    }

    private func finish(_ waiter: Waiter, with value: (payload: [UInt8], latency: TimeInterval)?) {
        guard let continuation = waiter.continuation else { return }       // already resolved
        waiter.continuation = nil
        waiters.removeAll { $0 === waiter }
        continuation.resume(returning: value)
    }

    // MARK: - Observers

    /// Registers a closure called (on the main actor) for every notification.
    ///
    /// - Returns: a token for ``removeObserver(_:)``. Observers must be cheap: the microphone stream calls them
    ///   about 50 times per second.
    func addObserver(_ observer: @escaping (GlassesNotification) -> Void) -> UUID {
        let token = UUID()
        observers[token] = observer
        return token
    }

    func removeObserver(_ token: UUID) { observers[token] = nil }

    private func deliver(_ notification: GlassesNotification) {
        for observer in observers.values { observer(notification) }
    }

    // MARK: - Handshake

    /// The queries the official app sends after connecting, plus the identity queries of the research tool.
    private func runHandshake() async {
        log.log("ble", "handshake: battery, identity, capabilities, clock")
        if let answer = await request(E09.Command.getBattery, payload: [E09.Param.none], timeout: 4),
           let battery = BatteryStatus.decode(answer.payload) {
            batteryPercent = battery.percent
            charging = battery.charging
        }
        var newIdentity = DeviceIdentity()
        if let answer = await request(E09.Command.customerPidVid, timeout: 4) { newIdentity.applyPidVid(answer.payload) }
        if let answer = await request(E09.Command.getDeviceInfo, timeout: 4) { newIdentity.applyDeviceInfo(answer.payload) }
        if let answer = await request(E09.Command.getSupportFunction, timeout: 4) { newIdentity.applyCapabilities(answer.payload) }
        identity = newIdentity
        if settings.syncClockOnConnect {
            let acknowledged = await request(E09.Command.time, payload: E09Clock.payload(for: Date()), timeout: 3) != nil
            log.log("ble", "clock sent, acknowledged: \(acknowledged)")
        }
        log.log("ble", "identity: project \(identity.project ?? "?"), customer \(identity.customer ?? "?"), BT \(identity.btVersion ?? "?"), ISP \(identity.ispVersion ?? "?")")
    }

    // MARK: - Helpers

    private func propertyNames(_ properties: CBCharacteristicProperties) -> [String] {
        var names: [String] = []
        if properties.contains(.read) { names.append("read") }
        if properties.contains(.write) { names.append("write") }
        if properties.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
        if properties.contains(.notify) { names.append("notify") }
        if properties.contains(.indicate) { names.append("indicate") }
        return names
    }

    private func captureGATT(_ peripheral: CBPeripheral) {
        gatt = (peripheral.services ?? []).map { service in
            [
                "service": service.uuid.uuidString,
                "characteristics": (service.characteristics ?? []).map {
                    ["uuid": $0.uuid.uuidString, "properties": propertyNames($0.properties)] as [String: Any]
                },
            ]
        }
    }

    private func failAllPending() {
        for item in writeQueue { item.continuation.resume(returning: false) }
        writeQueue.removeAll()
        currentWrite?.continuation.resume(returning: false)
        currentWrite = nil
        for waiter in waiters { finish(waiter, with: nil) }
    }

    private func resetLink() {
        commandWrite = nil
        commandNotify = nil
        fileNotify = nil
        failAllPending()
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            bluetoothState = central.state
            log.log("ble", "Bluetooth state changed to \(central.state.rawValue)")
            if central.state == .poweredOn, settings.autoReconnect, active == nil, state == .idle {
                reconnectToLastDevice()
            }
        }
    }

    /// Called first when iOS relaunches the app to deliver an event of a connection that survived its termination.
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            restoredByIOS = true
            let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
            log.log("ble", "STATE RESTORATION: iOS relaunched the app with \(restored.count) peripheral(s)")
            if let peripheral = restored.first {
                knownPeripherals[peripheral.identifier] = peripheral
                active = peripheral
                peripheral.delegate = self
                if peripheral.state == .connected {
                    state = .discovering
                    peripheral.discoverServices([Self.serviceUUID, Self.batteryServiceUUID, Self.auxServiceUUID])
                } else {
                    state = .connecting
                }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
            let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            let match = E09Advertisement.classify(localName: name, manufacturerData: manufacturer)
            let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
            let looksLikeTarget = match != .none || (name?.localizedCaseInsensitiveContains(settings.namePrefix) ?? false)
            guard looksLikeTarget || settings.showAllDevices else { return }
            knownPeripherals[peripheral.identifier] = peripheral
            let entry = DiscoveredDevice(
                id: peripheral.identifier, name: name ?? "(no name)", rssi: RSSI.intValue, match: match,
                manufacturerHex: manufacturer.map { $0.map { String(format: "%02x", $0) }.joined() } ?? "",
                advertisedServices: services, lastSeen: Date())
            if let index = devices.firstIndex(where: { $0.id == entry.id }) { devices[index] = entry } else {
                devices.append(entry)
                log.log("ble", "found \(entry.name) rssi \(entry.rssi) match \(match) services \(services)")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            connectedName = peripheral.name
            state = .discovering
            log.log("ble", "link up, discovering services")
            peripheral.discoverServices([Self.serviceUUID, Self.batteryServiceUUID, Self.auxServiceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            state = .failed(error?.localizedDescription ?? "unknown error")
            log.error("ble", "connection failed: \(error?.localizedDescription ?? "unknown")")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            let reason = error?.localizedDescription
            log.warn("ble", "disconnected\(reason.map { ": \($0)" } ?? "")")
            resetLink()
            deliver(.connectionLost(reason: reason))
            if manualDisconnect {
                state = .idle
                return
            }
            disconnectCount += 1
            if settings.autoReconnect {
                // A pending connection: iOS completes it when the glasses are back, even in the background.
                state = .connecting
                central.connect(peripheral, options: nil)
            } else {
                state = .failed(reason ?? "disconnected")
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            if let error { state = .failed(error.localizedDescription); return }
            for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard error == nil else { log.error("ble", "characteristic discovery failed: \(error!.localizedDescription)"); return }
            if service.uuid == Self.serviceUUID {
                for characteristic in service.characteristics ?? [] {
                    switch characteristic.uuid {
                    case Self.writeUUID: commandWrite = characteristic
                    case Self.notifyUUID: commandNotify = characteristic
                    case Self.fileUUID: fileNotify = characteristic
                    default: break
                    }
                }
                if commandWrite != nil, commandNotify != nil, fileNotify != nil { enableNotifications(on: peripheral) }
            }
        }
    }

    /// Enables the notifications in the documented order — command channel, then file channel, then the standard
    /// battery level — with a short pause between them, then runs the handshake.
    private func enableNotifications(on peripheral: CBPeripheral) {
        guard let commandNotify, let fileNotify else { return }
        Task { [weak self] in
            guard let self else { return }
            peripheral.setNotifyValue(true, for: commandNotify)
            try? await Task.sleep(nanoseconds: 300_000_000)
            peripheral.setNotifyValue(true, for: fileNotify)
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let battery = (peripheral.services ?? []).first(where: { $0.uuid == Self.batteryServiceUUID })?
                .characteristics?.first(where: { $0.uuid == Self.batteryLevelUUID }) {
                peripheral.setNotifyValue(true, for: battery)
                peripheral.readValue(for: battery)
            }
            self.captureGATT(peripheral)
            self.state = .ready
            self.log.log("ble", "ready: notifications enabled on AA14 and AA15")
            await self.runHandshake()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            log.log("ble", "notifications \(characteristic.isNotifying ? "on" : "off") for \(characteristic.uuid.uuidString)\(error.map { " (\($0.localizedDescription))" } ?? "")")
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let value = characteristic.value else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            let bytes = [UInt8](value)
            switch characteristic.uuid {
            case Self.notifyUUID:
                guard let frame = FrameCodec.parseCommand(bytes) else { return }
                for waiter in waiters where waiter.expect == frame.command {
                    finish(waiter, with: (frame.payload, uptime - waiter.startedAt))
                    break                                              // one answer satisfies one request
                }
                deliver(.command(frame, uptime: uptime))
            case Self.fileUUID:
                if let frame = FrameCodec.parseFile(bytes) { deliver(.file(frame, uptime: uptime)) }
            case Self.batteryLevelUUID:
                if let level = bytes.first { deliver(.standardBattery(Int(level))) }
            default:
                break
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            let finished = currentWrite
            currentWrite = nil
            finished?.continuation.resume(returning: error == nil)
            if let error { log.warn("ble", "write failed: \(error.localizedDescription)") }
            // Keep the documented 50 ms spacing between writes before starting the next one.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                self?.pumpWrites()
            }
        }
    }
}
