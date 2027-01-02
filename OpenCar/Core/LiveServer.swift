import Foundation

/// Whether this process may talk to the live AutoMulti server.
///
/// Only the app itself may. On 2027-01-02 a test run sent 22 made-up sessions to the live database: sharing
/// had become on by default, so the sessions the tests record were queued and sent like anyone's. The tests
/// run in two ways, and both are kept off the server: hosted by the app in Xcode (XCTest is loaded), and
/// compiled with `swiftc` into a plain program (no app bundle, so no bundle identifier).
enum LiveServer {
    static let isReachable = allows(
        bundleID: Bundle.main.bundleIdentifier,
        environment: ProcessInfo.processInfo.environment,
        testsLoaded: NSClassFromString("XCTestCase") != nil)

    static func allows(bundleID: String?, environment: [String: String], testsLoaded: Bool) -> Bool {
        guard bundleID != nil, !testsLoaded else { return false }
        return !environment.keys.contains { $0.hasPrefix("XCTest") }
    }
}
