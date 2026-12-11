/// When to ask for an App Store rating — and, mostly, when not to.
///
/// Ratings are a fifth of how a listing is judged and this app has none, which is a reason to ask once,
/// not a reason to nag. iOS shows the sheet at most three times a year and silently swallows the rest, so
/// an ask spent on someone whose session just failed is an ask wasted and a person annoyed.
///
/// The rules live here, in one place, so they can be read and tested rather than guessed at from the view:
/// - never while a car is connected, and never after a session that failed;
/// - only after a session that worked — long enough, with readings actually coming back;
/// - not on the first or second such session: someone who has used the app three times has an opinion;
/// - at most once per app version, and never twice inside four months.
///
/// Pure decisions are `sessionQualifies` and `shouldAsk`; everything else is the same thing reading and
/// writing `UserDefaults`.
import Foundation

enum ReviewPrompt {
    static let sessionsKey = "reviewGoodSessions"
    static let askedAtKey = "reviewAskedAt"
    static let askedVersionKey = "reviewAskedVersion"

    /// A session shorter than this read almost nothing, whatever it says on screen.
    static let minimumSpan: TimeInterval = 60
    /// Roughly ten seconds of polling at the slowest tier. Below it the link was there but unusable.
    static let minimumSamples = 120
    /// The third good session, not the first: a first impression is not an opinion.
    static let sessionsBeforeAsking = 3
    static let quietPeriod: TimeInterval = 120 * 24 * 3600

    /// Whether the session that just ended is one worth being asked about.
    static func sessionQualifies(span: TimeInterval, samples: Int, failed: Bool) -> Bool {
        !failed && span >= minimumSpan && samples >= minimumSamples
    }

    /// Whether to put the sheet up now, given what has happened before.
    static func shouldAsk(goodSessions: Int, askedAt: Date?, askedVersion: String?,
                          version: String, now: Date) -> Bool {
        guard goodSessions >= sessionsBeforeAsking else { return false }
        guard askedVersion != version else { return false }
        if let askedAt, now.timeIntervalSince(askedAt) < quietPeriod { return false }
        return true
    }

    // MARK: - Stored state

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Counts a finished session. Called on every end, including the ones that do not qualify, because
    /// what makes a session count is decided in one place and not at the call site.
    static func record(span: TimeInterval, samples: Int, failed: Bool,
                       defaults: UserDefaults = .standard) {
        guard sessionQualifies(span: span, samples: samples, failed: failed) else { return }
        defaults.set(defaults.integer(forKey: sessionsKey) + 1, forKey: sessionsKey)
    }

    static func pending(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        let at = defaults.object(forKey: askedAtKey) as? Double
        return shouldAsk(goodSessions: defaults.integer(forKey: sessionsKey),
                         askedAt: at.map { Date(timeIntervalSince1970: $0) },
                         askedVersion: defaults.string(forKey: askedVersionKey),
                         version: version, now: now)
    }

    /// Written before the sheet is requested, not after: iOS may decide not to show it, and an ask it
    /// swallowed must still count, or the next launch asks again and the one after that.
    static func asked(now: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(now.timeIntervalSince1970, forKey: askedAtKey)
        defaults.set(version, forKey: askedVersionKey)
    }
}
