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
    /// CoreBluetooth normalises a 16-bit UUID, so this both matches the long form a peripheral advertises
    /// and prints as the short "FFF0" the datasheets use.
    static func short(_ s: String) -> CBUUID { CBUUID(string: s) }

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

    /// Why a device cannot be used as an ELM327, judged from its advertised name; nil when nothing rules it
    /// out. An OBDeleven dongle uses the HM-10 layout (FFE0 / FFE1) but speaks its own protocol, not the
    /// ELM327 AT commands: taken for an HM-10 it would fail at `ATZ` with no useful message (AUD-33).
    static func notAnELM327(name: String) -> String? {
        let upper = name.uppercased().replacingOccurrences(of: " ", with: "")
        if upper.contains("OBDELEVEN") || upper.hasPrefix("OBD11") {
            return "this is an OBDeleven dongle: it speaks its own protocol, not ELM327 AT commands, so this app "
                + "cannot use it. An ELM327-compatible adapter (Vgate, vLinker, OBDLink, Veepeak…) is needed."
        }
        return nil
    }

    /// Generic GATT services that are never the serial port.
    static let ignored: Set<CBUUID> = [
        short("1800"), short("1801"), short("180A"), short("180F"), short("1805"),
    ]
}

/// What a scan can and cannot know.
///
/// A BLE advertisement carries a name, sometimes a list of service UUIDs, and a signal strength. It does not
/// carry "I am an OBD adapter". The only certain test is to connect and read the GATT services, which is far
/// too intrusive to do to every device in range. So this is a heuristic over the two things an advertisement
/// does give us, and every match records *why* it matched, so a wrong guess can be seen rather than trusted.
enum OBDSignature {
    /// Substrings that appear in the advertised names of OBD adapters. Matched case-insensitively.
    static let names = [
        "OBD", "ELM327", "ELM", "VLINK", "V-LINK", "VEEPEAK", "VGATE", "ICAR", "OBDLINK",
        "KONNWEI", "LELINK", "VIECAR", "CARISTA", "KIWI", "BAFX", "STN", "SCANTOOL", "LINK327",
    ]

    /// Why this device looks like an OBD adapter, or nil if nothing matched.
    static func evidence(name: String, services: [CBUUID]) -> String? {
        if let hit = services.first(where: { KnownGATT.serviceFilter.contains($0) }) {
            return "serial service \(hit.uuidString)"
        }
        let upper = name.uppercased()
        if let hit = names.first(where: { upper.contains($0) }) {
            return "name contains \(hit)"
        }
        return nil
    }
}

/// Deciding which silent devices to look inside.
///
/// Some cheap dual-mode adapters (an "OBDII" clone that the desktop reaches over Bluetooth Classic, for one)
/// also offer the ELM327 over BLE, but advertise neither a name nor a service there: in the list they are
/// just "Unnamed device". Other apps find them by connecting and reading the GATT services, so the scanner
/// does the same — but only for devices nothing else explains, that accept a connection and are close
/// enough to be the one in the car, a few at a time, and never the same one twice.
enum ProbePolicy {
    /// About an arm's length to a dashboard; a parked car next door is usually weaker.
    static let minRSSI = -80
    /// Probes per scan. Each costs a connection of up to `timeout` seconds.
    static let maxPerScan = 8
    static let timeout: TimeInterval = 4

    static func shouldProbe(evidence: String?, connectable: Bool?, rssi: Int, alreadyTried: Bool,
                            triedThisScan: Int) -> Bool {
        guard evidence == nil, !alreadyTried, triedThisScan < maxPerScan else { return false }
        // An advertisement without the flag says nothing either way; only an explicit "no" rules it out.
        if connectable == false { return false }
        // 127 is CoreBluetooth's "not available".
        return rssi >= minRSSI && rssi != 127
    }

