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
