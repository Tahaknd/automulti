import XCTest
@testable import OpenCar

/// The rating sheet is the one place the app asks the person for something rather than the car, so the
/// rules about when it may do that are worth holding down.
final class ReviewPromptTests: XCTestCase {
    private let version = "1.4"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - What counts as a session that worked

    func testSessionMustBeLongEnoughAndProduceReadings() {
        XCTAssertTrue(ReviewPrompt.sessionQualifies(span: 90, samples: 400, failed: false))
        // Long enough, but the link gave almost nothing back.
        XCTAssertFalse(ReviewPrompt.sessionQualifies(span: 90, samples: 10, failed: false))
        // Plenty of samples, but over seconds: a connection that was made and dropped.
        XCTAssertFalse(ReviewPrompt.sessionQualifies(span: 5, samples: 400, failed: false))
    }

    func testAFailedSessionNeverCounts() {
        XCTAssertFalse(ReviewPrompt.sessionQualifies(span: 600, samples: 5000, failed: true),
                       "a session that ended in an error is not evidence the app worked")
    }

    func testBoundariesAreInclusive() {
        XCTAssertTrue(ReviewPrompt.sessionQualifies(span: ReviewPrompt.minimumSpan,
                                                    samples: ReviewPrompt.minimumSamples, failed: false))
        XCTAssertFalse(ReviewPrompt.sessionQualifies(span: ReviewPrompt.minimumSpan - 1,
                                                     samples: ReviewPrompt.minimumSamples, failed: false))
    }

    // MARK: - When it may ask

    func testNotBeforeTheThirdGoodSession() {
        for count in 0..<ReviewPrompt.sessionsBeforeAsking {
            XCTAssertFalse(ask(goodSessions: count), "asked after \(count) good session(s)")
        }
        XCTAssertTrue(ask(goodSessions: ReviewPrompt.sessionsBeforeAsking))
    }

    func testNeverTwiceForTheSameVersion() {
        XCTAssertFalse(ask(goodSessions: 20, askedVersion: version))
        XCTAssertTrue(ask(goodSessions: 20, askedVersion: "1.3",
                          askedAt: now.addingTimeInterval(-ReviewPrompt.quietPeriod - 1)),
                      "a new version may ask again, once the quiet period has passed")
    }

    func testNotTwiceInsideTheQuietPeriod() {
        // A new version on its own is not enough: four months have to have passed as well.
        XCTAssertFalse(ask(goodSessions: 20, askedVersion: "1.3",
                           askedAt: now.addingTimeInterval(-ReviewPrompt.quietPeriod + 60)))
        XCTAssertTrue(ask(goodSessions: 20, askedVersion: "1.3",
                          askedAt: now.addingTimeInterval(-ReviewPrompt.quietPeriod - 60)))
    }

    func testFirstAskNeedsNoHistory() {
        XCTAssertTrue(ask(goodSessions: 3, askedVersion: nil, askedAt: nil))
    }

    // MARK: - Stored state

    func testOnlyQualifyingSessionsAreCounted() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "review-prompt-test"))
        d.removePersistentDomain(forName: "review-prompt-test")
        ReviewPrompt.record(span: 5, samples: 10, failed: false, defaults: d)
        ReviewPrompt.record(span: 600, samples: 900, failed: true, defaults: d)
        XCTAssertEqual(d.integer(forKey: ReviewPrompt.sessionsKey), 0)
        ReviewPrompt.record(span: 600, samples: 900, failed: false, defaults: d)
        XCTAssertEqual(d.integer(forKey: ReviewPrompt.sessionsKey), 1)
        d.removePersistentDomain(forName: "review-prompt-test")
    }

    func testAskingIsRecordedEvenIfTheSheetNeverShows() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "review-prompt-test-2"))
        d.removePersistentDomain(forName: "review-prompt-test-2")
        for _ in 0..<ReviewPrompt.sessionsBeforeAsking {
            ReviewPrompt.record(span: 600, samples: 900, failed: false, defaults: d)
        }
        XCTAssertTrue(ReviewPrompt.pending(now: now, defaults: d))
        ReviewPrompt.asked(now: now, defaults: d)
        XCTAssertFalse(ReviewPrompt.pending(now: now, defaults: d),
                       "iOS may swallow the sheet; the ask still counts, or every launch asks again")
        d.removePersistentDomain(forName: "review-prompt-test-2")
    }

    // MARK: -

    private func ask(goodSessions: Int, askedVersion: String? = nil, askedAt: Date? = nil) -> Bool {
        ReviewPrompt.shouldAsk(goodSessions: goodSessions, askedAt: askedAt,
                               askedVersion: askedVersion, version: version, now: now)
    }
}
