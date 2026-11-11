/// Bluetooth Low Energy transport for ELM327-compatible BLE adapters, on CoreBluetooth directly.
///
/// BLE OBD adapters expose the ELM327 text interface as a GATT "serial" service: one characteristic we write
/// commands to, one that notifies replies. Vendors use different UUIDs, so we try known pairs first and fall
/// back to the first non-standard service that has both a notify and a write characteristic. Which
/// characteristics were chosen is reported in `details`, so a failing adapter can be diagnosed from the log.
///
/// The UUID table is kept identical to the desktop engine's — if an adapter works on the laptop it must work
/// here, and a newly discovered layout belongs in both.
///
/// iOS note: Bluetooth Classic (SPP) adapters cannot be used from a normal app at all; Apple requires MFi
/// certification for that. On iOS this BLE path and the Wi-Fi TCP path are the only options.
import CoreBluetooth
import Foundation

/// (service, notify characteristic, write characteristic) seen on common BLE OBD adapters.
enum KnownGATT {
    static func short(_ s: String) -> CBUUID { CBUUID(string: "0000\(s)-0000-1000-8000-00805F9B34FB") }

    static let layouts: [(service: CBUUID, notify: CBUUID, write: CBUUID)] = [
        (short("FFF0"), short("FFF1"), short("FFF2")),      // many ELM327 clones, Veepeak, Konnwei
        (short("FFE0"), short("FFE1"), short("FFE1")),      // HM-10 style, one read/write characteristic
        (short("18F0"), short("2AF0"), short("2AF1")),      // Vgate iCar / vLinker family
        (CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
         CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
         CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F")),  // vLinker / "IOS-Vlink", incl. iCar Pro 2S
    ]

    /// Services worth advertising-filtering on during a scan. Many adapters advertise none of them, so the
    /// scanner also lists unfiltered results.
    static var serviceFilter: [CBUUID] { layouts.map(\.service) }

    /// Generic GATT services that are never the serial port.
    static let ignored: Set<CBUUID> = [
        short("1800"), short("1801"), short("180A"), short("180F"), short("1805"),
    ]
}

struct BLEDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
    /// True when the advertisement carried one of the known serial service UUIDs.
    let knownService: Bool
}

// MARK: - Scanner

/// Lists nearby BLE peripherals so the user can pick the adapter. A separate manager from the stream's, so
/// scanning and connecting never fight over one delegate.
@MainActor
final class BLEScanner: NSObject, ObservableObject {
    @Published var devices: [BLEDevice] = []
    @Published var scanning = false
    @Published var state: CBManagerState = .unknown

    private var manager: CBCentralManager?
    private var seen: [UUID: BLEDevice] = [:]

    var stateMessage: String? {
        switch state {
        case .poweredOn: return nil
        case .poweredOff: return "Bluetooth is off. Turn it on in Settings."
        case .unauthorized: return "OpenCar is not allowed to use Bluetooth. Enable it in Settings › OpenCar."
        case .unsupported: return "This device has no Bluetooth LE."
        default: return "Waiting for Bluetooth…"
        }
    }

    func start() {
        if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) }
        seen.removeAll()
        devices = []
        guard manager?.state == .poweredOn else { return }
        scanning = true
        // No service filter: most OBD adapters advertise only their name.
        manager?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stop() {
        manager?.stopScan()
        scanning = false
    }
}

extension BLEScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        state = central.state
        if central.state == .poweredOn, scanning { start() }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let advertised = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let known = advertised.contains { KnownGATT.serviceFilter.contains($0) }
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "Unnamed device"
        seen[peripheral.identifier] = BLEDevice(
            id: peripheral.identifier, name: name, rssi: RSSI.intValue, knownService: known)
        // Named devices first, then by signal strength: the adapter in the car is the loudest named one.
        devices = seen.values.sorted {
            if $0.knownService != $1.knownService { return $0.knownService }
            return $0.rssi > $1.rssi
        }
    }
}

// MARK: - Stream

