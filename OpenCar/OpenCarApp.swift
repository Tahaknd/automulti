import SwiftUI

@main
struct OpenCarApp: App {
    @StateObject private var session = VehicleSession()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .preferredColorScheme(.dark)
                .tint(Theme.signal)
        }
    }
}