    /// The evidence a probe found, or nil when none of the device's services is a known serial port.
    static func evidence(services: [CBUUID]) -> String? {
        // Named by the table's entry, so the long and short forms of one UUID read the same.
        for service in services {
            if let known = KnownGATT.serviceFilter.first(where: { $0 == service }) {
                return "serial service \(known.uuidString) (probed)"
            }
        }
        return nil
    }
}

struct BLEDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
    /// Why this looks like an OBD adapter. Nil means nothing in the advertisement said so — which is not
    /// proof that it is not one.
    var evidence: String?

    /// Whether the scanner is connecting to it right now to read its services.
    var probing = false

    var isOBD: Bool { evidence != nil }

    /// Four bars from the signal strength. Useful in a car park where several adapters answer.
    var bars: Int {
        switch rssi {
        case ..<(-90): return 1
        case ..<(-75): return 2
        case ..<(-60): return 3
        default: return 4
        }
    }
}

// MARK: - Scanner

/// Lists nearby BLE peripherals so the user can pick the adapter. A separate manager from the stream's, so
/// scanning and connecting never fight over one delegate.
@MainActor
final class BLEScanner: NSObject, ObservableObject {
    /// Everything seen in this scan, adapters first, strongest first.
    @Published private(set) var devices: [BLEDevice] = []
    @Published var showAll = false
    @Published var scanning = false
    @Published var state: CBManagerState = .unknown

    private var manager: CBCentralManager?
    private var seen: [UUID: BLEDevice] = [:]
    /// CoreBluetooth only lets us connect to a peripheral object it handed us, so keep them.
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var lastPublish = Date.distantPast
    /// Devices waiting to be probed, nearest first when picked.
    private var probeQueue: [UUID] = []
    private var probing: CBPeripheral?
    private var probeTimer: Timer?
    private var probesThisScan = 0
    /// Probed in this run of the app, found or not: a probe is never repeated for the same device.
    private var probed: Set<UUID> = []
    /// Devices an earlier probe found to be adapters, so the next scan lists them at once.
    private var knownAdapters: [String: String] =
        UserDefaults.standard.dictionary(forKey: "probedAdapters") as? [String: String] ?? [:]
    /// Duplicate advertisements arrive many times a second; republishing each one would thrash the list.
    private let publishEvery: TimeInterval = 0.5

    /// What the list shows: adapters only, unless the user asked for everything.
    var visible: [BLEDevice] { showAll ? devices : devices.filter(\.isOBD) }

    /// How many devices the filter is keeping off the screen.
    var hiddenCount: Int { devices.count - devices.filter(\.isOBD).count }

    var stateMessage: String? {
        switch state {
        case .poweredOn: return nil
        case .poweredOff: return String(localized: "BT_OFF")
        case .unauthorized: return String(localized: "BT_DENIED")
        case .unsupported: return String(localized: "BT_UNSUPPORTED")
        default: return String(localized: "BT_WAITING")
        }
    }

    /// The adapter used last, offered first so the usual case is one tap.
    private(set) var lastUsed: (id: UUID, name: String)? = {
        let d = UserDefaults.standard
        guard let s = d.string(forKey: "lastAdapterID"), let id = UUID(uuidString: s) else { return nil }
        return (id, d.string(forKey: "lastAdapterName") ?? "Last adapter")
    }()

    func remember(_ device: BLEDevice) {
        UserDefaults.standard.set(device.id.uuidString, forKey: "lastAdapterID")
        UserDefaults.standard.set(device.name, forKey: "lastAdapterName")
        lastUsed = (device.id, device.name)
    }

