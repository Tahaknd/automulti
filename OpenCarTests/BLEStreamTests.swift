import CoreBluetooth
import XCTest
@testable import OpenCar

/// The parts of the Bluetooth LE transport that do not need a radio: which devices are refused before
/// connecting, and which notifications count as the adapter's output.
final class BLEStreamTests: XCTestCase {
    /// An OBDeleven dongle has the HM-10 layout but is not an ELM327: refused by name, with the reason.
    func testAnOBDelevenDongleIsNotTakenForAnELM327() {
        for name in ["OBDeleven", "OBDeleven NextGen", "OBD Eleven", "OBD11 FF12"] {
            XCTAssertNotNil(KnownGATT.notAnELM327(name: name), name)
        }
        for name in ["OBDII", "vLinker MC-IOS", "IOS-Vlink", "OBDLink CX", "Veepeak OBDCheck BLE", "V-LINK", ""] {
            XCTAssertNil(KnownGATT.notAnELM327(name: name), name)
        }
    }

    /// Only the chosen notify characteristic, in its own service, feeds the reply stream.
    func testOnlyTheSerialCharacteristicFeedsTheReplies() {
        let serial = (uuid: CBUUID(string: "FFF1"), service: Optional(CBUUID(string: "FFF0")))
        XCTAssertTrue(BLEStream.isSerial(CBUUID(string: "FFF1"), service: CBUUID(string: "FFF0"), chosen: serial))
        XCTAssertFalse(BLEStream.isSerial(CBUUID(string: "2A19"), service: CBUUID(string: "180F"), chosen: serial), "battery level")
        XCTAssertFalse(BLEStream.isSerial(CBUUID(string: "FFF1"), service: CBUUID(string: "FFE0"), chosen: serial),
                       "same characteristic id in another service")
        XCTAssertFalse(BLEStream.isSerial(CBUUID(string: "FFF1"), service: CBUUID(string: "FFF0"), chosen: nil),
                       "nothing is a reply before the channel is chosen")
    }
}

final class ProbePolicyTests: XCTestCase {
    func testProbesOnlySilentNearbyConnectableDevices() {
        XCTAssertTrue(ProbePolicy.shouldProbe(evidence: nil, connectable: true, rssi: -60, alreadyTried: false,
                                              triedThisScan: 0))
        XCTAssertTrue(ProbePolicy.shouldProbe(evidence: nil, connectable: nil, rssi: -60, alreadyTried: false,
                                              triedThisScan: 0), "a missing flag is not a no")
        XCTAssertFalse(ProbePolicy.shouldProbe(evidence: "name contains OBD", connectable: true, rssi: -60,
                                               alreadyTried: false, triedThisScan: 0), "already explained")
        XCTAssertFalse(ProbePolicy.shouldProbe(evidence: nil, connectable: false, rssi: -60, alreadyTried: false,
                                               triedThisScan: 0))
        XCTAssertFalse(ProbePolicy.shouldProbe(evidence: nil, connectable: true, rssi: -90, alreadyTried: false,
                                               triedThisScan: 0), "too far to be the car's")
        XCTAssertFalse(ProbePolicy.shouldProbe(evidence: nil, connectable: true, rssi: 127, alreadyTried: false,
                                               triedThisScan: 0), "127 means no reading")
        XCTAssertFalse(ProbePolicy.shouldProbe(evidence: nil, connectable: true, rssi: -60, alreadyTried: true,
                                               triedThisScan: 0))
        XCTAssertFalse(ProbePolicy.shouldProbe(evidence: nil, connectable: true, rssi: -60, alreadyTried: false,
                                               triedThisScan: ProbePolicy.maxPerScan))
    }

    func testEvidenceFromProbedServices() {
        XCTAssertEqual(ProbePolicy.evidence(services: [CBUUID(string: "180A"), CBUUID(string: "FFF0")]),
                       "serial service FFF0 (probed)")
        XCTAssertNotNil(ProbePolicy.evidence(services: [CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2")]))
        XCTAssertNil(ProbePolicy.evidence(services: [CBUUID(string: "180A"), CBUUID(string: "180F")]))
        XCTAssertNil(ProbePolicy.evidence(services: []))
    }
}
