import Foundation

/// A recording that goes on after a short loss of the link, and what a locked phone does to each link.
///
/// With app 1.3 a drive recording ended the moment the phone locked or the adapter dropped for a second,
/// and the next connect began a new session. Now:
///
/// - Bluetooth LE: the app declares the `bluetooth-central` background mode. iOS keeps delivering the
///   adapter's notifications while the screen is locked, and the poll is a chain of request → answer →
///   next request in which every step is started by the answer to the one before, so it goes on for as
///   long as answers arrive. (iOS may still end a background app: under memory pressure, or when the user
///   swipes it away. Then the recording ends with what was read.)
/// - Wi-Fi: iOS closes the socket of an app that is not on screen, and nothing an app declares changes
///   that. The session is kept open while the phone is locked and goes on when the app is back, within
///   `pauseWindow`.
/// - Any link that drops: the app reconnects by itself for `window` seconds and, when the same vehicle
///   answers, continues the same session.
/// - Bluetooth LE that drops while the app is not on screen (the person got out at a petrol station with
///   the phone in the pocket): a suspended app cannot retry, so iOS is asked to reconnect and wakes the app
///   when the adapter is back in range. That wait lasts up to `backgroundWindow`, and so does the wait for
///   the ignition once the adapter is there. Opening the app starts the short `window` afresh.
enum SessionResume {
    struct Policy: Equatable {
        /// How long after the link was lost a reconnect is still tried.
        var window: TimeInterval = 90
        /// Seconds before each attempt; the last one repeats.
        var delays: [TimeInterval] = [1, 2, 3, 5, 8]
        /// How long a session paused by the lock screen (Wi-Fi) may be continued when the app is back.
        var pauseWindow: TimeInterval = 300
        /// How long after the link was lost the session may still go on, when the app waits in the background.
        var backgroundWindow: TimeInterval = 4 * 3600
        /// The longest pause between two attempts in the background. iOS suspends an app there about ten
        /// seconds after the last Bluetooth event, and a pause longer than that would never end.
        var backgroundDelay: TimeInterval = 2

        /// Whether the link has been gone for too long to call what comes next the same session.
        func isOver(lostFor seconds: TimeInterval) -> Bool { seconds < 0 || seconds > max(window, backgroundWindow) }

        /// As `delay(attempt:elapsed:)`, for a link that can wait in the background while the app does.
        func backgroundDelay(attempt: Int, lostFor seconds: TimeInterval) -> TimeInterval? {
            guard !delays.isEmpty, !isOver(lostFor: seconds) else { return nil }
            return min(delays[min(max(0, attempt), delays.count - 1)], backgroundDelay)
        }

        /// The wait before attempt `attempt` (0-based), nil when the window is over.
        func delay(attempt: Int, elapsed: TimeInterval) -> TimeInterval? {
            guard !delays.isEmpty else { return nil }
            let wait = delays[min(max(0, attempt), delays.count - 1)]
            return elapsed + wait <= window ? wait : nil
        }

        /// Whether a session paused `seconds` ago is continued, or ended and a new one begun.
        func continues(pausedFor seconds: TimeInterval) -> Bool { seconds >= 0 && seconds <= pauseWindow }
    }

    enum Match: Equatable {
        /// The vehicle the session belongs to: go on.
        case same
        /// Another vehicle answers: the session ends, nothing of this one is written into it.
        case other
        /// Nothing to tell by yet (no VIN, no support bitmap: the ECUs are not answering): try again.
        case unknown
    }

    /// Whether the vehicle that answers after a reconnect is the one the session belongs to: by VIN where
    /// both were read, otherwise by what each ECU announced (`SupportMap`).
    static func match(vinBefore: String?, vinNow: String?, supportBefore: SupportMap, supportNow: SupportMap) -> Match {
        if let vinBefore, let vinNow { return vinBefore == vinNow ? .same : .other }
        if supportNow.isEmpty { return .unknown }
        // A VIN on one side only: the vehicle did not answer the VIN request this time (or last time);
        // the bitmaps decide, ECU by ECU. An ECU that was there before and is silent now says nothing
        // about which car this is: a BMW DME busy with itself answered "response pending" and then
        // nothing for a minute while the gearbox and brake units went on answering (2026-12-20), and the
        // session was ended as "another vehicle". Every ECU that answers now must have answered before,
        // announcing exactly what it announces now; one that is new, or announces something else, is
        // another car.
        for (ecu, ids) in supportNow.byECU where !ids.isEmpty {
            guard supportBefore.byECU[ecu] == ids else { return .other }
        }
        return .same
    }

    /// What locking the phone does to a live session.
    enum OnLock: Equatable {
        /// The link works in the background (Bluetooth LE): recording goes on.
        case continues
        /// The link is closed by iOS (Wi-Fi): the session is paused, and continued when the app is back.
        case pauses
    }

    static func onLock(linkRunsInBackground: Bool) -> OnLock { linkRunsInBackground ? .continues : .pauses }

    /// `UserDefaults` key: keep the screen on while a session records. On unless switched off.
    static let keepAwakeKey = "keep_awake_while_recording"
    static func keepsAwake(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: keepAwakeKey) as? Bool ?? true
    }
}