    func start() {
        if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) }
        seen.removeAll()
        devices = []
        cancelProbe()
        probeQueue.removeAll()
        probesThisScan = 0
        guard manager?.state == .poweredOn else { return }
        scanning = true
        // No service filter: most OBD adapters advertise only a name, so filtering here would hide them.
        // Duplicates are allowed so the signal strength keeps updating while the user walks to the car.
        manager?.scanForPeripherals(
            withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func stop() {
        manager?.stopScan()
        scanning = false
        cancelProbe()
        probeQueue.removeAll()
        publish(force: true)
    }

    // MARK: Probing

    private func probeNext() {
        guard probing == nil, scanning, let manager, manager.state == .poweredOn else { return }
        // Nearest first: the adapter in the car is the likeliest of the silent devices.
        probeQueue.sort { (seen[$0]?.rssi ?? -127) > (seen[$1]?.rssi ?? -127) }
        while let id = probeQueue.first {
            probeQueue.removeFirst()
            guard let p = peripherals[id], seen[id]?.isOBD == false else { continue }
            probing = p
            probed.insert(id)
            probesThisScan += 1
            seen[id]?.probing = true
            publish(force: true)
            p.delegate = self
            manager.connect(p, options: nil)
            probeTimer = Timer.scheduledTimer(withTimeInterval: ProbePolicy.timeout, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.finishProbe(id, evidence: nil) }
            }
            return
        }
    }

    private func finishProbe(_ id: UUID, evidence: String?) {
        guard let p = probing, p.identifier == id else { return }
        probeTimer?.invalidate()
        probeTimer = nil
        manager?.cancelPeripheralConnection(p)
        probing = nil
        if var d = seen[id] {
            d.probing = false
            if let evidence {
                d.evidence = evidence
                knownAdapters[id.uuidString] = evidence
                UserDefaults.standard.set(knownAdapters, forKey: "probedAdapters")
            }
            seen[id] = d
        }
        publish(force: true)
        probeNext()
    }

    private func cancelProbe() {
        guard let p = probing else { return }
        probeTimer?.invalidate()
        probeTimer = nil
        manager?.cancelPeripheralConnection(p)
        probing = nil
        seen[p.identifier]?.probing = false
    }

    private func publish(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastPublish) >= publishEvery else { return }
        lastPublish = Date()
        devices = seen.values.sorted {
            if $0.isOBD != $1.isOBD { return $0.isOBD }   // adapters first
            return $0.rssi > $1.rssi                       // then closest
        }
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
        let id = peripheral.identifier
        let advertised = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
            + ((advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID]) ?? [])
        let previous = seen[id]
        // The name often comes only in the scan response; a later packet without it must not erase it.
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
            ?? previous.flatMap { $0.name == "Unnamed device" ? nil : $0.name }
            ?? "Unnamed device"
        let evidence = OBDSignature.evidence(name: name, services: advertised)
            ?? previous?.evidence
            ?? knownAdapters[id.uuidString]
        var device = BLEDevice(id: id, name: name, rssi: RSSI.intValue, evidence: evidence)
        device.probing = previous?.probing ?? false
        seen[id] = device
        peripherals[id] = peripheral

        if ProbePolicy.shouldProbe(
            evidence: evidence,
            connectable: advertisementData[CBAdvertisementDataIsConnectable] as? Bool,
            rssi: RSSI.intValue,
            alreadyTried: probed.contains(id) || probeQueue.contains(id),
            triedThisScan: probesThisScan + probeQueue.count)
        {
            probeQueue.append(id)
            probeNext()
        }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == probing?.identifier else { return }
        // Only the known serial services: cheaper than reading everything, and all a probe needs to know.
        peripheral.discoverServices(KnownGATT.serviceFilter)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finishProbe(peripheral.identifier, evidence: nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        finishProbe(peripheral.identifier, evidence: nil)
    }
}

extension BLEScanner: CBPeripheralDelegate {
    // The scanner's manager runs on the main queue, like the central-manager callbacks above.
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = (peripheral.services ?? []).map(\.uuid)
        finishProbe(peripheral.identifier, evidence: ProbePolicy.evidence(services: services))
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

    /// The step in progress that a delegate callback finishes (`PhaseGate`).
    private let gate = PhaseGate()

