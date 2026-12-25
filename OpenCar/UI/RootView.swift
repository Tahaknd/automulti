import StoreKit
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
            case .idle:
                MainTabs().modifier(ReviewAsk())
            // The same tabs, without the rating sheet: whatever the person thinks of the app a moment
            // after a connection failed, it is not what the App Store should hear.
            case .failed:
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
        .background(Theme.base.ignoresSafeArea())
        .foregroundStyle(Theme.ink)
    }
}

struct MainTabs: View {
    var body: some View {
        TabView {
            NavigationStack { ConnectView() }
                .tabItem { Label("Garage", systemImage: "car.2") }
            NavigationStack { ReportsTab() }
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
        VStack(spacing: 22) {
            Spacer()
            AppMark()
                .scaleEffect(1.6)
                .frame(height: 54)
            VStack(spacing: 8) {
                HStack(spacing: 9) {
                    StatusLED(color: Theme.signal)
                    Text("connecting")
                        .font(.text(.headline))
                        .foregroundStyle(Theme.ink)
                }
                Text(message)
                    .font(.text(.subheadline))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.inkSecondary)
                    .padding(.horizontal, 36)
            }
            ProgressView().tint(Theme.signal)
            Spacer()
            Button("Cancel") { session.disconnect() }
                .font(.text(.headline))
                .foregroundStyle(Theme.inkSecondary)
                .frame(minHeight: Theme.tapTarget)
                .padding(.bottom, 24)
        }
        // Fill the width, or the stack is only as wide as "Waking the adapter…" and the case colour
        // behind it comes out as a stripe down the middle of an iPad with the window showing either
        // side. A phone never caught this: there the message is as wide as the screen anyway.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A session takes the whole screen. The tab bar is gone on purpose: while a car is connected there is one
/// job, and the way out is the red STOP that has been in the same corner since the connection opened.
struct SessionView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        TabView {
            LiveView()
                .tabItem { Label("Live", systemImage: "waveform.path.ecg") }
            // Coding (named settings) is a headline job, so it sits second and never falls into the
            // tab bar's "More" overflow. Same cars as the module scan; reading is open, changing needs Pro.
            if Features.moduleScan && session.vagApplicable {
                FeaturesView()
                    .tabItem { Label("FEATURES_TAB", systemImage: "switch.2") }
            }
            ReadinessView()
                .tabItem { Label("READINESS", systemImage: "checkmark.seal") }
            if Features.faultCodes {
                DTCView()
                    .tabItem { Label("Codes", systemImage: "exclamationmark.triangle") }
            }
            // Only on ISO 15765-4 CAN (11-bit, or 29-bit with the generic 18DAxxF1 scan); hidden otherwise.
            if Features.moduleScan && session.vagApplicable {
                ModuleScanView()
                    .tabItem { Label("MODULE_SCAN_TAB", systemImage: "cpu") }
            }
            // Manufacturer modules from the data package: CAN only, like the module scan.
            if Features.brandModules && session.brandModulesAvailable {
                BrandModulesView()
                    .tabItem { Label("BRAND_TAB", systemImage: "shippingbox") }
            }
            NavigationStack { AIMechanicView() }
                .tabItem { Label("AI_TAB", systemImage: "sparkles") }
            AdapterCheckView()
                .tabItem { Label("ADAPTER_TAB", systemImage: "cable.connector") }
            LogView()
                .tabItem { Label("Traffic", systemImage: "list.bullet.rectangle") }
        }
    }
}

/// Puts the rating sheet up where `ReviewPrompt` allows it, and nowhere else.
private struct ReviewAsk: ViewModifier {
    @Environment(\.requestReview) private var requestReview

    func body(content: Content) -> some View {
        content.task {
            guard ReviewPrompt.pending() else { return }
            // Let the garage settle first. A sheet that arrives with the screen reads as a reaction to
            // the app opening; two seconds later it reads as a reaction to the session that just ended.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            ReviewPrompt.asked()
            requestReview()
        }
    }
}