final class BLEStream: NSObject, ByteStream {
    private let targetID: UUID
    private let label: String
    private let buffer = ReadBuffer()
    private let queue = DispatchQueue(label: "com.tahacaliskan.automulti.ble")

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    private var chosenLayout = "unknown"
    private var pendingServices = 0

    private let lock = NSLock()
    private var pending: CheckedContinuation<Void, Error>?
    private var pendingPhase: String?
    private var watchdog: Task<Void, Never>?

    init(deviceID: UUID, label: String) {
        self.targetID = deviceID
        self.label = label
        super.init()
    }

    var streamDescription: String { "Bluetooth LE \(label)" }

    var details: [String: String] {
        var d = ["ble_device": label, "ble_id": targetID.uuidString, "gatt_layout": chosenLayout]
        if let n = notifyChar { d["notify_characteristic"] = n.uuid.uuidString }
        if let w = writeChar { d["write_characteristic"] = w.uuid.uuidString }
        return d
    }

    // MARK: Phase handshaking

    private func waitFor(_ phase: String, timeout: TimeInterval, _ start: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            pending = cont
            pendingPhase = phase
            watchdog?.cancel()
            watchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finish(phase, .failure(TransportError.timeout(
                    "\(phase) did not finish within \(String(format: "%.0f", timeout)) s")))
            }
            lock.unlock()
            start()
        }
    }

    private func finish(_ phase: String, _ result: Result<Void, Error>) {
        lock.lock()
        guard pendingPhase == phase, let cont = pending else { lock.unlock(); return }
        pending = nil
        pendingPhase = nil
        watchdog?.cancel()
        watchdog = nil
        lock.unlock()
        cont.resume(with: result)
    }

    // MARK: ByteStream

    func open() async throws {
        buffer.reset()
        try await waitFor("Bluetooth power-on", timeout: 10) {
            self.manager = CBCentralManager(delegate: self, queue: self.queue)
        }

        guard let manager else { throw TransportError.failed("Bluetooth is unavailable") }
        let known = manager.retrievePeripherals(withIdentifiers: [targetID])
        if let p = known.first {
            peripheral = p
        } else {
            // The system has forgotten the peripheral; find it again by scanning.
            try await waitFor("Finding the adapter", timeout: 15) {
                manager.scanForPeripherals(withServices: nil, options: nil)
            }
            manager.stopScan()
        }
        guard let peripheral else { throw TransportError.failed("the adapter was not found nearby") }
        peripheral.delegate = self

        try await waitFor("Connecting", timeout: 15) { manager.connect(peripheral, options: nil) }
        try await waitFor("Reading the adapter's services", timeout: 15) { peripheral.discoverServices(nil) }
        try chooseCharacteristics()

        guard let notifyChar else { throw TransportError.failed("no notify characteristic") }
        try await waitFor("Opening the serial channel", timeout: 10) {
            peripheral.setNotifyValue(true, for: notifyChar)
        }
    }

    /// Picks the write/notify pair: a known vendor layout first, then any custom service that has both.
    private func chooseCharacteristics() throws {
        guard let services = peripheral?.services, !services.isEmpty else {
            throw TransportError.failed("the adapter exposes no GATT services")
        }
        for layout in KnownGATT.layouts {
            guard let svc = services.first(where: { $0.uuid == layout.service }),
                  let chars = svc.characteristics,
                  let n = chars.first(where: { $0.uuid == layout.notify && isNotify($0) }),
                  let w = chars.first(where: { $0.uuid == layout.write && isWrite($0) })
            else { continue }
            notifyChar = n
            writeChar = w
            chosenLayout = "known \(layout.service.uuidString)"
            return
        }
        for svc in services where !KnownGATT.ignored.contains(svc.uuid) {
            guard let chars = svc.characteristics,
                  let n = chars.first(where: isNotify),
                  let w = chars.first(where: isWrite)
            else { continue }
            notifyChar = n
            writeChar = w
            chosenLayout = "fallback \(svc.uuid.uuidString)"
            return
        }
        let listed = services.map { $0.uuid.uuidString }.joined(separator: ", ")
        throw TransportError.failed(
            "no serial service on this adapter (services: \(listed)). It may be a Bluetooth Classic adapter, "
                + "which iOS cannot use without Apple's MFi certification.")
    }

    private func isNotify(_ c: CBCharacteristic) -> Bool {
        c.properties.contains(.notify) || c.properties.contains(.indicate)
    }

    private func isWrite(_ c: CBCharacteristic) -> Bool {
        c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse)
    }

    func close() async {
        if let manager, let peripheral {
            if let notifyChar, peripheral.state == .connected { peripheral.setNotifyValue(false, for: notifyChar) }
            manager.cancelPeripheralConnection(peripheral)
        }
        manager?.stopScan()
        buffer.fail("the link was closed")
        peripheral = nil
        manager = nil
    }

    func write(_ data: [UInt8]) async throws {
        guard let peripheral, let writeChar, peripheral.state == .connected else {
            throw TransportError.notOpen("the Bluetooth link is not open")
        }
        let type: CBCharacteristicWriteType =
            writeChar.properties.contains(.write) ? .withResponse : .withoutResponse
        let limit = max(20, peripheral.maximumWriteValueLength(for: type))
        var i = 0
        while i < data.count {
            let chunk = Array(data[i..<min(i + limit, data.count)])
            if type == .withoutResponse {
                // Respect the radio's flow control instead of dropping bytes on the floor.
                var waited = 0
                while !peripheral.canSendWriteWithoutResponse && waited < 100 {
                    try await Task.sleep(nanoseconds: 5_000_000)
                    waited += 1
                }
            }
            peripheral.writeValue(Data(chunk), for: writeChar, type: type)
            i += limit
        }
    }

    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8] {
        try await buffer.readUntil(terminator, timeout: timeout)
    }
}

