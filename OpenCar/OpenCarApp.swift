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
                .preferredColorScheme(.dark)
                .tint(Theme.signal)
        }
    }
}
