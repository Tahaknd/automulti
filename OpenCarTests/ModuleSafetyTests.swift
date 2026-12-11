import XCTest
@testable import OpenCar

/// Which modules ask for the safety acknowledgement before a write (AUD-52): by function and make, not
/// by a VW request id alone.
final class ModuleSafetyTests: XCTestCase {
    private func module(_ req: String, _ resp: String, name: String = "Address", system: String? = nil,
                        vw: Bool = false, vagAddress: String? = nil, bmw: UInt8? = nil) -> VAGModuleResult {
        VAGModuleResult(req: req, resp: resp, vagAddress: vagAddress, friendlyName: name, friendlyNameTR: name,
                        systemName: system, partNumber: nil, software: nil, hardware: nil, vin: nil,
                        coding: .unsupported, faults: [], faultsRead: false, vw: vw,
                        bmw: bmw.map { BMWModuleInfo(address: $0, ident: [], faultRecords: 0) })
    }

    func testVWGroupKeepsItsTable() {
        XCTAssertEqual(ModuleSafety.critical(module("713", "77D", name: "ABS / ESP", vw: true, vagAddress: "03")), "ABS / ESP")
        XCTAssertEqual(ModuleSafety.critical(module("715", "77F", name: "Airbag", vw: true, vagAddress: "15")), "airbag")
        XCTAssertNil(ModuleSafety.critical(module("773", "7DD", name: "Infotainment", vw: true, vagAddress: "5F")))
        // Every id of the desktop's list still asks, whatever the catalogue calls the unit.
        for (req, _) in VAGTools.safetyCriticalModules {
            XCTAssertNotNil(ModuleSafety.critical(module(req, "7FF", name: "Unit", vw: true)), req)
        }
        // A VW-group unit found by the sweep that names itself an airbag at another address asks too.
        XCTAssertEqual(ModuleSafety.critical(module("74A", "7B4", name: "Address 74A", system: "Airbag VW21", vw: true)),
                       "airbag / restraints")
    }

    /// The defect: a BMW module is "6F1:29", which no VW id ever matched.
    func testBMWByDiagnosticAddress() {
        XCTAssertNil(VAGTools.safetyCritical("6F1:29"), "the old key could not know a BMW")
        XCTAssertEqual(ModuleSafety.critical(module("6F1:29", "629:F1", name: "DSC", bmw: 0x29)), "ABS / stability control (DSC)")
        XCTAssertEqual(ModuleSafety.critical(module("6F1:01", "601:F1", name: "ACSM", bmw: 0x01)), "airbag (ACSM)")
        XCTAssertEqual(ModuleSafety.critical(module("6F1:12", "612:F1", name: "DME", bmw: 0x12)), "engine (DME)")
        XCTAssertEqual(ModuleSafety.critical(module("6F1:30", "630:F1", name: "EPS", bmw: 0x30)), "power steering (EPS)")
        XCTAssertNotNil(ModuleSafety.critical(module("6F1:40", "640:F1", name: "BDC", bmw: 0x40)), "start authorisation lives there")
        // Known and harmless: the cluster, the head unit, the climate control.
        for address: UInt8 in [0x60, 0x63, 0x78] {
            let name = BMWScan.typicalName(address, turkish: false) ?? ""
            XCTAssertNil(ModuleSafety.critical(module("6F1:XX", "6XX:F1", name: name, bmw: address)), name)
        }
        // An address nobody can name is not assumed harmless.
        XCTAssertEqual(ModuleSafety.critical(module("6F1:A7", "6A7:F1", name: "BMW 0xA7", bmw: 0xA7)), ModuleSafety.unidentified)
        // Every address with a safety function in the scan's own table is covered here.
        for address in BMWScan.addresses {
            guard let name = BMWScan.typicalName(address, turkish: false) else { continue }
            if ModuleSafety.function(named: name) != nil {
                XCTAssertNotNil(ModuleSafety.bmwAddresses[address], name)
            }
        }
    }

    func testOtherMakesByAddressAndName() {
        // The legislated OBD addresses, 11- and 29-bit.
        XCTAssertEqual(ModuleSafety.critical(module("7E0", "7E8", name: "Engine (OBD address)")), "engine")
        XCTAssertEqual(ModuleSafety.critical(module("7E1", "7E9", name: "Transmission (OBD address)")), "transmission")
        XCTAssertEqual(ModuleSafety.critical(module("7E4", "7EC", name: "Address 7E4", system: "BMS")), "powertrain (OBD address)")
        XCTAssertEqual(ModuleSafety.critical(module("18DA10F1", "18DAF110", name: "Engine (OBD address)")), "engine")
        XCTAssertEqual(ModuleSafety.critical(module("18DA28F1", "18DAF128", name: "Address 28", system: "VSA")), "brakes / ABS")
        XCTAssertEqual(ModuleSafety.critical(module("18DA58F1", "18DAF158", name: "Address 58", system: "Unit")), "airbag / restraints")
        // The name the module gives itself, in the languages it may come in.
        XCTAssertEqual(ModuleSafety.critical(module("740", "748", name: "Address 740", system: "ABS-ESP 9.1")), "brakes / ABS")
        XCTAssertEqual(ModuleSafety.critical(module("752", "75A", name: "Address 752", system: "AIRBAG AB10")), "airbag / restraints")
        XCTAssertEqual(ModuleSafety.critical(module("742", "74A", name: "Address 742", system: "Lenkhilfe")), "steering")
        XCTAssertEqual(ModuleSafety.critical(module("742", "74A", name: "Elektrikli direksiyon")), "steering")
        XCTAssertEqual(ModuleSafety.critical(module("760", "768", name: "Address 760", system: "Fren kontrol")), "brakes / ABS")
        // Named and harmless.
        XCTAssertNil(ModuleSafety.critical(module("744", "74C", name: "Address 744", system: "CLIM")))
        XCTAssertNil(ModuleSafety.critical(module("765", "76D", name: "Address 765", system: "Radio NAV")))
        // A VW id means nothing on another make: 713 with a radio's name is a radio.
        XCTAssertNil(ModuleSafety.critical(module("713", "71B", name: "Address 713", system: "Radio")))
        // Nobody knows what it is: the acknowledgement is asked for.
        XCTAssertEqual(ModuleSafety.critical(module("7A0", "7A8", name: "Address 7A0")), ModuleSafety.unidentified)
        XCTAssertEqual(ModuleSafety.critical(module("18DA6BF1", "18DAF16B", name: "Address 6B")), ModuleSafety.unidentified)
    }

    /// Short abbreviations match as whole words only.
    func testAbbreviationsAreWholeWords() {
        XCTAssertNil(ModuleSafety.function(named: "Shock absorber"))
        XCTAssertNil(ModuleSafety.function(named: "Accessory socket"))
        XCTAssertNil(ModuleSafety.function(named: "Response unit"))
        XCTAssertEqual(ModuleSafety.function(named: "ESP"), "brakes / ABS")
        XCTAssertEqual(ModuleSafety.function(named: "ACC radar"), "driver assistance")
        XCTAssertEqual(ModuleSafety.function(named: "Hava Yastığı"), "airbag / restraints")
        XCTAssertEqual(ModuleSafety.function(named: "Şanzıman"), "transmission")
    }
}
