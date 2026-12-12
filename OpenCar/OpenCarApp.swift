import SwiftUI
import UIKit

@main
struct OpenCarApp: App {
    @StateObject private var session = VehicleSession()

    init() {
        // Synchronously, before any view is built: views read the garage in their initial state.
        try? Database.shared.open()
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                // A phone left alone locks itself after a minute, and a locked phone is a suspended app:
                // the recording stopped mid-drive and the adapter had to be pulled out of the socket to
                // come back. While the app is reading a vehicle it is an instrument being watched, not a
                // phone being idle, so the auto-lock is held off — and released the moment it stops, so
                // the app never keeps a screen awake it is not using.
                .onChange(of: session.isLive) { _, live in
                    UIApplication.shared.isIdleTimerDisabled = live
                }
                // The screen can still be locked by hand, and then iOS suspends us whatever we asked for.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { session.suspend() }
                    // A send the suspension cut off goes out now, not at the next launch.
                    if phase == .active { DataSharing.shared.flush() }
                }
                // Sessions the person chose to share that could not be sent at the time. Does nothing
                // when sharing is off, because then there is no queue.
                .task { DataSharing.shared.flush() }
                // The fault-code titles are a large file: parsed now, in the background, not in the
                // middle of drawing the first list of codes.
                .task { DTCTitleStore.shared.warm() }
                // No preferredColorScheme: the app follows the phone. The instrument's character is
                // the mono rule and the amber accent, not the darkness, and in daylight a dark-only
                // app is simply harder to read.
                .tint(Theme.signal)
        }
    }
}
