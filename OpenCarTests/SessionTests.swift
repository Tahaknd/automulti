import XCTest
@testable import OpenCar

/// A whole session through `VehicleSession`, from the first adapter command to the values on screen,
/// against a scripted car. The adapter-level tests show that each request is right; these show that the
/// session asks them in an order that ends with readings, and asks nothing it should not.
final class SessionTests: XCTestCase {
    private func ok(_ lines: String...) -> [ScriptedStream.Reply] { [.text(lines.joined(separator: "\r") + "\r\r>")] }

    /// ISO-TP frames of `payload` from `source`, as the adapter prints them with headers on.
    static func isotp(_ source: String, _ p: [UInt8]) -> String {
        func h(_ b: ArraySlice<UInt8>) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
        if p.count <= 7 { return "\(source) \(String(format: "%02X", p.count)) \(h(p[...]))" }
        var lines = ["\(source) 1\(String(format: "%01X", p.count >> 8)) \(String(format: "%02X", p.count & 0xFF)) \(h(p.prefix(6)))"]
        var i = 6, sn = 1
        while i < p.count {
            lines.append("\(source) 2\(String(format: "%X", sn & 0xF)) \(h(p[i..<min(i + 7, p.count)]))")
            i += 7; sn += 1
        }
        return lines.joined(separator: "\r")
    }

    /// The four bytes of a support bitmap at `base` for the identifiers in `ids`.
    static func bitmap(_ base: UInt8, _ ids: Set<UInt8>) -> [UInt8] {
        var out: [UInt8] = [0, 0, 0, 0]
        for id in ids where id > base && Int(id) <= Int(base) + 0x20 {
            let n = Int(id) - Int(base) - 1
            out[n / 8] |= UInt8(0x80 >> (n % 8))
        }
        return out
    }

    @MainActor
    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    // MARK: - A ZEV (SAE J1979-3) on CAN

    static let zevVIN = "5YJ3E1EA7KF317000"

    /// A battery-electric car that speaks only ZEVonUDS, on 11-bit CAN, one ECU (7E8), standing still.
    /// Nothing answers the classic services. It announces speed (0D), its requirement (1C), state of
    /// charge (5B), pack voltage (B6) and cell voltages (B9).
    private func zevCar() -> ScriptedStream {
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v2.2")
        stream.script["STI"] = ok("?")
        stream.script["ATDPN"] = ok("0")
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        let supported: Set<UInt8> = [0x0D, 0x1C, 0x20, 0x40, 0x5B, 0x60, 0x80, 0xA0, 0xB5, 0xB6, 0xB9]
        var data: [UInt16: [UInt8]] = [
            0xF810: [0x01],
            0xF40D: [0x00],
            0xF41C: [51],                                           // light-duty ZEV
            0xF45B: [0x80],                                         // 50.2 %
            0xF4B5: [0x01, 0x80, 0xE8] + [UInt8](repeating: 0, count: 16),   // 50 A system: 33000 / 20 - 1600
            0xF4B6: [0x01, 0x1F, 0x40] + [UInt8](repeating: 0, count: 16),   // 400 V system, pack A at 0
            0xF4B9: [0x0E, 0x74, 0x0E, 0xD8],                       // 3.700 V and 3.800 V
            0xF802: Array(Self.zevVIN.utf8),
        ]
        for base: UInt8 in [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0] { data[0xF400 | UInt16(base)] = Self.bitmap(base, supported) }
        Self.answer(stream, data: data, faults: [
            // Confirmed: one code. Pending: a positive answer with none.
            "1942330802": [0x59, 0x42, 0x33, 0xFF, 0x02, 0x04, 0x02, 0x0A, 0x0F, 0x11, 0xAF],
            "1942330402": [0x59, 0x42, 0x33, 0xFF, 0x02, 0x04],
        ])
        return stream
    }

