import Foundation
import XCTest
@testable import OpenCar

/// The opendbc firmware table: that it loads, that a known string resolves to the vehicles opendbc recorded
/// it on, and above all that it refuses to answer anything it was not asked. The data file is read from the
/// source tree, so this runs outside Xcode too.
final class FirmwareSightingsTests: XCTestCase {
    private func table() throws -> FirmwareSightings {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try FirmwareSightings.decode(
            Data(contentsOf: root.appendingPathComponent("OpenCar/Resources/opendbc-fw.json")))
    }

    func testTheBundledTableLoadsAndNamesItsSource() throws {
        let t = try table()
        XCTAssertFalse(t.isEmpty)
        XCTAssertEqual(t.source.name, "commaai/opendbc")
        XCTAssertEqual(t.source.license, "MIT")
        // The commit has to be a full sha: the notice file names the same one, and a short or missing commit
        // would make the attribution unverifiable.
        XCTAssertEqual(t.source.commit.count, 40)
    }

    func testAKnownPartNumberResolvesToTheVehiclesItWasRecordedOn() throws {
        let t = try table()
        let vw = try XCTUnwrap(t.sighting(for: "04L906026TM"))
        XCTAssertTrue(vw.vehicles.contains("Volkswagen Arteon 2018-23"), "\(vw.vehicles)")
        XCTAssertEqual(vw.ecus, ["engine"])
        XCTAssertEqual(vw.addresses, [0x7e0])

        // A number shared by three different cars: the point of saying "recorded on", not "this car is".
        let ford = try XCTUnwrap(t.sighting(for: "LX6C-14D003-AH"))
        XCTAssertGreaterThan(ford.vehicles.count, 1, "\(ford.vehicles)")
        XCTAssertEqual(ford.ecus, ["eps"])
    }

    func testTheSameStringIsFoundHoweverTheCarSpacedOrCasedIt() throws {
        let t = try table()
        XCTAssertNotNil(t.sighting(for: "  04L906026TM "))
        XCTAssertNotNil(t.sighting(for: "04l906026tm"))
        // Hyundai's strings carry runs of spaces; the importer collapsed them, so a lookup must too.
        XCTAssertNotNil(t.sighting(for: "IG__ SCC F-CU-      1.00 1.00 99110-G8100"))
    }

    func testAPartialOrUnknownNumberIsNotAnswered() throws {
        let t = try table()
        // The stem of dozens of different airbag units. Answering it would put a vehicle's name beside a
        // reading that is not that vehicle's, which is the one thing this table must never do.
        XCTAssertNil(t.sighting(for: "5Q0959655"))
        XCTAssertNil(t.sighting(for: "04L906026T"))
        XCTAssertNil(t.sighting(for: "04L906026TMX"))
        XCTAssertNil(t.sighting(for: ""))
        XCTAssertNil(t.sighting(for: "5WA907530AB"))   // a real A3 8Y part number opendbc never recorded
    }

    func testEveryStoredStringIsLongEnoughToNameSomething() throws {
        let t = try table()
        // Mirrors MIN_LENGTH in tools/import_opendbc_fw.py: below eight characters a chance collision
        // becomes likely, and a collision here is a false claim about someone's car.
        for text in t.allTexts {
            XCTAssertGreaterThanOrEqual(text.count, 8, text)
            XCTAssertTrue(text.contains(where: \.isNumber), text)
            XCTAssertTrue(text.contains(where: \.isLetter), text)
        }
    }

    /// The note under a part number is built with `String(format:)`, so a specifier that does not match the
    /// arguments shows the user "%1$@" or crashes. Both languages are checked because only one of them is
    /// ever read while developing.
    func testBothLanguagesSpellTheSightingNoteWithTheSameArguments() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for language in ["en", "tr"] {
            let url = root.appendingPathComponent("OpenCar/\(language).lproj/Localizable.strings")
            let strings = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], language)
            let one = try XCTUnwrap(strings["FW_SEEN_ONE"], language)
            let more = try XCTUnwrap(strings["FW_SEEN_MORE"], language)
            XCTAssertTrue(one.contains("%1$@"), "\(language): \(one)")
            XCTAssertFalse(one.contains("%2$"), "one vehicle takes one argument: \(one)")
            XCTAssertTrue(more.contains("%1$@") && more.contains("%2$lld"), "\(language): \(more)")
            XCTAssertEqual(String(format: one, "Volkswagen Golf 2015-20").contains("%"), false, language)
            XCTAssertEqual(String(format: more, "Volkswagen Golf 2015-20", 3).contains("%"), false, language)
        }
    }

    func testAnEmptyTableMissesInsteadOfCrashing() {
        XCTAssertTrue(FirmwareSightings.empty.isEmpty)
        XCTAssertNil(FirmwareSightings.empty.sighting(for: "04L906026TM"))
    }
}
