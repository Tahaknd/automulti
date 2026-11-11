import SwiftUI

struct RootView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        ZStack {
            Theme.chassis.ignoresSafeArea()
            switch session.phase {
            case .idle, .failed:
                ConnectView()
            case .connecting(let what):
                ConnectingView(message: what)
            case .live:
                LiveTabs()
            }
        }
        .foregroundStyle(Theme.ink)
    }
}

struct ConnectingView: View {
    let message: String
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            HStack(spacing: 10) {
                StatusLED(color: Theme.signal)
                Text("connecting").silkscreen()
            }
            Text(message)
                .font(.system(size: 15, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 32)
            ProgressView().tint(Theme.signal)
            Spacer()
            Button("Cancel") { session.disconnect() }
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .padding(.bottom, 32)
        }
    }
}

struct LiveTabs: View {
    var body: some View {
        TabView {
            LiveView()
                .tabItem { Label("Live", systemImage: "waveform.path.ecg") }
            DTCView()
                .tabItem { Label("Codes", systemImage: "exclamationmark.triangle") }
            LogView()
                .tabItem { Label("Traffic", systemImage: "list.bullet.rectangle") }
        }
    }
}
