import XCTest
@testable import OpenCar

/// The tables that used to be Swift literals and now come from the data package: NRC names, failure-type
/// names, identification DID names, and the fault-code titles that did not exist before.
final class DTCInfoTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    override func setUp() {
        _ = TestData.package   // installs the package for the code under test
    }

    // MARK: - Fault codes

    func testGenericCodeHasItsTitle() {
        let info = DTCInfo.lookup("P0301", package: pack, turkish: false)
        XCTAssertEqual(info.owner, .generic)
        XCTAssertEqual(info.base, "P0301")
        XCTAssertEqual(info.title, pack.dtcTitle("P0301"))
        XCTAssertEqual(info.summary, info.title)
        XCTAssertNil(info.failureType)
    }

    /// A manufacturer-controlled code never borrows a generic title, and is not left bare either.
    func testManufacturerCodeSaysSoAndHasNoTitle() {
        for code in ["P1234", "P3001", "C1234", "B2ABC", "U1000", "U2FFF"] {
            let info = DTCInfo.lookup(code, package: pack, turkish: false)
            XCTAssertEqual(info.owner, .manufacturer, code)
            XCTAssertNil(info.title, code)
            XCTAssertNotNil(info.summary, code)
        }
        XCTAssertEqual(DTCInfo.lookup("C3000", package: pack).owner, .reserved)
    }

    func testThreeByteCodeNamesItsFailureType() {
        let info = DTCInfo.lookup("P0171-1C", package: pack, turkish: false)
        XCTAssertEqual(info.base, "P0171")
        XCTAssertEqual(info.title, pack.dtcTitle("P0171"))
        XCTAssertEqual(info.failureType, "Circuit voltage out of range")
        XCTAssertEqual(DTCInfo.lookup("P0171-1C", package: pack, turkish: true).failureType,
                       pack.failureType(0x1C)?.nameTR)
        // A failure-type byte with no standard name is left unnamed, not invented.
        XCTAssertNil(DTCInfo.lookup("P0171-F7", package: pack).failureType)
    }

    /// Other formats — a BMW hex fault number, a truncated code, free text — get nothing rather than a guess.
    func testCodesThatAreNotJ2012AreLeftAlone() {
        for code in ["0x2A9F11", "2A9F11", "P030", "", "P0301-", "-13", "X0301", "P03G1-13", "Pé301"] {
            let info = DTCInfo.lookup(code, package: pack)
            if code == "P0301-" {
                XCTAssertEqual(info.owner, .generic)   // the code is fine; the empty suffix names nothing
            } else {
                XCTAssertEqual(info.owner, .unknown, code)
                XCTAssertNil(info.title, code)
                XCTAssertNil(info.summary, code)
            }
            XCTAssertNil(info.failureType, code)
        }
        XCTAssertNil(FailureType.name(forCode: "2A9F11"))
        XCTAssertNil(FailureType.name(forCode: "12-34-56"))
        XCTAssertNil(FailureType.name(forCode: "0x12-13"))
    }

    func testWithoutThePackageNothingIsClaimed() {
        let info = DTCInfo.lookup("P0301-13", package: DataPackage(root: nil), turkish: false)
        XCTAssertEqual(info.owner, .unknown)
        XCTAssertNil(info.title)
    }

    // MARK: - Tables that replaced literals

    /// The package's failure-type names are the list this app carried, word for word, plus Turkish.
    func testFailureTypeNamesMatchTheCompiledInList() {
        XCTAssertEqual(pack.failureTypes.count, FailureType.names.count)
        for (byte, name) in FailureType.names {
            XCTAssertEqual(pack.failureType(byte)?.name, name, String(format: "%02X", byte))
            XCTAssertNotNil(pack.failureType(byte)?.nameTR, String(format: "%02X", byte))
        }
        XCTAssertEqual(FailureType.name(0x13, turkish: false), "Circuit open")
        XCTAssertEqual(FailureType.name(0x13, turkish: true), pack.failureType(0x13)?.nameTR)
        XCTAssertNil(FailureType.name(0xF7))
    }

    /// Same DIDs, same keys, same names as before: only the source of the names moved.
    func testIdentificationDIDsMatchTheCompiledInList() {
        XCTAssertEqual(UDSIdent.dids.count, 31)
        XCTAssertEqual(UDSIdent.dids.map(\.0), UDSIdent.builtin.map(\.0))
        for (did, info) in UDSIdent.builtin {
            let entry = pack.did(did)
            let tag = String(format: "%04X", did)
            XCTAssertEqual(entry?.key, info.key, tag)
            XCTAssertEqual(entry?.name, info.label, tag)
            XCTAssertEqual(entry?.nameTR, info.labelTR, tag)
            XCTAssertEqual(entry?.format == "bcd_date", UDSIdent.dateDIDs.contains(did), tag)
            XCTAssertEqual(entry?.format == "hex", UDSIdent.binaryDIDs.contains(did), tag)
        }
        XCTAssertEqual(UDSIdent.info(0xF190)?.label, "VIN")
    }

    func testNRCNamesComeFromThePackage() {
        // `nrcText` picks the app's language; the package carries both, so the test picks the same way.
        func packName(_ id: UInt8) -> String? {
            pack.nrc(id).map { AppLanguage.pick($0.name, $0.nameTR) }
        }
        XCTAssertEqual(OBD.nrcText(0x22), packName(0x22))
        XCTAssertEqual(OBD.nrcText(0x7E), packName(0x7E))   // one of the 64 the app did not know
        XCTAssertEqual(OBD.nrcText(0x02), "see ISO 14229 NRC table")   // a reserved value has no name
        XCTAssertEqual(OBD.nrcLabel(0x33), "NRC 33 (\(packName(0x33) ?? ""))")
        XCTAssertEqual(OBD.nrcLabel(0x02), "NRC 02")
        let message = ObdError.negative(service: 0x22, nrc: 0x31).errorDescription ?? ""
        XCTAssertTrue(message.contains("NRC 0x31") && message.contains(packName(0x31) ?? "?"), message)
    }

    func testStatusBitNamesMatchTheDecoder() {
        // DTCStatus.setBits spells the ISO names; the package lists the same eight, bit for bit.
        XCTAssertEqual(DTCStatus(raw: 0xFF).setBits, pack.statusBits.sorted { $0.bit < $1.bit }.map(\.key))
    }
}
