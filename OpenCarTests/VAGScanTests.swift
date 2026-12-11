import XCTest
@testable import OpenCar

/// Tests for the read-only manufacturer (VAG) module scan.
///
/// The decoder cases are driven from real multi-frame captures of an Audi A3 8Y (the `.out` files bundled as
/// test resources), so a reply that decodes here is one that decoded on the car. The read-only enforcement
/// is proved twice: the pure allowlist in `VAGScan`, and the adapter refusing a write service on the wire.
///
/// The same assertions run outside Xcode from a scratch Swift program (see the PR notes): Xcode is not
/// installed in the authoring environment, so these were verified by compiling the pure Core sources with
/// `swiftc` and running the equivalent checks against the identical fixtures.
final class VAGScanTests: XCTestCase {

    // MARK: - Fixture plumbing

    /// A file of `OpenCarTests/Fixtures`: from the test bundle when Xcode built one (XcodeGen adds the
    /// folder's files as resources), otherwise from the source tree beside this file. The second is what
    /// the command-line harness has; without it these tests failed there for a missing bundle, not for
    /// anything in the code.
    static func fixture(_ name: String, _ ext: String) -> URL? {
        if let url = Bundle(for: VAGScanTests.self).url(forResource: name, withExtension: ext) { return url }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).\(ext)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Rebuilds, per (module request header, data command), the reassembly input the app would see: the
    /// first frame plus any indented continuation frames, fed through the app's own parser.
    private func parse(_ name: String) throws -> [String: [String: String]] {
        let url = try XCTUnwrap(Self.fixture(name, "out"), "fixture \(name).out is in neither the test bundle nor the source tree")
        let text = try String(contentsOf: url, encoding: .utf8)
        var out: [String: [String: String]] = [:]
        var curReq = ""
        var key: (String, String)?
        var buf: [String] = []
        func flush() {
            if let (r, c) = key { out[r, default: [:]][c] = buf.joined(separator: "\n") }
            key = nil; buf = []
        }
        func isHexCmd(_ s: String) -> Bool {
            s.count >= 4 && s.allSatisfy { "0123456789ABCDEF".contains($0) }
        }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.contains("→") {
                flush()
                let parts = line.components(separatedBy: "→")
                let cmd = parts[0].trimmingCharacters(in: .whitespaces)
                let result = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
                if cmd.hasPrefix("ATSH") { curReq = String(cmd.dropFirst(4)) }
                if isHexCmd(cmd) { key = (curReq, cmd); buf = [result] }
            } else if key != nil {
                buf.append(line)
            }
        }
        flush()
        return out
    }

    private func responses(_ fx: [String: [String: String]], _ req: String, _ cmd: String) -> [EcuResponse] {
        guard let frames = fx[req]?[cmd] else { return [] }
        if frames.uppercased().contains("NO DATA") { return [] }
        return TestData.can(Elm327.cleanLines(frames))
    }

    private func outcome(_ fx: [String: [String: String]], _ req: String, _ did: VAGScan.DID) -> VAGScan.DIDOutcome {
        VAGScan.classify(responses(fx, req, String(format: "22%04X", did.rawValue)), did: did)
    }

    // MARK: - Read-only enforcement

    func testAllowlistIsReadOnly() {
        XCTAssertEqual(VAGScan.allowedServices, [0x22, 0x19])
        XCTAssertTrue(VAGScan.isReadOnly([0x22, 0xF1, 0x97]))
        XCTAssertTrue(VAGScan.isReadOnly([0x19, 0x02, 0xFF]))
        for write: UInt8 in [0x2E, 0x2F, 0x31, 0x27, 0x14, 0x11, 0x10, 0x28, 0x34, 0x3B, 0x85] {
            XCTAssertFalse(VAGScan.isReadOnly([write, 0x00]), "service 0x\(String(write, radix: 16)) must be refused")
        }
    }

    func testAdapterAllowlistExcludesWrites() {
        XCTAssertTrue(Elm327Adapter.readOnlyServices.contains(0x22))
        XCTAssertTrue(Elm327Adapter.readOnlyServices.contains(0x19))
        for write: UInt8 in [0x2E, 0x2F, 0x31, 0x27, 0x14, 0x11, 0x34, 0x3B, 0x85] {
            XCTAssertFalse(Elm327Adapter.readOnlyServices.contains(write))
        }
    }

    /// The real wire-level proof: a write service handed to `scanModule` is refused before anything is sent.
    ///
    /// On the main actor because `TrafficLog` is: it is observed by SwiftUI, so it may only be built there.
    @MainActor
    func testAdapterRefusesWriteService() async {
        let adapter = Elm327Adapter(stream: FakeStream(), log: TrafficLog())
        do {
            _ = try await adapter.scanModule(request: "713", reply: "77D", reads: [[0x2E, 0xF1, 0x90, 0x00]])
            XCTFail("a write (0x2E) must not be sent by the module scan")
        } catch {
            // Expected: the allowlist refuses it.
        }
    }

    // MARK: - Catalogue

    func testBundledCatalogueDecodes() throws {
        let url = try XCTUnwrap(Self.fixture("vag-module-catalog", "json"))
        let cat = try VAGCatalog.decode(Data(contentsOf: url))
        XCTAssertEqual(cat.family, "vag")
        XCTAssertEqual(cat.modules.count, 23)
        XCTAssertEqual(cat.modules.first { $0.req == "710" }?.resp, "77A")  // req + 0x6A
        XCTAssertEqual(cat.modules.first { $0.req == "7E0" }?.resp, "7E8")  // req + 0x08
        XCTAssertTrue(cat.modules.first { $0.req == "7E0" }?.obdRange ?? false)
    }

    func testSweepAddressing() {
        let sweep = VAGCatalog.sweep()
        XCTAssertEqual(sweep.count, 0x775 - 0x700 + 1)
        XCTAssertEqual(sweep.first { $0.req == "757" }?.resp, "7C1")  // 0x757 + 0x6A
        // No reply in the OBD band: the highest is 0x775 + 0x6A = 0x7DF.
        XCTAssertEqual(sweep.last?.resp, "7DF")
        XCTAssertTrue(sweep.allSatisfy { Int($0.resp, radix: 16)! < 0x7E0 && Int($0.req, radix: 16)! >= 0x700 })
    }

    // MARK: - Identity decoding (scan2.out)

    func testIdentityFields() throws {
        let fx = try parse("scan2")
        XCTAssertEqual(VAGScan.text(outcome(fx, "713", .systemName)), "ESC")
        XCTAssertEqual(VAGScan.text(outcome(fx, "713", .partNumber)), "5WA614517BM")
        XCTAssertEqual(VAGScan.text(outcome(fx, "713", .software)), "0133")
        XCTAssertEqual(VAGScan.text(outcome(fx, "713", .hardware)), "5WA614517P")
        // System name with internal spaces, trimmed only at the ends.
        XCTAssertEqual(VAGScan.text(outcome(fx, "746", .systemName)), "AC Automat")
        // System name with embedded NUL bytes dropped.
        XCTAssertEqual(VAGScan.text(outcome(fx, "70E", .systemName)), "BCM37w_M")
        XCTAssertEqual(VAGScan.text(outcome(fx, "710", .systemName)), "GW2020 High")
        XCTAssertEqual(VAGScan.text(outcome(fx, "715", .systemName)), "AirbagVW40")
        XCTAssertEqual(VAGScan.text(outcome(fx, "773", .systemName)), "MU-TH-ND-RW")
    }

    func testCodingReadLockedAndPresence() throws {
        let fx = try parse("scan2")
        if case .bytes = VAGScan.coding(outcome(fx, "713", .coding)) {} else { XCTFail("77D coding should read") }
        XCTAssertEqual(VAGScan.coding(outcome(fx, "70E", .coding)), .locked)   // BCM is SFD-locked (7F 22 31)

        // Engine answered NRC 0x11 to every UDS DID → not present via the manufacturer scan.
        XCTAssertEqual(outcome(fx, "7E0", .systemName), .negative(0x11))
        XCTAssertFalse(VAGScan.isPresent(outcome(fx, "7E0", .systemName)))
        // 776 was silent → not present.
        XCTAssertEqual(outcome(fx, "70C", .systemName), .silent)
        XCTAssertFalse(VAGScan.isPresent(outcome(fx, "70C", .systemName)))
        XCTAssertTrue(VAGScan.isPresent(outcome(fx, "713", .systemName)))
    }

    // MARK: - DTC format identifier (19 01)

    /// The codes are J2012 codes only when the ECU says so (format 0x00 or 0x04); a manufacturer's own
    /// number is shown as the three bytes it is, with its failure type, never as an invented P/C/B/U code.
    func testDTCFormatDecidesHowACodeIsShown() throws {
        XCTAssertEqual(UDS.formatRequest, [0x19, 0x01, 0xFF])
        XCTAssertTrue(VAGScan.isReadOnly(UDS.formatRequest))
        XCTAssertTrue(WritePolicy.isAllowedWithoutApproval(UDS.formatRequest))
        XCTAssertEqual(UDS.dtcFormat([0x59, 0x01, 0xFF, 0x01, 0x00, 0x02]), 0x01)
        XCTAssertEqual(UDS.dtcFormat([0x59, 0x01, 0x09, 0x00, 0x00, 0x00]), 0x00)
        XCTAssertNil(UDS.dtcFormat([0x7F, 0x19, 0x12]))
        XCTAssertNil(UDS.dtcFormat([0x59, 0x02, 0xFF]))
        XCTAssertEqual(UDS.dtcFormat([EcuResponse(source: "77D", payload: [0x7F, 0x19, 0x78]),
                                      EcuResponse(source: "77D", payload: [0x59, 0x01, 0xFF, 0x04, 0x00, 0x01])]), 0x04)

        let reply: [UInt8] = [0x59, 0x02, 0xFF, 0x16, 0xA5, 0x00, 0x09, 0x01, 0x71, 0x1C, 0x08]
        for format: UInt8 in [0x00, 0x04] {
            XCTAssertEqual(try UDS.faults(reply, ecu: "77D", format: format).map(\.code), ["P16A5-00", "P0171-1C"])
        }
        for format: UInt8? in [0x01, 0x02, 0x03, 0x7F] {
            let faults = try UDS.faults(reply, ecu: "77D", format: format)
            XCTAssertEqual(faults.map(\.code), ["0x16A500", "0x01711C"], "\(String(describing: format))")
            XCTAssertEqual(faults.map(\.raw), ["16A500", "01711C"])
            XCTAssertEqual(faults.map(\.status.raw), [0x09, 0x08])
        }
        // The format unknown (the module did not answer 19 01): J2012 as before and as the desktop does,
        // with the raw bytes kept beside it. The Audi A3 engine's record P0005-74 (00 05 74, status 09).
        let a3: [UInt8] = [0x59, 0x02, 0xFF, 0x00, 0x05, 0x74, 0x09]
        let unknown = try UDS.faults(a3, ecu: "7E8", format: nil)
        XCTAssertEqual(unknown.map(\.code), ["P0005-74"])
        XCTAssertEqual(unknown.map(\.raw), ["000574"])
        XCTAssertEqual(try UDS.faults(reply, ecu: "77D", format: nil).map(\.code), ["P16A5-00", "P0171-1C"])
        XCTAssertEqual(UDS.dtcFormat([EcuResponse(source: "7E8", payload: [0x7F, 0x19, 0x11])]), nil)
        // The failure type is named for both forms; no J2012 title is made up for a manufacturer number.
        XCTAssertEqual(FailureType.name(forCode: "0x01711C", turkish: false), FailureType.name(forCode: "P0171-1C", turkish: false))
        XCTAssertNotNil(FailureType.name(forCode: "0x01711C", turkish: false))
        XCTAssertNil(DTCInfo.lookup("0x01711C", package: TestData.package, turkish: false).title)
    }

    // MARK: - Fault memory, service 0x19 (scan3.out / scan4.out)

    func testFaultMemory() throws {
        let s3 = try parse("scan3")
        let s4 = try parse("scan4")

        let f7E9 = VAGScan.faults(responses(s3, "7E1", "1902FF"), format: 0x00)
        XCTAssertTrue(f7E9.read); XCTAssertEqual(f7E9.faults.count, 0)   // pending then 59 02 FF

        let f7B0 = VAGScan.faults(responses(s4, "746", "190209"), format: 0x00)
        XCTAssertTrue(f7B0.read); XCTAssertEqual(f7B0.faults.count, 0)   // 59 02 19, mask only

        let f77F = VAGScan.faults(responses(s4, "715", "190209"), format: 0x00)
        XCTAssertEqual(f77F.faults.count, 5)
        XCTAssertEqual(f77F.faults.first?.code, "P1069-06")

        XCTAssertEqual(VAGScan.faults(responses(s4, "757", "190209"), format: 0x00).faults.count, 4)

        let f7DD = VAGScan.faults(responses(s4, "773", "190209"), format: 0x00)
        XCTAssertEqual(f7DD.faults.count, 1)
        XCTAssertEqual(f7DD.faults.first?.code, "P0015-99")
        XCTAssertEqual(f7DD.faults.first?.status.raw, 0x08)

        // A large multi-frame 59 02 must reassemble and decode without throwing.
        let f77D = VAGScan.faults(responses(s3, "713", "1902FF"), format: 0x00)
        XCTAssertTrue(f77D.read)
        XCTAssertGreaterThan(f77D.faults.count, 10)
    }
}

/// A do-nothing byte stream for the read-only enforcement test: `scanModule` refuses a write before it ever
/// touches the transport, so the stream is never actually read from on that path.
private final class FakeStream: ByteStream {
    var streamDescription: String { "fake" }
    var details: [String: String] { [:] }
    func open() async throws {}
    func close() async {}
    func write(_ data: [UInt8]) async throws {}
    func readUntil(_ terminator: UInt8, timeout: TimeInterval) async throws -> [UInt8] {
        Array("OK\r>".utf8)
    }
}
