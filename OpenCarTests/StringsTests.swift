import XCTest
@testable import OpenCar

/// The two strings files are read from the source tree, so this runs with or without a test bundle.
final class StringsTests: XCTestCase {
    private static func strings(_ language: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenCar/\(language).lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") where line.hasPrefix("\"") {
            guard let cut = line.range(of: "\" = \"") else { continue }
            let key = String(line[line.index(after: line.startIndex)..<cut.lowerBound])
            XCTAssertNil(out[key], "\(language): \(key) is defined twice")
            XCTAssertTrue(line.hasSuffix("\";"), "\(language): \(key) does not end its line")
            out[key] = String(line[cut.upperBound...].dropLast(2))
        }
        return out
    }

    func testBothLanguagesCarryTheSameKeys() throws {
        let en = try Self.strings("en"), tr = try Self.strings("tr")
        XCTAssertGreaterThan(en.count, 300)
        XCTAssertEqual(Set(en.keys).subtracting(tr.keys).sorted(), [], "missing in Turkish")
        XCTAssertEqual(Set(tr.keys).subtracting(en.keys).sorted(), [], "missing in English")
    }

    /// A translation takes the same arguments as the original, or `String(format:)` prints the wrong thing.
    func testBothLanguagesTakeTheSameFormatArguments() throws {
        let en = try Self.strings("en"), tr = try Self.strings("tr")
        func arguments(_ s: String) -> [String] {
            var out: [String] = []
            let chars = Array(s.replacingOccurrences(of: "%%", with: ""))
            var i = 0
            while i < chars.count {
                if chars[i] == "%" {
                    var j = i + 1
                    while j < chars.count, !"@dfsXxu".contains(chars[j]) , chars[j].isNumber || "$.l0".contains(chars[j]) { j += 1 }
                    if j < chars.count, "@dfsXxu".contains(chars[j]) {
                        var spec = String(chars[(i + 1)...j])
                        // `%02X` and `%X` take the same argument; positions (`1$`) are kept.
                        if !spec.contains("$") { spec = String(spec.last!) } else { spec = String(spec.prefix(2)) + String(spec.last!) }
                        out.append(spec)
                    }
                    i = j
                }
                i += 1
            }
            return out.contains { $0.contains("$") } ? out.sorted() : out
        }
        for (key, value) in en {
            guard let other = tr[key] else { continue }
            XCTAssertEqual(arguments(value), arguments(other), key)
        }
    }

    /// What the app says about itself has to follow what it does (reviewed 2026-12): the connect note and
    /// the Pro explanation name the writes that exist, and nothing says a non-CAN car is refused.
    func testTheStringsDoNotDenyWhatTheAppDoes() throws {
        for language in ["en", "tr"] {
            let s = try Self.strings(language)
            XCTAssertNil(s["NOT_CAN"], "K-line and J1850 cars are read")
            XCTAssertFalse(s["PRO_EXPLAIN"]?.contains(language == "en" ? "come later" : "daha sonra") ?? true)
            XCTAssertFalse(s["NO_VEHICLE"]?.contains(language == "en" ? "Is it a CAN vehicle" : "Araç CAN mı") ?? true)
            for key in ["ALL_VALUES", "ALL_VALUES_SUMMARY", "ALL_VALUES_UNKNOWN", "ALL_VALUES_ELSEWHERE", "ALL_VALUES_NOT_READ", "ALL_VALUES_NO_DEFINITION"] {
                XCTAssertNotNil(s[key], "\(language): \(key)")
            }
        }
    }
}
