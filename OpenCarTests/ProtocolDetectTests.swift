import XCTest
@testable import OpenCar

/// Protocol and dialect detection (`ProtocolDetect`, `ObdOnUds`) against the data package.
final class ProtocolDetectTests: XCTestCase {
    private var pack: DataPackage { TestData.package }

    /// A scripted vehicle: (protocol being tried or "auto", request hex) → adapter text.
    private final class Car {
        var answers: [String: String] = [:]
        /// Answers given in turn to the same key; the last one repeats. Checked before `answers`.
        var turns: [String: [String]] = [:]
        var dpn = "0"
        var atLog: [String] = []
        var asked: [String] = []
        var current: String?
        let errors: [ElmErrorDef]
        let protocols: [ElmProtocolDef]
        init(_ pack: DataPackage) { errors = pack.elmErrors; protocols = pack.elmProtocols }

        var link: ProtocolDetect.Link {
            ProtocolDetect.Link(
                at: { command in
                    self.atLog.append(command)
                    if command == "ATDPN" { return "\(self.dpn)\r\r>" }
                    if command.hasPrefix("ATTP") { self.current = String(command.dropFirst(4)) }
                    return "OK\r\r>"
                },
                ask: { payload, id, _ in
                    let key = "\(id ?? "auto") \(Bytes.hex(payload))"
                    self.asked.append(key)
                    let turn = self.asked.filter { $0 == key }.count - 1
                    let text = self.turns[key].map { $0[min(turn, $0.count - 1)] } ?? self.answers[key] ?? "UNABLE TO CONNECT\r\r>"
                    return ElmReply.parse(text, request: Bytes.hex(payload),
                                          settings: ProtocolDetect.settings(id, protocols: self.protocols), errors: self.errors)
                })
        }
    }

    func testTheLadderIsThePackagesProtocols() {
        let known = Set(pack.elmProtocols.map(\.id))
        XCTAssertTrue(ProtocolDetect.ladder.allSatisfy(known.contains))
        XCTAssertEqual(Set(ProtocolDetect.ladder), Set(pack.elmProtocols.filter { ["can", "kline", "j1850"].contains($0.bus) }.map(\.id)))
        XCTAssertEqual(ProtocolDetect.settings("7", protocols: pack.elmProtocols).idBits, 29)
        XCTAssertFalse(ProtocolDetect.settings("3", protocols: pack.elmProtocols).can)
        XCTAssertEqual(ProtocolDetect.settings("9", protocols: []).idBits, 29, "without the package too")
    }

    func testProtocolNumber() {
        XCTAssertEqual(ProtocolDetect.protocolNumber("A6\r\r>")?.id, "6")
        XCTAssertEqual(ProtocolDetect.protocolNumber("A6\r\r>")?.automatic, true)
        XCTAssertEqual(ProtocolDetect.protocolNumber("3\r>")?.id, "3")
        XCTAssertEqual(ProtocolDetect.protocolNumber("3\r>")?.automatic, false)
        XCTAssertEqual(ProtocolDetect.protocolNumber("A0\r>")?.id, "0")
        XCTAssertNil(ProtocolDetect.protocolNumber("?\r>"))
        XCTAssertNil(ProtocolDetect.protocolNumber("\r>"))
    }

