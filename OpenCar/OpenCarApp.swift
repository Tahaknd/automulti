import SwiftUI

@main
struct OpenCarApp: App {
    @StateObject private var session = VehicleSession()

    init() {
        // Synchronously, before any view is built: views read the garage in their initial state.
        try? Database.shared.open()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                // No preferredColorScheme: the app follows the phone. The instrument's character is
                // the mono rule and the amber accent, not the darkness, and in daylight a dark-only
                // app is simply harder to read.
                .tint(Theme.signal)
        }
    }
}
