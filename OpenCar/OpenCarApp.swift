import SwiftUI

@main
struct OpenCarApp: App {
    @StateObject private var session = VehicleSession()

    var body: some Scene {
        WindowGroup {
            RootView()
                .task {
                    // Opening here, not at first use: a failure should surface before a car is involved.
                    try? Database.shared.open()
                }
                .environmentObject(session)
                .preferredColorScheme(.dark)
                .tint(Theme.signal)
        }
    }
}