    func testAutomaticSearchFindsClassicCAN() async throws {
        let car = Car(pack)
        car.answers["auto 0100"] = "SEARCHING...\r7E8 06 41 00 BE 1F A8 13\r\r>"
        car.dpn = "A6"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found, .init(protocolID: "6", dialect: .classic, automatic: true))
        XCTAssertEqual(car.asked, ["auto 0100"])
    }

    func testAutomaticSearchOnKLineIsReadAgainWithItsFraming() async throws {
        let car = Car(pack)
        car.answers["auto 0100"] = "BUS INIT: OK\r48 6B 10 41 00 BE 1F B8 11 AA\r\r>"
        car.answers["5 0100"] = "48 6B 10 41 00 BE 1F B8 11 AA\r\r>"
        car.dpn = "A5"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found, .init(protocolID: "5", dialect: .classic, automatic: true))
        XCTAssertEqual(car.atLog.filter { $0.hasPrefix("ATTP") }, [], "no sweep needed")
    }

    /// OBD on UDS only: the search fails, 500k/11-bit carries the frame but nobody answers `01 00`, and
    /// the probe from the package's detection step is answered.
    /// An ECU that says busy (`7F 01 21`) is a classic OBD ECU: `01 00` is repeated until it answers,
    /// at most five times, and the answers are merged per ECU (ISO 15765-4 Figure 4).
    func testBusyIsRepeatedNotTakenForNoClassicOBD() async throws {
        let car = Car(pack)
        car.turns["auto 0100"] = ["7E8 03 7F 01 21\r7E9 06 41 00 80 00 00 01\r\r>", "7E8 03 7F 01 21\r\r>",
                                  "7E8 06 41 00 BE 1F A8 13\r\r>"]
        car.dpn = "A6"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found, .init(protocolID: "6", dialect: .classic, automatic: true))
        XCTAssertEqual(car.asked, ["auto 0100", "auto 0100", "auto 0100"])
        XCTAssertFalse(car.asked.contains { $0.contains("22F810") }, "no UDS probe for a busy classic ECU")

        // Busy for good: six requests in all, then it is not taken as a classic answer.
        let stuck = Car(pack)
        stuck.answers["auto 0100"] = "7E8 03 7F 01 21\r\r>"
        stuck.dpn = "A6"
        _ = try? await ProtocolDetect.run(stuck.link, protocols: pack.elmProtocols)
        XCTAssertEqual(stuck.asked.filter { $0 == "auto 0100" }.count, 1 + ResponsePending.busyRepeats)
    }

    func testBusyAnswersMergePerECU() {
        let busy = EcuResponse(source: "7E8", payload: [0x7F, 0x01, 0x21])
        let other = EcuResponse(source: "7E9", payload: [0x41, 0x00, 0x80, 0, 0, 1])
        let answer = EcuResponse(source: "7E8", payload: [0x41, 0x00, 0xBE, 0x1F, 0xA8, 0x13])
        XCTAssertTrue(ResponsePending.anyBusy([busy, other]), "one busy ECU is enough")
        XCTAssertFalse(ResponsePending.anyBusy([other, answer]))
        XCTAssertEqual(ResponsePending.merge([busy, other], [answer]), [answer, other])
        XCTAssertEqual(ResponsePending.merge([busy, other], []), [busy, other], "silence keeps what was said")
        let late = EcuResponse(source: "7EA", payload: [0x41, 0x00, 0, 0, 0, 1])
        XCTAssertEqual(ResponsePending.merge([other], [EcuResponse(source: "7E9", payload: [0x7F, 0x01, 0x21]), late]), [other, late],
                       "an ECU that already answered keeps its answer")
    }

    func testSweepFindsObdOnUds() async throws {
        let car = Car(pack)
        car.answers["6 0100"] = "NO DATA\r\r>"
        car.answers["6 22F810"] = "7E8 04 62 F8 10 01\r\r>"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found, .init(protocolID: "6", dialect: .obdOnUds, automatic: false))
        XCTAssertEqual(car.asked, ["auto 0100", "6 0100", "6 22F810"])
    }

    /// F810 missing on an early implementation: the fallbacks are tried, in order.
    func testFallbackProbesAndRefusals() async throws {
        let car = Car(pack)
        car.answers["6 0100"] = "CAN ERROR\r\r>"
        car.answers["7 0100"] = "18 DA F1 10 03 7F 01 11\r\r>"
        car.answers["7 22F810"] = "18 DA F1 10 03 7F 22 31\r\r>"
        car.answers["7 22F400"] = "18 DA F1 10 07 62 F4 00 BE 1F A8 13\r\r>"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found, .init(protocolID: "7", dialect: .obdOnUds, automatic: false))
        XCTAssertFalse(car.asked.contains("6 22F810"), "a CAN error means nobody is there to probe")
        XCTAssertEqual(Array(car.asked.suffix(3)), ["7 0100", "7 22F810", "7 22F400"])
    }

    /// Once the bus acknowledged a frame at 500 kbit/s (NO DATA is an acknowledgement), 250 kbit/s is not
    /// tried, and the other way round; only a CAN error leaves the other rate open.
    func testTheBitRateIsKeptOnceTheBusAcknowledged() async throws {
        let quiet = Car(pack)
        quiet.answers["6 0100"] = "NO DATA\r\r>"
        quiet.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        _ = try? await ProtocolDetect.run(quiet.link, protocols: pack.elmProtocols)
        let tried = quiet.atLog.filter { $0.hasPrefix("ATTP") }.map { String($0.dropFirst(4)) }
        XCTAssertTrue(tried.contains("7"), "the other width at the same rate is still tried")
        XCTAssertFalse(tried.contains("8") || tried.contains("9"), "\(tried)")
        XCTAssertFalse(quiet.asked.contains("8 0100"))

        let wrongRate = Car(pack)
        wrongRate.answers["6 0100"] = "CAN ERROR\r\r>"
        wrongRate.answers["7 0100"] = "BUS ERROR\r\r>"
        wrongRate.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        let found = try await ProtocolDetect.run(wrongRate.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found.protocolID, "8")

        // The automatic search settled on 250 kbit/s with silence: 6 and 7 are not tried by hand.
        let search = Car(pack)
        search.answers["auto 0100"] = "NO DATA\r\r>"
        search.dpn = "A8"
        _ = try? await ProtocolDetect.run(search.link, protocols: pack.elmProtocols)
        XCTAssertFalse(search.atLog.contains("ATTP6") || search.atLog.contains("ATTP7"), "\(search.atLog)")
        XCTAssertTrue(search.atLog.contains("ATTP8"))
    }

    /// A clone that prints NO DATA where a real chip prints CAN ERROR: at 500 kbit/s nobody acknowledged,
    /// but the walk believes the bus runs there and skips 250 kbit/s, where the car is. When everything
    /// else has been tried the skipped rate is asked once — on an adapter that is not an STN.
    func testTheSkippedBitRateIsTriedOnceAtTheEndOnAClone() async throws {
        let car = Car(pack)
        car.answers["auto 0100"] = "SEARCHING...\rUNABLE TO CONNECT\r\r>"
        car.answers["6 0100"] = "NO DATA\r\r>"      // the clone's word for a frame nobody acknowledged
        car.answers["7 0100"] = "NO DATA\r\r>"
        car.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols, retrySkippedRate: true)
        XCTAssertEqual(found, .init(protocolID: "8", dialect: .classic, automatic: false))
        // The whole ladder first (250 kbit/s skipped), then protocol 8 — after J1850, not before.
        XCTAssertEqual(car.atLog.filter { $0.hasPrefix("ATTP") },
                       ["ATTP6", "ATTP7", "ATTP3", "ATTP4", "ATTP5", "ATTP1", "ATTP2", "ATTP8"])
        XCTAssertEqual(car.asked.filter { $0 == "8 0100" }.count, 1)
    }

    /// The same car through an STN (or with the hatch closed): the skipped rate stays skipped.
    func testTheSkippedBitRateStaysSkippedOnAnSTN() async {
        let car = Car(pack)
        car.answers["6 0100"] = "NO DATA\r\r>"
        car.answers["7 0100"] = "NO DATA\r\r>"
        car.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        do {
            _ = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols, retrySkippedRate: false)
            XCTFail("expected a failure")
        } catch ProtocolDetect.Failure.nothingAnswered(let sawBus) {
            XCTAssertTrue(sawBus)
        } catch { XCTFail("\(error)") }
        XCTAssertFalse(car.atLog.contains("ATTP8"))
        XCTAssertFalse(car.atLog.contains("ATTP9"))
    }

    /// The retry is one pass: a car that is not there at the other rate either ends the search, with
    /// each skipped protocol asked once and the OBD-on-UDS probes sent only where the bus acknowledged.
    func testTheSkippedBitRateIsNotTriedTwice() async {
        let car = Car(pack)
        car.answers["6 0100"] = "NO DATA\r\r>"
        car.answers["7 0100"] = "NO DATA\r\r>"
        car.answers["8 0100"] = "CAN ERROR\r\r>"
        car.answers["9 0100"] = "CAN ERROR\r\r>"
        do {
            _ = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols, retrySkippedRate: true)
            XCTFail("expected a failure")
        } catch ProtocolDetect.Failure.nothingAnswered(let sawBus) {
            XCTAssertTrue(sawBus)
        } catch { XCTFail("\(error)") }
        XCTAssertEqual(car.atLog.filter { $0 == "ATTP8" || $0 == "ATTP9" }, ["ATTP8", "ATTP9"])
        XCTAssertEqual(car.asked.filter { $0.hasPrefix("8 ") || $0.hasPrefix("9 ") }, ["8 0100", "9 0100"])
        XCTAssertEqual(car.atLog.last, "ATSP0")
    }

    func testSweepReachesJ1850Last() async throws {
        let car = Car(pack)
        car.answers["2 0100"] = "48 6B 10 41 00 BE 1F B8 11 AA\r\r>"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols)
        XCTAssertEqual(found.protocolID, "2")
        XCTAssertEqual(car.atLog.filter { $0.hasPrefix("ATTP") }.map { String($0.dropFirst(4)) }, ProtocolDetect.ladder)
    }

    func testNothingAnswers() async {
        let silent = Car(pack)
        do { _ = try await ProtocolDetect.run(silent.link, protocols: pack.elmProtocols); XCTFail("expected a failure") } catch {
            XCTAssertEqual(error as? ProtocolDetect.Failure, .nothingAnswered(sawBus: false))
        }
        XCTAssertEqual(silent.atLog.last, "ATSP0", "the adapter is left searching by itself")
        // A live CAN bus with no OBD ECU on it.
        let quiet = Car(pack)
        quiet.answers["6 0100"] = "NO DATA\r\r>"
        do { _ = try await ProtocolDetect.run(quiet.link, protocols: pack.elmProtocols); XCTFail("expected a failure") } catch {
            XCTAssertEqual(error as? ProtocolDetect.Failure, .nothingAnswered(sawBus: true))
        }
        XCTAssertEqual(quiet.asked.filter { $0.hasPrefix("6 22") }.count, 3, "all three probes were tried")
    }

    func testAnAdapterThatRestartsStopsDetection() async {
        let car = Car(pack)
        car.answers["auto 0100"] = "LV RESET\r\r>"
        do { _ = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols); XCTFail("expected a failure") } catch {
            guard case ProtocolDetect.Failure.adapterReset(let fault) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(fault.key, "lv_reset")
        }
    }

    // MARK: - The mapping

    /// What is compiled in, against `pids/j1979_2_dids.json`.
    func testMappingAgreesWithThePackage() throws {
        let file = try XCTUnwrap(pack.obdOnUds)
        func packageRequest(_ classic: String) -> [UInt8]? { file.request(classic: classic) }
        XCTAssertEqual(ObdOnUds.request([0x01, 0x0D]), packageRequest("01"))
        XCTAssertEqual(ObdOnUds.request([0x01, 0x00]), packageRequest("01 00/20/.../E0"))
        XCTAssertEqual(ObdOnUds.request([0x03]), packageRequest("03"))
        XCTAssertEqual(ObdOnUds.request([0x07]), packageRequest("07"))
        XCTAssertEqual(ObdOnUds.request([0x0A]), packageRequest("0A"))
        let step3 = try XCTUnwrap(file.detection.items.first { $0.step == 3 })
        XCTAssertEqual(TestData.bytes(step3.request.replacingOccurrences(of: " ", with: "")), ObdOnUds.probes[0])
        XCTAssertTrue(file.didRanges.items.contains { $0.first == ObdOnUds.pidBase && $0.mapsTo.contains("mode01") })
        // Every translated request is a read, and nothing maps to a write.
        for classic: [UInt8] in [[0x01, 0x0C], [0x09, 0x02], [0x06, 0x01], [0x03], [0x07], [0x0A]] {
            XCTAssertTrue(WritePolicy.isAllowedWithoutApproval(try XCTUnwrap(ObdOnUds.request(classic))))
        }
        for unmapped: [UInt8] in [[0x04], [0x02, 0x02, 0x00], [0x08, 0x01], [0x05, 0x01], [0x01], [0x22, 0xF1, 0x90]] {
            XCTAssertNil(ObdOnUds.request(unmapped), "\(unmapped)")
        }
        XCTAssertTrue(ObdOnUds.probes.allSatisfy { $0[0] == 0x22 })
        // Mode 06 is 22 F6xx (J1979-2), one MID per request.
        XCTAssertEqual(ObdOnUds.request([0x06, 0x01]), [0x22, 0xF6, 0x01])
    }

    func testAnswersComeBackInTheClassicShape() throws {
        // The package's example: 22 F4 0D -> 62 F4 0D 32.
        XCTAssertEqual(ObdOnUds.classicResponse([0x62, 0xF4, 0x0D, 0x32], for: [0x01, 0x0D]), [0x41, 0x0D, 0x32])
        XCTAssertEqual(try OBD.pidData([0x41, 0x0D, 0x32], pid: 0x0D), [0x32])
        // A bitmap decodes like the classic one.
        let bitmap = try XCTUnwrap(ObdOnUds.classicResponse([0x62, 0xF4, 0x00, 0xBE, 0x1F, 0xA8, 0x13], for: [0x01, 0x00]))
        XCTAssertEqual(try OBD.supportedPids(try OBD.pidData(bitmap, pid: 0x00), base: 0x00).contains(0x0C), true)
        XCTAssertEqual(ObdOnUds.classicResponse([0x62, 0xF8, 0x00, 0x55, 0x40, 0x00, 0x00], for: [0x09, 0x00]), [0x49, 0x00, 0x55, 0x40, 0x00, 0x00])
        // An answer to another identifier is not this answer.
        XCTAssertNil(ObdOnUds.classicResponse([0x62, 0xF4, 0x0C, 0x1A, 0xF8], for: [0x01, 0x0D]))
        XCTAssertNil(ObdOnUds.classicResponse([0x41, 0x0D, 0x32], for: [0x01, 0x0D]))
        // A refusal keeps its reason.
        XCTAssertEqual(ObdOnUds.classicResponse([0x7F, 0x22, 0x31], for: [0x01, 0x0D]), [0x7F, 0x01, 0x31])
        XCTAssertNil(ObdOnUds.classicResponse([0x7F, 0x19, 0x31], for: [0x01, 0x0D]))
        // Calibration ids get their count back.
        let calid = [UInt8](repeating: 0x41, count: 32)
        XCTAssertEqual(try OBD.calibrationIDs(try XCTUnwrap(ObdOnUds.classicResponse([0x62, 0xF8, 0x04] + calid, for: [0x09, 0x04]))).count, 2)
    }

    /// The trace quoted in the package: 59 42 33 5C 1E 04 | 02 20 3D 00 2F -> P203D-00.
    func testFaultRecords() throws {
        let trace: [UInt8] = [0x59, 0x42, 0x33, 0x5C, 0x1E, 0x04, 0x02, 0x20, 0x3D, 0x00, 0x2F]
        let records = try XCTUnwrap(ObdOnUds.dtcsByStatus(trace))
        XCTAssertEqual(records.map(\.fullCode), ["P203D-00"])
        XCTAssertEqual(records.first?.severity, 0x02)
        XCTAssertEqual(ObdOnUds.classicResponse(trace, for: [0x07]), [0x47, 0x01, 0x20, 0x3D])
        // Post-filter by the status byte: a record that is pending only is not a confirmed code, whatever
        // the ECU made of the mask; the same code with two failure types is one code.
        let mixed: [UInt8] = [0x59, 0x42, 0x33, 0xFF, 0x1E, 0x04,
                              0x02, 0x01, 0x71, 0x00, 0x04,    // pending only
                              0x02, 0x03, 0x00, 0x00, 0x08,    // confirmed
                              0x02, 0x03, 0x00, 0x11, 0x0C]    // confirmed + pending, other failure type
        XCTAssertEqual(ObdOnUds.classicResponse(mixed, for: [0x03]), [0x43, 0x01, 0x03, 0x00])
        XCTAssertEqual(ObdOnUds.classicResponse(mixed, for: [0x07]), [0x47, 0x02, 0x01, 0x71, 0x03, 0x00])
        XCTAssertEqual(try OBD.dtcs([0x43, 0x01, 0x03, 0x00], kind: .stored), ["P0300"])
        // No codes.
        XCTAssertEqual(ObdOnUds.classicResponse([0x59, 0x42, 0x33, 0xFF, 0x1E, 0x04], for: [0x03]), [0x43, 0x00])
        // Permanent: four-byte records only (SAE J1979-2); a five-byte reading is not guessed at.
        XCTAssertEqual(ObdOnUds.permanentDTCs([0x59, 0x55, 0x33, 0xFF, 0x04, 0x04, 0x20, 0x00, 0x08, 0x01, 0x71, 0x00, 0x08])?.map(\.code), ["P0420", "P0171"])
        XCTAssertNotEqual(ObdOnUds.permanentDTCs([0x59, 0x55, 0x33, 0xFF, 0x04, 0x02, 0x04, 0x20, 0x00, 0x08])?.map(\.code), ["P0420"])
        XCTAssertEqual(ObdOnUds.classicResponse([0x59, 0x55, 0x33, 0xFF, 0x04], for: [0x0A]), [0x4A, 0x00])
        XCTAssertNil(ObdOnUds.dtcsByStatus([0x59, 0x02, 0xFF]))
    }

    // MARK: - A protocol chosen by hand

    /// The chosen protocol is tried alone: no automatic search, no sweep over the others.
    func testAChosenProtocolIsTriedAlone() async throws {
        let car = Car(pack)
        car.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        car.answers["auto 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        car.dpn = "A6"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols, chosen: "8")
        XCTAssertEqual(found, ProtocolDetect.Result(protocolID: "8", dialect: .classic, automatic: false))
        XCTAssertEqual(car.asked, ["8 0100"])
        XCTAssertEqual(car.atLog, ["ATTP8"])

        // Nothing there: an honest failure, and the other protocols are not tried behind the person's back.
        let quiet = Car(pack)
        quiet.answers["6 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        do {
            _ = try await ProtocolDetect.run(quiet.link, protocols: pack.elmProtocols, chosen: "3")
            XCTFail("a protocol that does not answer was taken")
        } catch ProtocolDetect.Failure.nothingAnswered {}
        XCTAssertEqual(quiet.asked, ["3 0100"])
        XCTAssertEqual(quiet.atLog, ["ATTP3", "ATSP0"])
    }

    // MARK: - Remembered protocol, search retries

    /// The remembered protocol is tried first, with one request, and taken when it answers: no search.
    func testTheRememberedProtocolIsTriedFirst() async throws {
        let car = Car(pack)
        car.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols, remembered: "8")
        XCTAssertEqual(found, ProtocolDetect.Result(protocolID: "8", dialect: .classic, automatic: false))
        XCTAssertTrue(found.remembered)
        XCTAssertEqual(car.asked, ["8 0100"])
        XCTAssertEqual(car.atLog, ["ATTP8"])

        // An OBD-on-UDS car is recognised on it too.
        let uds = Car(pack)
        uds.answers["6 0100"] = "NO DATA\r\r>"
        uds.answers["6 22F810"] = "7E8 04 62 F8 10 01\r\r>"
        let onUds = try await ProtocolDetect.run(uds.link, protocols: pack.elmProtocols, remembered: "6")
        XCTAssertEqual(onUds.dialect, .obdOnUds)
        XCTAssertEqual(onUds.responders, ["7E8"])
        XCTAssertTrue(onUds.remembered)
    }

    /// Another car on the same adapter: the remembered protocol is silent, the adapter goes back to
    /// automatic and the search runs as if nothing had been remembered.
    func testARememberedProtocolThatDoesNotAnswerFallsBackToTheFullSearch() async throws {
        let car = Car(pack)
        car.answers["auto 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        car.dpn = "A6"
        let found = try await ProtocolDetect.run(car.link, protocols: pack.elmProtocols, remembered: "3")
        XCTAssertEqual(found, ProtocolDetect.Result(protocolID: "6", dialect: .classic, automatic: true))
        XCTAssertFalse(found.remembered)
        XCTAssertEqual(car.asked, ["3 0100", "auto 0100"])
        XCTAssertEqual(Array(car.atLog.prefix(2)), ["ATTP3", "ATSP0"])

        // The person's choice wins over the memory; a number that is not on the ladder is no memory.
        let chosen = Car(pack)
        chosen.answers["8 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        _ = try await ProtocolDetect.run(chosen.link, protocols: pack.elmProtocols, chosen: "8", remembered: "3")
        XCTAssertEqual(chosen.asked, ["8 0100"])
        let junk = Car(pack)
        junk.answers["auto 0100"] = "7E8 06 41 00 BE 1F A8 13\r\r>"
        junk.dpn = "A6"
        _ = try await ProtocolDetect.run(junk.link, protocols: pack.elmProtocols, remembered: "C")
        XCTAssertEqual(junk.asked, ["auto 0100"])
    }

    /// UNABLE TO CONNECT with no bus anywhere (the ignition still coming on): after the sweep the automatic
    /// search is run once more, after a pause. Bounded, and any other outcome is not searched again.
    func testTheAutomaticSearchIsRepeatedOnceAfterASweepThatSawNoBus() async throws {
        let car = Car(pack)
        car.turns["auto 0100"] = ["UNABLE TO CONNECT\r\r>", "7E8 06 41 00 BE 1F A8 13\r\r>"]
        car.dpn = "0"
        var pauses: [TimeInterval] = []
        var link = car.link
        link.pause = { pauses.append($0); car.dpn = "A6" }   // the ignition comes on during the pause
        let found = try await ProtocolDetect.run(link, protocols: pack.elmProtocols, searchAttempts: ProtocolDetect.searchAttempts)
        XCTAssertEqual(found, ProtocolDetect.Result(protocolID: "6", dialect: .classic, automatic: true))
        XCTAssertEqual(car.asked.filter { $0 == "auto 0100" }.count, 2)
        XCTAssertEqual(car.asked.first, "auto 0100")
        XCTAssertEqual(car.asked.last, "auto 0100", "the second search comes after the sweep")
        XCTAssertEqual(car.asked.count, 2 + ProtocolDetect.ladder.count, "one sweep between the two searches")
        XCTAssertEqual(pauses, [ProtocolDetect.searchRetryPause])

        // Never more than the bound, whatever is asked for: two searches, one sweep, an honest failure.
        XCTAssertEqual(ProtocolDetect.searchAttempts, 2)
        let dead = Car(pack)
        var deadLink = dead.link
        var deadPauses = 0
        deadLink.pause = { _ in deadPauses += 1 }
        do {
            _ = try await ProtocolDetect.run(deadLink, protocols: pack.elmProtocols, searchAttempts: ProtocolDetect.searchAttempts)
            XCTFail("nothing answered")
        } catch ProtocolDetect.Failure.nothingAnswered(let sawBus) { XCTAssertFalse(sawBus) }
        XCTAssertEqual(dead.asked.filter { $0 == "auto 0100" }.count, 2)
        XCTAssertEqual(dead.atLog.filter { $0.hasPrefix("ATTP") }.count, ProtocolDetect.ladder.count, "one sweep, not two")
        XCTAssertEqual(deadPauses, 1)
        XCTAssertEqual(dead.atLog.last, "ATSP0", "the adapter is left searching by itself")

        // NO DATA is an answer about the bus, not "try again".
        let quiet = Car(pack)
        quiet.answers["auto 0100"] = "NO DATA\r\r>"
        var quietLink = quiet.link
        quietLink.pause = { _ in XCTFail("no pause without UNABLE TO CONNECT") }
        _ = try? await ProtocolDetect.run(quietLink, protocols: pack.elmProtocols, searchAttempts: 3)
        XCTAssertEqual(quiet.asked.filter { $0 == "auto 0100" }.count, 1)
    }

    /// A car that speaks only OBD on UDS ends the adapter's search in UNABLE TO CONNECT every time. The
    /// sweep finds it; its first connect pays for one search, with no pause and no repeat.
    func testAnObdOnUdsCarIsNotSearchedTwice() async throws {
        let car = Car(pack)
        car.answers["6 0100"] = "NO DATA\r\r>"
        car.answers["6 22F810"] = "7E8 04 62 F8 10 01\r\r>"
        var link = car.link
        link.pause = { _ in XCTFail("no pause on the way to an OBD-on-UDS car") }
        let found = try await ProtocolDetect.run(link, protocols: pack.elmProtocols, searchAttempts: ProtocolDetect.searchAttempts)
        XCTAssertEqual(found, .init(protocolID: "6", dialect: .obdOnUds, automatic: false))
        XCTAssertEqual(car.asked, ["auto 0100", "6 0100", "6 22F810"])

        // A live bus with no OBD ECU on it: the search said UNABLE TO CONNECT, the sweep saw the bus —
        // the ignition is on, so waiting and searching again would only make the failure slower.
        let quiet = Car(pack)
        quiet.answers["6 0100"] = "NO DATA\r\r>"
        var quietLink = quiet.link
        quietLink.pause = { _ in XCTFail("no pause when the sweep saw a bus") }
        do {
            _ = try await ProtocolDetect.run(quietLink, protocols: pack.elmProtocols, searchAttempts: ProtocolDetect.searchAttempts)
            XCTFail("nothing answered")
        } catch ProtocolDetect.Failure.nothingAnswered(let sawBus) { XCTAssertTrue(sawBus) }
        XCTAssertEqual(quiet.asked.filter { $0 == "auto 0100" }.count, 1)
    }

    func testProtocolMemoryPicksTheLastSessionOfThisAdapter() {
        func identity(_ ble: String, _ proto: String?) -> String {
            var d = ["ble_id": ble, "transport": "BLE"]
            if let proto { d["protocol_id"] = proto }
            return String(data: try! JSONSerialization.data(withJSONObject: d), encoding: .utf8)!
        }
        let sessions: [(vehicleID: String, identity: String?)] = [
            ("car-b", identity("OTHER", "3")), ("car-a", identity("MINE", "6")), ("car-c", identity("MINE", "8")), ("car-d", nil),
        ]
        XCTAssertEqual(ProtocolMemory.pick(sessions: sessions, adapter: ["ble_id": "MINE"]),
                       ProtocolMemory.Remembered(vehicleID: "car-a", protocolID: "6"), "the newest session of this adapter")
        XCTAssertEqual(ProtocolMemory.pick(sessions: sessions, adapter: ["ble_id": "OTHER"])?.protocolID, "3")
        XCTAssertNil(ProtocolMemory.pick(sessions: sessions, adapter: ["ble_id": "NEW"]))
        XCTAssertNil(ProtocolMemory.pick(sessions: sessions, adapter: ["transport": "scripted"]), "an adapter with no identity has no memory")
        XCTAssertNil(ProtocolMemory.pick(sessions: [("car-a", identity("MINE", nil))] + sessions, adapter: ["ble_id": "MINE"]),
                     "the newest session decides, and it found no protocol")
        XCTAssertEqual(ProtocolMemory.adapterKey(["host": "192.168.0.10", "port": "35000"]), "tcp:192.168.0.10:35000")

        let remembered = ProtocolMemory.Remembered(vehicleID: "car-a", protocolID: "6")
        XCTAssertTrue(ProtocolMemory.otherVehicle(remembered, hit: true, vehicleID: "car-b"))
        XCTAssertFalse(ProtocolMemory.otherVehicle(remembered, hit: true, vehicleID: "car-a"))
        XCTAssertFalse(ProtocolMemory.otherVehicle(remembered, hit: false, vehicleID: "car-b"), "found by the search: no shortcut to explain")
        XCTAssertFalse(ProtocolMemory.otherVehicle(nil, hit: true, vehicleID: "car-b"))
    }

    func testOnlyALadderProtocolCanBeChosen() {
        XCTAssertNil(ProtocolDetect.chosen(nil))
        XCTAssertNil(ProtocolDetect.chosen("auto"))
        XCTAssertNil(ProtocolDetect.chosen("0"))
        XCTAssertNil(ProtocolDetect.chosen("A"), "user CAN protocols are not offered")
        XCTAssertEqual(ProtocolDetect.chosen("6"), "6")
        for id in ProtocolDetect.ladder { XCTAssertEqual(ProtocolDetect.chosen(id), id) }
    }

}