    // A link that drops while the app is in the background. iOS suspends the app right after it has told
    // it of the loss, and a suspended app runs no timer and no retry: on 2027-01-01 a drive was missing
    // half an hour because the reconnect only began when the person opened the app again. What iOS does do
    // for a suspended app is keep a connection request open, without a time limit, and wake the app when
    // the adapter answers it. So that request is made inside the disconnect callback, before anything else.
    // The flags below are touched on `queue` only.

    /// The serial channel is open: a disconnect now is a loss, not a failed attempt to connect.
    private var isUp = false
    /// The link was lost and iOS has been asked to connect again; the next `open` takes that over.
    private var rearmed = false
    /// `release` was called: this stream never connects again.
    private var released = false
    private var lost: Date?

    var lostAt: Date? { queue.sync { lost } }

    init(deviceID: UUID, label: String) {
        self.targetID = deviceID
        self.label = label
        super.init()
    }

    var streamDescription: String { "Bluetooth LE \(label)" }
    /// With `UIBackgroundModes: bluetooth-central` iOS delivers this peripheral's notifications to the app
    /// while the screen is locked.
    var runsInBackground: Bool { true }

    var details: [String: String] {
        var d = ["ble_device": label, "ble_id": targetID.uuidString, "gatt_layout": chosenLayout]
        if let n = notifyChar { d["notify_characteristic"] = n.uuid.uuidString }
        if let w = writeChar { d["write_characteristic"] = w.uuid.uuidString }
        return d
    }

    // MARK: Phase handshaking

    private func waitFor(_ phase: String, timeout: TimeInterval, _ start: @escaping () -> Void) async throws {
        try await gate.wait(phase, timeout: timeout, start)
    }

    private func finish(_ phase: String, _ result: Result<Void, Error>) {
        gate.finish(phase, result)
    }

    // MARK: ByteStream

    func open() async throws { try await open(patience: 0) }

    func open(patience: TimeInterval) async throws {
        buffer.reset()
        if let reason = KnownGATT.notAnELM327(name: label) { throw TransportError.failed(reason) }
        let waiting = queue.sync { () -> Bool in
            isUp = false
            notifyChar = nil
            writeChar = nil
            if rearmed, manager?.state == .poweredOn, peripheral != nil { return true }
            if rearmed { tearDown() }  // Bluetooth was switched off meanwhile: the request is gone with it
            return false
        }
        if !waiting {
            try await waitFor("Bluetooth power-on", timeout: 10) {
                self.manager = CBCentralManager(delegate: self, queue: self.queue)
            }
        }

        guard let manager else { throw TransportError.failed("Bluetooth is unavailable") }
        if waiting {
            // The peripheral iOS is already connecting to (or has connected to).
        } else if let p = manager.retrievePeripherals(withIdentifiers: [targetID]).first {
            peripheral = p
        } else {
            // The system has forgotten the peripheral; find it again by scanning.
            try await waitFor("Finding the adapter", timeout: 15) {
                manager.scanForPeripherals(withServices: nil, options: nil)
            }
            manager.stopScan()
        }
        guard let peripheral else { throw TransportError.failed("the adapter was not found nearby") }
        if let name = peripheral.name, let reason = KnownGATT.notAnELM327(name: name) { throw TransportError.failed(reason) }
        peripheral.delegate = self

        try await waitFor(Self.connecting, timeout: max(15, patience)) {
            self.queue.async {
                self.rearmed = false
                if self.released {
                    self.finish(Self.connecting, .failure(TransportError.failed("the link was closed")))
                } else if peripheral.state == .connected {
                    self.finish(Self.connecting, .success(()))
                } else {
                    manager.connect(peripheral, options: nil)
                }
            }
        }
        try await waitFor("Reading the adapter's services", timeout: 15) { peripheral.discoverServices(nil) }
        try chooseCharacteristics()

        guard let notifyChar else { throw TransportError.failed("no notify characteristic") }
        try await waitFor("Opening the serial channel", timeout: 10) {
            peripheral.setNotifyValue(true, for: notifyChar)
        }
        queue.sync {
            // Lost again between the callback and here: `didDisconnectPeripheral` saw a link not up yet.
            isUp = peripheral.state == .connected
            lost = nil
        }
    }

