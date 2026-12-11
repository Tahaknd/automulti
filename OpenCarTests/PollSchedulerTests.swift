import XCTest
@testable import OpenCar

final class PollSchedulerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func scheduler(core: Int, tail: Int, budget: Int = 1) -> PollScheduler {
        var entries: [PollScheduler.Entry] = []
        for i in 0..<core { entries.append(.init(request: [0x01, UInt8(i)], interval: 0.5, longTail: false)) }
        for i in 0..<tail { entries.append(.init(request: [0x01, UInt8(0x80 + i)], interval: 10, longTail: true)) }
        return PollScheduler(entries: entries, longTailBudget: budget)
    }

    /// The first pass after connecting sends every core request and one long-tail request, not all 45.
    func testFirstPassDoesNotSendTheWholeLongTail() {
        var s = scheduler(core: 4, tail: 45)
        let first = s.nextPass(at: t0)
        XCTAssertEqual(first.count, 5)
        XCTAssertEqual(Array(first.prefix(4)), [[0x01, 0], [0x01, 1], [0x01, 2], [0x01, 3]])
        XCTAssertEqual(first.last, [0x01, 0x80])
    }

    /// Core requests keep their interval whatever the long tail is doing; the long tail takes one slot a pass.
    func testCoreCadenceIsNotStretchedByTheLongTail() {
        var s = scheduler(core: 4, tail: 45)
        var corePerPass: [Int] = []
        var tailSeen: [[UInt8]] = []
        for pass in 0..<50 {
            let requests = s.nextPass(at: t0.addingTimeInterval(Double(pass) * 0.5))
            corePerPass.append(requests.filter { $0[1] < 0x80 }.count)
            let tail = requests.filter { $0[1] >= 0x80 }
            XCTAssertLessThanOrEqual(tail.count, 1)
            tailSeen += tail
        }
        XCTAssertTrue(corePerPass.allSatisfy { $0 == 4 }, "every core request, every pass")
        // Round-robin: all 45 were asked once within 45 passes, in order, before any is asked again.
        XCTAssertEqual(Array(tailSeen.prefix(45)).map { $0[1] }, (0..<45).map { UInt8(0x80 + $0) })
    }

    func testNothingIsDueBeforeItsInterval() {
        var s = scheduler(core: 2, tail: 1)
        XCTAssertEqual(s.nextPass(at: t0).count, 3)
        XCTAssertEqual(s.nextPass(at: t0.addingTimeInterval(0.1)), [])
        XCTAssertEqual(s.nextPass(at: t0.addingTimeInterval(0.5)).count, 2, "core is due, the long tail is not")
        XCTAssertEqual(s.nextPass(at: t0.addingTimeInterval(10)).count, 3)
    }

    /// A request counts as asked when handed out, so one that fails is not retried on the very next pass.
    func testARequestIsMarkedWhenSentNotWhenAnswered() {
        var s = scheduler(core: 1, tail: 0)
        XCTAssertEqual(s.nextPass(at: t0), [[0x01, 0]])
        s.missed([0x01, 0])
        XCTAssertEqual(s.nextPass(at: t0.addingTimeInterval(0.05)), [])
        XCTAssertEqual(s.nextPass(at: t0.addingTimeInterval(0.5)), [[0x01, 0]])
    }

    /// Announced but silent: after three misses in a row it is asked at ten times its interval, and goes
    /// back to its own interval the moment it answers.
    func testASilentRequestBacksOffAndRecovers() {
        var s = scheduler(core: 1, tail: 0)
        let request: [UInt8] = [0x01, 0]
        var now = t0
        for _ in 0..<3 {
            XCTAssertEqual(s.nextPass(at: now), [request])
            s.missed(request)
            now = now.addingTimeInterval(0.5)
        }
        XCTAssertEqual(s.misses(request), 3)
        XCTAssertEqual(s.nextPass(at: now), [], "0.5 s after the third miss it is not asked again")
        XCTAssertEqual(s.nextPass(at: now.addingTimeInterval(3)), [])
        now = now.addingTimeInterval(4.5)   // 5 s after it was last sent
        XCTAssertEqual(s.nextPass(at: now), [request])
        s.answered(request)
        XCTAssertEqual(s.misses(request), 0)
        XCTAssertEqual(s.nextPass(at: now.addingTimeInterval(0.5)), [request])
    }

    func testBudgetAndDuplicates() {
        var two = scheduler(core: 0, tail: 5, budget: 2)
        XCTAssertEqual(two.nextPass(at: t0).count, 2)
        XCTAssertEqual(two.nextPass(at: t0).map { $0[1] }, [0x82, 0x83])
        var none = scheduler(core: 1, tail: 5, budget: 0)
        XCTAssertEqual(none.nextPass(at: t0), [[0x01, 0]])
        let dup = PollScheduler(entries: [.init(request: [1, 2], interval: 1, longTail: false),
                                          .init(request: [1, 2], interval: 9, longTail: true)])
        XCTAssertEqual(dup.entries.count, 1)
    }

    /// The registry itself: the package-added PIDs are the long tail and the hand-written ones are not.
    func testThePackageAddedSignalsAreTheLongTail() {
        _ = TestData.package
        let builtinPids = Set(Signals.builtin.compactMap(\.pid))
        XCTAssertFalse(Signals.packOnly.isEmpty)
        XCTAssertTrue(Signals.packOnly.allSatisfy { $0.pid.map { !builtinPids.contains($0) } ?? false })
    }

    /// Only the ECU's own "I do not have it" adds up to a drop, three times with no answer in between.
    /// Silence (the ignition off) makes a request asked less often and never drops it.
    func testOnlyRefusalsDropARequestAndSilenceOnlySlowsIt() {
        let entry = PollScheduler.Entry(request: [0x01, 0x0C], interval: 1, longTail: false)
        var s = PollScheduler(entries: [entry])
        for _ in 0..<50 { s.missed([0x01, 0x0C]) }
        XCTAssertFalse(s.isDropped([0x01, 0x0C]), "fifty silences are not a refusal")
        XCTAssertEqual(s.effectiveInterval(entry), 10, "asked less often meanwhile")
        XCTAssertFalse(s.refused([0x01, 0x0C]))
        XCTAssertFalse(s.refused([0x01, 0x0C]))
        XCTAssertFalse(s.isDropped([0x01, 0x0C]), "two refusals and any number of silences: still asked")
        s.answered([0x01, 0x0C])
        XCTAssertEqual(s.refusals([0x01, 0x0C]), 0, "an answer starts the count again")
        XCTAssertEqual(s.effectiveInterval(entry), 1)
        XCTAssertFalse(s.refused([0x01, 0x0C]))
        XCTAssertFalse(s.refused([0x01, 0x0C]))
        XCTAssertTrue(s.refused([0x01, 0x0C]), "the third refusal in a row drops it")
        XCTAssertTrue(s.isDropped([0x01, 0x0C]))
        XCTAssertFalse(s.refused([0x01, 0x0C]), "dropped once")
        XCTAssertEqual(s.nextPass(at: Date()), [])
    }

    /// A dropped request is never due again, whatever its interval.
    func testADroppedRequestIsNotAskedAgain() {
        var scheduler = PollScheduler(entries: [
            .init(request: [0x01, 0x0C], interval: 0, longTail: false),
            .init(request: [0x01, 0x0D], interval: 0, longTail: false),
        ])
        let t0 = Date()
        XCTAssertEqual(scheduler.nextPass(at: t0), [[0x01, 0x0C], [0x01, 0x0D]])
        scheduler.drop([0x01, 0x0C])
        XCTAssertTrue(scheduler.isDropped([0x01, 0x0C]))
        XCTAssertEqual(scheduler.nextPass(at: t0.addingTimeInterval(3600)), [[0x01, 0x0D]])
    }
}
