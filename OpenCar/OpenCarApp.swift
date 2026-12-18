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
    /// Keep the screen on while a session records. On unless the person switched it off (Profile).
    @AppStorage(SessionResume.keepAwakeKey) private var keepAwake = true

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                // A phone left alone locks itself after a minute, and a locked phone is a suspended app:
                // the recording stopped mid-drive and the adapter had to be pulled out of the socket to
                // come back. While the app is reading a vehicle it is an instrument being watched, not a
                // phone being idle, so the auto-lock is held off — and released the moment it stops, so
                // the app never keeps a screen awake it is not using. A setting, on by default: someone
                // recording a long drive over Bluetooth may rather let the screen go dark.
                .onChange(of: session.isRecording) { _, recording in
                    UIApplication.shared.isIdleTimerDisabled = recording && keepAwake
                }
                .onChange(of: keepAwake) { _, keep in
                    UIApplication.shared.isIdleTimerDisabled = session.isRecording && keep
                }
                // The screen can still be locked by hand. Over Bluetooth LE the recording goes on in the
                // background; a Wi-Fi link is closed by iOS, so that session is paused and carried on
                // when the app is back (`VehicleSession.enteredBackground`).
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { session.enteredBackground() }
                    if phase == .active {
                        session.becameActive()
                        // A send the suspension cut off goes out now, not at the next launch.
                        DataSharing.shared.flush(openSession: session.openSessionID)
                    }
                }
                // Sessions the person chose to share that could not be sent at the time. Does nothing
                // when sharing is off, because then there is no queue.
                .task { DataSharing.shared.flush(openSession: session.openSessionID) }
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
