import XCTest
@testable import OpenCar

/// Findings F7 and F8 of the Audi A3 8Y sessions of 2026-12-11: a petrol car with cards for diesel
/// aftertreatment values, and commanded lambda standing at 2.0 on every lift-off.
final class LiveCardsTests: XCTestCase {
    private func wait(_ seconds: TimeInterval, _ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    private func keys(ofPID pid: UInt8) -> [String] { Signals.pollable.filter { $0.pid == pid }.map(\.key) }

    func testWhatAFuelTypeSaysAboutTheEngine() {
        _ = TestData.package
        XCTAssertEqual(LiveCards.engine(.gasoline), .spark)
        XCTAssertEqual(LiveCards.engine(.hybridGasoline), .spark)
        XCTAssertEqual(LiveCards.engine(.cng), .spark)
        XCTAssertEqual(LiveCards.engine(.diesel), .compression)
        XCTAssertEqual(LiveCards.engine(.hybridDiesel), .compression)
        // Not certain, so nothing is hidden: not reported, dual fuel with diesel, unknown.
        for fuel: FuelType? in [nil, .notAvailable, .bifuelDiesel, .bifuelDieselCurrent, .dualFuelDieselCNG, .hybridElectricAndCombustion, .kerosene] {
            XCTAssertNil(LiveCards.engine(fuel), "\(String(describing: fuel))")
            XCTAssertEqual(LiveCards.hidden(keys: Signals.pollable.map(\.key), fuel: fuel), [], "\(String(describing: fuel))")
        }
    }

    func testAPetrolCarGetsNoDieselCardsAndTheOtherWayRound() throws {
        _ = TestData.package
        let dpf = keys(ofPID: 0x8B)          // diesel aftertreatment: particulate filter regeneration
        XCTAssertFalse(dpf.isEmpty)
        let spark = keys(ofPID: 0x0E) + keys(ofPID: 0x56)   // ignition timing, second-sensor long-term trim
        let common = ["rpm", "vehicle_speed", "coolant_temp", Signals.lambdaKey]
        let all = dpf + spark + common

        // What that car announced, as a petrol car: the diesel aftertreatment values and nothing else.
        let announced = Signals.pollable.filter { s in s.pid.map { AudiLikeCar.enginePIDs.contains($0) } ?? false }.map(\.key)
        XCTAssertEqual(LiveCards.hidden(keys: announced, fuel: .gasoline), Set(dpf))
        XCTAssertEqual(LiveCards.hidden(keys: all, fuel: .gasoline), Set(dpf))
        XCTAssertEqual(LiveCards.hidden(keys: all, fuel: .diesel), Set(spark))
        XCTAssertEqual(LiveCards.hidden(keys: all, fuel: .electric), Set(dpf + spark), "no engine: neither kind")
        for key in common { XCTAssertNil(LiveCards.kind(ofKey: key), key) }
        XCTAssertEqual(LiveCards.kind(ofKey: dpf[0]), .compression)
        XCTAssertEqual(LiveCards.kind(ofKey: spark[0]), .spark)
        XCTAssertNil(LiveCards.kind(ofKey: "not a signal"))
    }

    func testLambdaAtTheTopOfItsRangeIsLabelled() throws {
        _ = TestData.package
        let lambda = try XCTUnwrap(Signals.pollable.first { $0.key == Signals.lambdaKey })
        XCTAssertEqual(lambda.pid, 0x44)
        XCTAssertEqual(Signals.rangeNote(lambda, data: [0xFF, 0xFF]), String(localized: "LAMBDA_FUEL_CUT"))
        XCTAssertNil(Signals.rangeNote(lambda, data: [0xFF, 0xFE]), "1.99994 is a number like any other")
        XCTAssertNil(Signals.rangeNote(lambda, data: [0x80, 0x00]))
        XCTAssertNil(Signals.rangeNote(lambda, data: [0xFF]))
        let rpm = try XCTUnwrap(Signals.pollable.first { $0.key == "rpm" })
        XCTAssertNil(Signals.rangeNote(rpm, data: [0xFF, 0xFF]), "only lambda")

        let value = try Signals.decode(lambda, [0x41, 0x44, 0xFF, 0xFF])
        XCTAssertEqual(value, 2.0, accuracy: 0.0001)
        let reading = Reading(key: lambda.key, name: lambda.name, value: value, unit: lambda.unit, ecu: "7E8", at: Date())
        let noted = VehicleSession.noted(reading, lambda, [0x41, 0x44, 0xFF, 0xFF])
        XCTAssertEqual(noted.label, "2 · " + String(localized: "LAMBDA_FUEL_CUT"))
        XCTAssertEqual(noted.value, value, "the number is kept")
        XCTAssertNil(VehicleSession.noted(reading, lambda, [0x41, 0x44, 0x80, 0x00]).label)
        for lang in ["en", "tr"] {
            let strings = try String(contentsOf: TestData.sourceRoot.appendingPathComponent("OpenCar/\(lang).lproj/Localizable.strings"), encoding: .utf8)
            for key in ["LAMBDA_FUEL_CUT", "LIVE_OTHER_ENGINE_HIDDEN", "DTC_MODULE_MANUFACTURER"] {
                XCTAssertTrue(strings.contains("\"\(key)\" = "), "\(lang): \(key)")
            }
        }
    }

    /// The session of the Audi-like car: every announced value is read and kept; the cards leave out the
    /// diesel ones; lambda at fuel cut says so.
    @MainActor
    func testTheCardsOfThatCar() async throws {
        _ = TestData.package
        let car = AudiLikeCar()
        car.lambdaRaw = [0xFF, 0xFF]
        let session = VehicleSession()
        session.persists = false
        session.start(stream: car.stream, what: "scripted Audi-like car", minInterval: 0)
        await wait(30, "the session to go live") { session.isLive || { if case .failed = session.phase { return true }; return false }() }
        guard session.isLive else { return XCTFail("the session did not go live: \(session.phase)") }
        XCTAssertEqual(session.vehicleFacts.fuelType, .gasoline)
        let dpf = keys(ofPID: 0x8B)
        await wait(30, "the diesel values and lambda to be read") {
            dpf.allSatisfy { key in session.readings.contains { $0.key == key } } && session.readings.contains { $0.key == Signals.lambdaKey }
        }
        let cards = session.cardReadings.map(\.key)
        for key in dpf {
            XCTAssertTrue(session.readings.contains { $0.key == key }, "\(key) is read (and so recorded)")
            XCTAssertFalse(cards.contains(key), "\(key) has no card")
        }
        XCTAssertEqual(session.readings.count - cards.count, dpf.count)
        XCTAssertTrue(cards.contains("rpm"))
        XCTAssertTrue(cards.contains(keys(ofPID: 0x0E)[0]), "ignition timing belongs to a petrol engine")
        let lambda = try XCTUnwrap(session.readings.first { $0.key == Signals.lambdaKey })
        XCTAssertEqual(lambda.value, 2.0, accuracy: 0.0001)
        XCTAssertEqual(lambda.label, "2 · " + String(localized: "LAMBDA_FUEL_CUT"))
        session.disconnect()
    }
}