// MARK: - CoreBluetooth delegates

extension BLEStream: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            finish("Bluetooth power-on", .success(()))
        case .poweredOff:
            finish("Bluetooth power-on", .failure(TransportError.failed("Bluetooth is off")))
        case .unauthorized:
            finish("Bluetooth power-on", .failure(TransportError.failed(
                "OpenCar is not allowed to use Bluetooth; enable it in Settings › OpenCar")))
        case .unsupported:
            finish("Bluetooth power-on", .failure(TransportError.failed("this device has no Bluetooth LE")))
        default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        guard peripheral.identifier == targetID else { return }
        self.peripheral = peripheral
        central.stopScan()
        finish("Finding the adapter", .success(()))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        finish("Connecting", .success(()))
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        finish("Connecting", .failure(TransportError.failed(
            "could not connect to the adapter: \(error?.localizedDescription ?? "unknown reason")")))
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        let why = error?.localizedDescription ?? "the adapter closed the link"
        buffer.fail("Bluetooth disconnected: \(why)")
        // Whichever phase was waiting, it will never complete now.
        lock.lock()
        let phase = pendingPhase
        lock.unlock()
        if let phase { finish(phase, .failure(TransportError.failed("Bluetooth disconnected: \(why)"))) }
    }
}

extension BLEStream: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            finish("Reading the adapter's services", .failure(TransportError.failed(
                "could not read the adapter's services: \(error.localizedDescription)")))
            return
        }
        let services = peripheral.services ?? []
        pendingServices = services.count
        if services.isEmpty {
            finish("Reading the adapter's services", .success(()))
            return
        }
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        pendingServices -= 1
        if pendingServices <= 0 { finish("Reading the adapter's services", .success(())) }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        if let error {
            finish("Opening the serial channel", .failure(TransportError.failed(
                "the adapter refused to open its serial channel: \(error.localizedDescription)")))
        } else {
            finish("Opening the serial channel", .success(()))
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard error == nil, let value = characteristic.value else { return }
        buffer.append([UInt8](value))
    }
}