    /// One UDS ECU (7E8): `22` answers from `data`, several identifiers per request; `19` answers from
    /// `faults`; a refusal for any other identifier; silence for the classic services.
    private static func answer(_ stream: ScriptedStream, data: [UInt16: [UInt8]], faults: [String: [UInt8]]) {
        stream.responder = { command in
            let bytes = TestData.bytes(command)
            if bytes.first == 0x22, bytes.count >= 3, bytes.count % 2 == 1 {
                var answer: [UInt8] = [0x62]
                for i in stride(from: 1, to: bytes.count, by: 2) {
                    let did = UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1])
                    if let d = data[did] { answer += [bytes[i], bytes[i + 1]] + d }
                }
                return answer.count > 1 ? Self.isotp("7E8", answer) : "7E8 03 7F 22 31"
            }
            if let payload = faults[command] { return Self.isotp("7E8", payload) }
            if bytes.first == 0x19 { return "7E8 03 7F 19 31" }
            return nil   // NO DATA: the classic services, and anything else
        }
    }

    // MARK: - A combustion car on OBD on UDS (SAE J1979-2)

    /// Live polling on OBD on UDS: several PIDs per physical request, and a PID the ECU announces but
    /// keeps leaving out of its answers is dropped for the connection after three such misses, while the
    /// ECU answers the others. Then it is no longer asked for at all.
    @MainActor
    func testAnAnnouncedButRefusedPIDIsDroppedAfterThreeMisses() async throws {
        _ = TestData.package
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v2.2")
        stream.script["STI"] = ok("?")
        stream.script["ATDPN"] = ok("0")
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        var data: [UInt16: [UInt8]] = [
            0xF810: [0x01], 0xF41C: [0x22], 0xF40D: [0x2A], 0xF501: [0x00, 0x07, 0x01, 0x11, 0x00, 0x00],
            0xF802: Array("WVWZZZ1KZAW000001".utf8),
        ]
        // Engine speed (0C) is announced, and there is no data for it.
        data[0xF400] = Self.bitmap(0x00, [0x0C, 0x0D, 0x1C])
        Self.answer(stream, data: data, faults: [:])

        let session = VehicleSession()
        session.persists = false
        session.start(stream: stream, what: "scripted OBD-on-UDS car", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { return XCTFail("the session did not go live: \(session.phase)") }
        // Both PIDs in one request while engine speed is still asked for; speed alone afterwards.
        await wait(30, "engine speed to be dropped") { stream.requests.suffix(3) == ["22F40D", "22F40D", "22F40D"] }
        let before = stream.requests.filter { $0.contains("F40C") }.count
        try? await Task.sleep(nanoseconds: 400_000_000)
        session.disconnect()
        XCTAssertEqual(stream.requests.filter { $0.contains("F40C") }.count, before, "not asked again on this connection")
        // From the first pass on (both PIDs in one request): engine speed asked three times, no more.
        let first = try XCTUnwrap(stream.requests.firstIndex(of: "22F40CF40D"))
        XCTAssertEqual(stream.requests[first...].filter { $0.contains("F40C") }.count, 3, "three misses, each with the ECU answering")
        XCTAssertEqual(session.readings.first { $0.key == "vehicle_speed" }?.value, 42)
        XCTAssertNil(session.readings.first { $0.key == "rpm" })
    }

    /// Ignition on, engine off: the ECU answers engine speed with "conditions not correct" (7F 22 22). That
    /// is about the moment, not about the PID: it is asked less often meanwhile, never dropped, the other
    /// PID of the same request keeps its value, and when the engine runs the reading appears.
    @MainActor
    func testAPIDRefusedForTheMomentIsNotDropped() async throws {
        _ = TestData.package
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v2.2")
        stream.script["STI"] = ok("?")
        stream.script["ATDPN"] = ok("0")
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        var data: [UInt16: [UInt8]] = [
            0xF810: [0x01], 0xF41C: [0x22], 0xF40D: [0x2A], 0xF40C: [0x1A, 0xF8],
            0xF501: [0x00, 0x07, 0x01, 0x11, 0x00, 0x00], 0xF802: Array("WVWZZZ1KZAW000001".utf8),
        ]
        data[0xF400] = Self.bitmap(0x00, [0x0C, 0x0D, 0x1C])
        Self.answer(stream, data: data, faults: [:])
        // Four times "conditions not correct", to the pair and to engine speed alone; then the engine runs.
        let notNow: ScriptedStream.Reply = .text("7E8 03 7F 22 22\r\r>")
        let both = Self.isotp("7E8", [0x62, 0xF4, 0x0C, 0x1A, 0xF8, 0xF4, 0x0D, 0x2A]) + "\r\r>"
        stream.script["22F40CF40D"] = [notNow, notNow, notNow, notNow, .text(both)]
        stream.script["22F40C"] = [notNow, notNow, notNow, notNow, .text("7E8 05 62 F4 0C 1A F8\r\r>")]

        let session = VehicleSession()
        session.persists = false
        session.start(stream: stream, what: "scripted OBD-on-UDS car, engine off", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { return XCTFail("the session did not go live: \(session.phase)") }
        await wait(30, "the speed, read alone while engine speed is refused") {
            session.readings.first { $0.key == "vehicle_speed" }?.value == 42
        }
        await wait(30, "engine speed, once the engine runs") { session.readings.first { $0.key == "rpm" }?.value == 1726 }
        session.disconnect()
        XCTAssertGreaterThanOrEqual(stream.requests.filter { $0 == "22F40C" }.count, 4, "asked again after each refusal")
        XCTAssertFalse(session.log.archived.contains { $0.text.contains("not asked again on this connection") })
    }

    /// The link to the adapter goes away while an OBD-on-UDS car is being polled: the session says so and
    /// stops, as on a classic car, instead of polling a dead link for ever.
    @MainActor
    func testALostLinkEndsAnOBDOnUDSSession() async throws {
        _ = TestData.package
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v2.2")
        stream.script["STI"] = ok("?")
        stream.script["ATDPN"] = ok("0")
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        var data: [UInt16: [UInt8]] = [
            0xF810: [0x01], 0xF41C: [0x22], 0xF40D: [0x2A], 0xF40C: [0x1A, 0xF8],
            0xF501: [0x00, 0x07, 0x01, 0x11, 0x00, 0x00], 0xF802: Array("WVWZZZ1KZAW000001".utf8),
        ]
        data[0xF400] = Self.bitmap(0x00, [0x0C, 0x0D, 0x1C])
        Self.answer(stream, data: data, faults: [:])
        let session = VehicleSession()
        session.persists = false
        session.start(stream: stream, what: "scripted OBD-on-UDS car", minInterval: 0)
        await wait(30, "readings") { session.readings.contains { $0.key == "rpm" } }
        stream.lost = true
        await wait(10, "the session to notice the lost link") { if case .failed = session.phase { return true }; return false }
        let sent = stream.sent.count
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(stream.sent.count, sent)
    }

    /// Fault codes of a J1979-2 car, through the whole session: the third byte is kept as the failure
    /// type, a code with two failure types is two findings, a record whose status does not match what was
    /// asked is left out, and a J1939-format answer is printed as SPN / FMI, never as a P-code.
    /// (One ECU answering in two formats is the script's shortcut for two kinds of ECU.)
    @MainActor
    func testOBDOnUDSFaultCodesKeepTheirFailureTypeAndFormat() async throws {
        // The package names every DID in both languages and this test reads the English ones throughout,
        // so the language is pinned for the whole test rather than from the first lookup that needs it.
        defer { AppLanguage.forced = nil }
        AppLanguage.forced = false
        let pack = TestData.package
        let stream = ScriptedStream()
        stream.script["ATZ"] = ok("ELM327 v2.2")
        stream.script["STI"] = ok("?")
        stream.script["ATDPN"] = ok("0")
        stream.script["0100"] = [.text("SEARCHING...\rUNABLE TO CONNECT\r\r>"), .text("NO DATA\r\r>")]
        var data: [UInt16: [UInt8]] = [
            0xF810: [0x01], 0xF41C: [0x22], 0xF40D: [0x00], 0xF40C: [0x1A, 0xF8],
            0xF501: [0x82, 0x07, 0x01, 0x11, 0x00, 0x00],
            0xF802: Array("WVWZZZ1KZAW000001".utf8),
        ]
        data[0xF400] = Self.bitmap(0x00, [0x0C, 0x0D, 0x1C])
        Self.answer(stream, data: data, faults: [
            // Confirmed, SAE J2012-DA format 04: P0142 with two failure types, and one record that is
            // only pending (status 04) which an ECU reading the masks the other way round would add.
            "1942330802": [0x59, 0x42, 0x33, 0xFF, 0x02, 0x04,
                           0x02, 0x01, 0x42, 0x11, 0xAF, 0x02, 0x01, 0x42, 0x13, 0x2F, 0x02, 0x03, 0x00, 0x00, 0x04],
            // Pending, SAE J1939-73 format 02: SPN 3226, FMI 4.
            "1942330402": [0x59, 0x42, 0x33, 0xFF, 0x02, 0x02, 0x02, 0x9A, 0x0C, 0x04, 0x04],
            // Permanent: four-byte records, no severity.
            "195533": [0x59, 0x55, 0x33, 0xFF, 0x04, 0x01, 0x42, 0x11, 0xAF],
            // Readiness group 01 (catalyst): P0420 has run, P0430 has not (status bit 4), nor on this drive (bit 6).
            "19563301": [0x59, 0x56, 0x33, 0xFF, 0x04, 0x01, 0x04, 0x20, 0x00, 0x00, 0x04, 0x30, 0x00, 0x50],
            // Group 03 (misfire): a positive answer with no codes.
            "19563303": [0x59, 0x56, 0x33, 0xFF, 0x04, 0x03],
            // Extended data of P0142-11: record 91 (in-use ratio 12 / 40), record 92 (one test result,
            // UASID 0A = 0.122 mV per bit), record 93 (monitor activity). Record 90 is refused.
            "190601421191": [0x59, 0x06, 0x01, 0x42, 0x11, 0xAF, 0x91, 0x00, 0x0C, 0x00, 0x28],
            "190601421192": [0x59, 0x06, 0x01, 0x42, 0x11, 0xAF, 0x92, 0x01, 0x00, 0x0A, 0x10, 0x00, 0x08, 0x00, 0x20, 0x00],
            "190601421193": [0x59, 0x06, 0x01, 0x42, 0x11, 0xAF, 0x93, 0x05, 0xFF],
        ])

        let session = VehicleSession()
        session.persists = false
        session.start(stream: stream, what: "scripted OBD-on-UDS car", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { return XCTFail("the session did not go live: \(session.phase)") }
        XCTAssertFalse(session.zev)
        XCTAssertEqual(session.identity["obd_dialect"], "obd_on_uds")
        XCTAssertEqual(session.readiness?.milOn, true)
        XCTAssertEqual(session.readiness?.storedFaultCount, 2)

        session.readDTCs()
        await wait(20, "the fault-code read") { !session.readingDtcs && session.dtcResults["permanent"] != nil }

        // Readiness group detail (19 56), on demand, from the ECU the summary is from.
        XCTAssertTrue(session.udsDetailAvailable)
        XCTAssertTrue(session.readinessGroupAvailable("MON_CATALYST"))
        XCTAssertFalse(session.readinessGroupAvailable("MON_GPF"), "not a group the standard numbers")
        XCTAssertFalse(stream.requests.contains { $0.hasPrefix("1956") || $0.hasPrefix("1906") }, "never asked on its own")
        session.readReadinessGroup("MON_CATALYST")
        await wait(10, "the catalyst group") { session.readingReadinessGroup == nil && session.readinessGroups["MON_CATALYST"] != nil }
        let catalyst = try XCTUnwrap(session.readinessGroups["MON_CATALYST"])
        XCTAssertEqual(catalyst.codes.map(\.code), ["P0420-00", "P0430-00"])
        XCTAssertEqual(catalyst.waiting.map(\.code), ["P0430-00"])
        XCTAssertEqual(catalyst.complete, false)
        XCTAssertEqual(catalyst.codes.map(\.completedThisCycle), [true, false])
        XCTAssertEqual(catalyst.ecu, "7E8")
        session.readReadinessGroup("MON_MISFIRE")
        await wait(10, "the misfire group") { session.readingReadinessGroup == nil && session.readinessGroups["MON_MISFIRE"] != nil }
        XCTAssertEqual(session.readinessGroups["MON_MISFIRE"]?.codes, [])
        XCTAssertNil(session.readinessGroups["MON_MISFIRE"]?.complete, "nothing listed: nothing to be complete")
        // A group the ECU refuses: the reason, no detail.
        session.readReadinessGroup("MON_EVAP")
        await wait(10, "the refused group") { session.readingReadinessGroup == nil && session.readinessGroupNotes["MON_EVAP"] != nil }
        XCTAssertNil(session.readinessGroups["MON_EVAP"])
        XCTAssertEqual(session.readinessGroupNotes["MON_EVAP"], OBD.nrcLabel(0x31))

        // Extended data of one fault code (19 06), on demand, from the ECU that reported it.
        let p0142 = try XCTUnwrap(session.dtcReads["stored"]?.fault("P0142-11"))
        XCTAssertTrue(session.extendedDataAvailable(p0142))
        XCTAssertFalse(session.extendedDataAvailable(OBDFault(code: "P0301", ecu: "7E8")), "a classic two-byte code has none")
        session.readExtendedData(p0142)
        let key = VehicleSession.extendedDataKey(p0142)
        await wait(10, "the extended data") { session.readingExtendedData == nil && session.extendedData[key] != nil }
        let records = try XCTUnwrap(session.extendedData[key])
        XCTAssertEqual(records.map(\.record), [0x91, 0x92, 0x93], "record 90 was refused and is left out")
        XCTAssertEqual(records[0].name, pack.obdTables?.record(0x91)?.name)
        XCTAssertEqual(records[0].lines.map(\.value), ["12 counts", "40 counts"])
        XCTAssertEqual(records[0].lines.first?.name, pack.obdTables?.record(0x91)?.fields.first?.name)
        let unit = try XCTUnwrap(pack.mode06Unit(0x0A))
        func scaled(_ raw: Int) -> String { "\(DecodedText.number(DataDecode.mode06Value(raw, unit: unit))) \(unit.unit)" }
        XCTAssertEqual(records[1].lines.map(\.value), ["\(scaled(0x1000))  [\(scaled(0x0800)) … \(scaled(0x2000))]"])
        XCTAssertEqual(records[2].lines.count, 2)
        session.disconnect()

        // Each went to the ECU on its own id, as a read.
        for request in ["19563301", "190601421190", "190601421192"] {
            let at = try XCTUnwrap(stream.sent.lastIndex(of: request), request)
            XCTAssertEqual(stream.sent[..<at].last { $0.hasPrefix("ATSH") }, "ATSH7E0", request)
        }
        XCTAssertFalse(stream.requests.contains { $0.hasPrefix("190601421394") }, "only the regulated records")

        XCTAssertEqual(session.dtcResults["stored"], .answered(["P0142-11", "P0142-13"]))
        XCTAssertEqual(session.dtcResults["pending"], .answered(["SPN 3226 FMI 4"]))
        XCTAssertEqual(session.dtcResults["permanent"], .answered(["P0142-11"]))
        XCTAssertNil(session.dtcError)

        let stored = try XCTUnwrap(session.dtcReads["stored"])
        XCTAssertEqual(stored.faults, [
            OBDFault(code: "P0142", ecu: "7E8", failureType: 0x11, format: 0x04, raw: "014211", status: 0xAF),
            OBDFault(code: "P0142", ecu: "7E8", failureType: 0x13, format: 0x04, raw: "014213", status: 0x2F),
        ])
        XCTAssertEqual(stored.ecus(reporting: "P0142-11"), ["7E8"])
        XCTAssertEqual(stored.fault("P0142-11")?.standard, "SAE J2012")
        let pending = try XCTUnwrap(session.dtcReads["pending"]?.faults.first)
        XCTAssertEqual(pending, OBDFault(code: "SPN 3226 FMI 4", ecu: "7E8", failureType: nil, format: 0x02, raw: "9A0C04", status: 0x04))
        XCTAssertEqual(pending.standard, "SAE J1939-73")
        XCTAssertEqual(pending.fullCode, "SPN 3226 FMI 4")

        // The detail: the title of the code and the name of its failure type, in the app's language.
        let english = DTCInfo.lookup("P0142-11", package: pack, turkish: false)
        XCTAssertEqual(english.base, "P0142")
        XCTAssertEqual(english.failureType, pack.failureType(0x11)?.name)
        XCTAssertNotNil(english.failureType)
        let turkish = DTCInfo.lookup("P0142-11", package: pack, turkish: true)
        XCTAssertEqual(turkish.failureType, pack.failureType(0x11)?.nameTR)
        XCTAssertNotEqual(turkish.failureType, english.failureType)
        // A J1939 code is not looked up as J2012: no title, no failure type, nothing invented.
        let spn = DTCInfo.lookup("SPN 3226 FMI 4", package: pack, turkish: false)
        XCTAssertNil(spn.title)
        XCTAssertNil(spn.failureType)
        XCTAssertNil(spn.base)

        // Asked as UDS, of the ECU itself; nothing but reads went out.
        XCTAssertTrue(stream.requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) })
        for request in ["1942330802", "1942330402", "195533"] {
            let at = try XCTUnwrap(stream.sent.lastIndex(of: request), request)
            XCTAssertEqual(stream.sent[..<at].last { $0.hasPrefix("ATSH") }, "ATSH7E0", request)
        }
        XCTAssertFalse(stream.requests.contains { ["03", "07", "0A"].contains($0) }, "no classic fault-code service")
    }

    /// Connect, detect, discover, poll: the session goes live as a ZEV and shows the battery values next
    /// to the classic ones it still has, all read through `22`. Then the fault codes, on demand.
    @MainActor
    func testAZEVSessionFromConnectToReadings() async throws {
        _ = TestData.package
        let stream = zevCar()
        let session = VehicleSession()
        session.persists = false
        session.start(stream: stream, what: "scripted ZEV", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { return XCTFail("the session did not go live: \(session.phase)") }

        // What the car is.
        XCTAssertTrue(session.zev)
        XCTAssertEqual(session.identity["obd_dialect"], "obd_on_uds")
        XCTAssertEqual(session.identity["protocol_id"], "6")
        XCTAssertEqual(session.identity["obd_requirement_7E8"], "51")
        XCTAssertEqual(session.identity["adapter_class"], "elm327_or_compatible")
        XCTAssertEqual(session.vin, Self.zevVIN)
        XCTAssertEqual(session.supportedPids.subtracting(SupportMap.bitmapIDs), [0x0D, 0x1C, 0x5B, 0xB5, 0xB6, 0xB9])
        XCTAssertEqual(session.supportedMids, [], "J1979-3 has no monitor test results")
        XCTAssertNil(session.readiness, "and no readiness groups")
        XCTAssertNil(session.vehicle, "a test session is not entered in the garage")

        // What it reports, with the ECU it came from. In package 2026.12.3 every ZEV data identifier that
        // carries values is also a Mode 01 PID of SAE J1979-DA, so the values arrive under those keys,
        // read as `22 F4xx`; `ZEVLive.plan` holds only what has no such twin (nothing, today).
        await wait(20, "the battery values") {
            session.readings.contains { $0.key == "hev_batt_cell_voltage_max" } && session.readings.contains { $0.key == "hvess_voltage" }
        }
        func reading(_ key: String) -> Reading? { session.readings.first { $0.key == key } }
        XCTAssertEqual(Set(Signals.pollable.filter { $0.pid == 0xB6 || $0.pid == 0xB9 }.map(\.key)).isSuperset(of:
            ["hvess_voltage", "hvesp_a_voltage", "hev_batt_cell_voltage_min", "hev_batt_cell_voltage_max"]), true)
        let system = try XCTUnwrap(reading("hvess_voltage"))
        XCTAssertEqual(system.value, 400, accuracy: 0.001)
        XCTAssertEqual(system.unit, "V")
        XCTAssertEqual(system.ecu, "7E8")
        XCTAssertEqual(try XCTUnwrap(reading("hev_batt_cell_voltage_min")).value, 3.7, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(reading("hev_batt_cell_voltage_max")).value, 3.8, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(reading("hvesp_a_voltage")).value, 0, accuracy: 0.001, "pack A is announced")
        XCTAssertNil(reading("hvesp_b_voltage"), "pack B is not, so it is absent rather than zero")
        XCTAssertFalse(session.readings.contains { $0.key.hasSuffix("_supported") }, "a support mask is not a value")
        let speedKey = try XCTUnwrap(Signals.pollable.first { $0.pid == 0x0D }?.key)
        XCTAssertEqual(try XCTUnwrap(reading(speedKey)).value, 0)
        let socKey = try XCTUnwrap(Signals.pollable.first { $0.pid == 0x5B }?.key)
        XCTAssertEqual(try XCTUnwrap(reading(socKey)).value, 128.0 * 100 / 255, accuracy: 0.01)
        XCTAssertEqual(ZEVLive.plan(supported: session.supportedPids, classicPids: Set(Signals.pollable.compactMap(\.pid))).map(\.id), [])

        // The battery view: the vehicle's own values in a fixed order, and power worked out from them.
        await wait(10, "the pack current") { session.battery.contains { $0.key == ZEVBattery.powerKey } }
        let battery = session.battery
        XCTAssertEqual(battery.map(\.key), [socKey, "hvess_voltage", "hvess_current", ZEVBattery.powerKey,
                                            "hev_batt_cell_voltage_min", "hev_batt_cell_voltage_max"])
        XCTAssertEqual(battery[0].name, String(localized: "ZEV_STATE_OF_CHARGE"))
        XCTAssertEqual(battery[2].value, 50, accuracy: 0.001)
        XCTAssertEqual(battery[3].value, 20, accuracy: 0.001, "400 V x 50 A = 20 kW")
        XCTAssertEqual(battery[3].unit, "kW")
        // About once a second, not once a minute like the package's other additions.
        let seen = stream.requests.filter { $0.contains("F4B6") }.count
        await wait(5, "the next battery reads") { stream.requests.filter { $0.contains("F4B6") }.count >= seen + 2 }

        // Fault codes on demand: confirmed and pending, and no permanent kind on a ZEV.
        session.readDTCs()
        await wait(20, "the fault-code read") { !session.readingDtcs && session.dtcResults["stored"] != nil }
        XCTAssertEqual(session.dtcResults["stored"], .answered(["P0A0F-11"]), "with its failure type")
        XCTAssertEqual(session.dtcResults["pending"], .answered([]))
        XCTAssertNil(session.dtcResults["permanent"])

        session.disconnect()
        XCTAssertEqual(session.phase, .idle)

        // What went out on the wire.
        let requests = stream.requests
        XCTAssertTrue(requests.allSatisfy { WritePolicy.isAllowedWithoutApproval(TestData.bytes($0)) }, "only reads")
        let afterDetection = requests.drop { $0 != "22F810" }
        XCTAssertTrue(afterDetection.allSatisfy { $0.hasPrefix("22") || $0.hasPrefix("19") }, "no classic service once the dialect is known: \(Set(afterDetection.filter { !$0.hasPrefix("22") && !$0.hasPrefix("19") }))")
        XCTAssertFalse(requests.contains { $0.hasPrefix("22F6") }, "no Mode 06 equivalent is asked of a ZEV")
        XCTAssertFalse(requests.contains("22F501"), "no readiness DID")
        XCTAssertFalse(requests.contains { $0.hasPrefix("1955") }, "no permanent codes")
        // One frame per request on a plain ELM327: three identifiers at a time, not one request each.
        XCTAssertTrue(requests.contains("22F40DF45BF4B5"), "\(Set(requests).sorted())")
        XCTAssertTrue(requests.contains("22F4B6F4B9"), "\(Set(requests).sorted())")
        // Everything but the detection probes and the VIN was asked of the ECU on its own address.
        let functional = Set(["0100", "22F810", "22F802"])
        var header = "7DF"
        for sent in stream.sent {
            if sent.hasPrefix("ATSH") { header = String(sent.dropFirst(4)) }
            guard !sent.hasPrefix("AT"), !sent.hasPrefix("ST") else { continue }
            if functional.contains(sent) { XCTAssertEqual(header, "7DF", sent) } else { XCTAssertEqual(header, "7E0", sent) }
        }
        // Live data is not slowed down by the long timeout.
        XCTAssertFalse(stream.sent.contains("ATSTFF"))
    }
}
