import SwiftUI

/// Where you are in this app never depends on whether a car is plugged in.
///
/// It used to: two tabs when idle, three different ones while connected, so the ground moved under the
/// person at the moment they were least able to look away from the engine. Now the tab bar is fixed —
/// garage, reports, profile — and a diagnostic session is a mode you enter and leave, like a call screen,
/// with one way out that is always in the same place.
struct RootView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        Group {
            switch session.phase {
            case .idle, .failed:
                MainTabs()
            case .connecting(let what):
                ConnectingView(message: what)
            case .live:
                SessionView()
            }
        }
        // The case colour goes behind the content as a background rather than beside it in a ZStack.
        // A ZStack sibling that ignores the safe area stretches the stack itself, and the bars were
        // then laid out against the wrong edges — the tab bar came out drawn a second time, part way
        // up a short screen.
        .background(Theme.chassis.ignoresSafeArea())
        .foregroundStyle(Theme.ink)
    }
}

struct MainTabs: View {
    var body: some View {
        TabView {
            NavigationStack { ConnectView() }
                .tabItem { Label("Garage", systemImage: "car.2") }
            ReportsTab()
                .tabItem { Label("Reports", systemImage: "doc.plaintext") }
            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }
        }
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

/// A session takes the whole screen. The tab bar is gone on purpose: while a car is connected there is one
/// job, and the way out is the red STOP that has been in the same corner since the connection opened.
struct SessionView: View {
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