    private static let connecting = "Connecting"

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

    /// Hangs up. After a loss there is nothing to hang up, and the connection request made in the
    /// disconnect callback stays open for the next `open`; `release` is what ends that.
    func close() async {
        queue.sync {
            if rearmed { buffer.fail("the link was closed") } else { tearDown() }
        }
    }

    func release() async {
        queue.sync {
            released = true
            tearDown()
        }
    }

    func stopWaiting() {
        queue.sync {
            finish(Self.connecting, .failure(TransportError.failed("the wait for the adapter was cut short")))
        }
    }

    /// On `queue`.
    private func tearDown() {
        isUp = false
        rearmed = false
        if let manager, let peripheral {
            if let notifyChar, peripheral.state == .connected { peripheral.setNotifyValue(false, for: notifyChar) }
            manager.cancelPeripheralConnection(peripheral)
        }
        manager?.stopScan()
        buffer.fail("the link was closed")
        peripheral = nil
        manager = nil
        // A step that waits for the adapter (for hours, in the background) ends with the link.
        if let phase = gate.current { finish(phase, .failure(TransportError.failed("the link was closed"))) }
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
            if type == .withResponse {
                // Each chunk waits for the adapter's acknowledgement, so a failed write is an error here
                // instead of a reply that never comes, and chunks cannot overtake each other (AUD-32).
                try await waitFor("Writing to the adapter", timeout: 5) {
                    peripheral.writeValue(Data(chunk), for: writeChar, type: type)
                }
            } else {
                peripheral.writeValue(Data(chunk), for: writeChar, type: type)
            }
            i += limit
        }
    }

    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8] {
        try await buffer.readUntil(terminator, timeout: timeout)
    }

    func buffered() -> [UInt8] { buffer.peek() }

    /// Whether a notification comes from the chosen serial characteristic (same UUID in the same service).
    static func isSerial(_ uuid: CBUUID, service: CBUUID?, chosen: (uuid: CBUUID, service: CBUUID?)?) -> Bool {
        guard let chosen else { return false }
        return uuid == chosen.uuid && service == chosen.service
    }

    func discardBuffered() -> [UInt8] { buffer.drain() }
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
                "AutoMulti is not allowed to use Bluetooth; enable it in Settings › AutoMulti")))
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
        // A link this stream has already hung up on.
        guard central === manager else { return }
        let why = error?.localizedDescription ?? "the adapter closed the link"
        if isUp || rearmed {
            // Before anything else: once this callback returns iOS may suspend the app (see `isUp`).
            if isUp { lost = Date() }
            isUp = false
            rearmed = true
            central.connect(peripheral, options: nil)
        }
        buffer.fail("Bluetooth disconnected: \(why)")
        // Whichever phase was waiting, it will never complete now.
        if let phase = gate.current { finish(phase, .failure(TransportError.failed("Bluetooth disconnected: \(why)"))) }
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
        // Only the serial channel's notifications are the adapter's output; any other characteristic
        // that notifies (battery, a vendor status) is not part of the reply stream (AUD-32).
        guard error == nil, let value = characteristic.value,
              BLEStream.isSerial(characteristic.uuid, service: characteristic.service?.uuid,
                                 chosen: notifyChar.map { ($0.uuid, $0.service?.uuid) })
        else { return }
        buffer.append([UInt8](value))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            finish("Writing to the adapter", .failure(TransportError.failed(
                "the adapter did not accept a write: \(error.localizedDescription)")))
        } else {
            finish("Writing to the adapter", .success(()))
        }
    }
}
