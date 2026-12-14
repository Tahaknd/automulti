import CoreBluetooth
import SwiftUI

/// Picking the adapter. Bluetooth LE adapters are listed from a live scan; Wi-Fi adapters are entered by
/// host and port. These are the only two kinds iOS can use — a Bluetooth Classic adapter cannot be reached
/// from a normal app at all, and saying so plainly is better than a scan that never finds it.
struct ConnectView: View {
    @EnvironmentObject var session: VehicleSession
    @StateObject private var scanner = BLEScanner()
    @StateObject private var garage = GarageList()
    // Remembered between launches. A Wi-Fi adapter keeps the same address for as long as you own it,
    // so typing it in again every time the app is opened was work the app could have saved.
    @AppStorage("wifi.host") private var host = "192.168.0.10"
    @AppStorage("wifi.port") private var port = "35000"
    /// The vehicle protocol: "auto" (the default: the adapter searches) or an ELM protocol number.
    @AppStorage(ProtocolDetect.choiceKey) private var protocolChoice = "auto"
    @State private var showWiFi = false

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                if garage.vehicles.isEmpty {
                    firstRun
                } else {
                    // Your cars come before the scanner once there are any. On a first run the garage is
                    // empty and the instructions lead; on every visit after that the garage is what you
                    // came back for, and connecting is the step below it.
                    VehicleListSection(garage: garage)
                }

                if case .failed(let why) = session.phase {
                    Banner(message: why).inset()
                }

                adapters
                wifi
                protocolPicker
                readOnlyNote
            }
            .padding(.top, 14)
            .padding(.bottom, 24)
            // An onAppear on a view that renders nothing is never called, so this hangs off the stack
            // itself rather than off a zero-height spacer, which was costing a whole section gap.
            .onAppear { garage.reload() }
        }
        .background(Theme.base)
        // A dense strip instead of the system's large title, which spent a third of the screen
        // repeating a word already printed on the tab underneath it.
        .safeAreaInset(edge: .top, spacing: 0) {
            // No count here: the band below is headed "vehicles" with the same number beside it, and
            // printing it twice made the strip look like a second section header.
            ScreenHeader(title: "Garage")
                .background(Theme.base)
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
    }

    // MARK: - Sections

    /// Finding the adapter is what this screen is for, so Scan is the one filled button on it.
    private var adapters: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(
                title: "adapters",
                note: scanner.scanning ? "scanning" : (scanner.devices.isEmpty ? nil : "idle"))

            if let message = scanner.stateMessage {
                Text(message)
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            } else if scanner.visible.isEmpty {
                emptyState
            } else {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(scanner.visible) { d in
                            DeviceRow(device: d) { connect(d) }
                            if d.id != scanner.visible.last?.id { Hairline() }
                        }
                    }
                }
            }

            Button(scanner.scanning ? "Stop" : "Scan") {
                scanner.scanning ? scanner.stop() : scanner.start()
            }
            .buttonStyle(PrimaryButton())
            .inset()

            // The filter is a guess, so it must never be a dead end: whatever it hid stays reachable.
            if scanner.hiddenCount > 0 {
                Button {
                    scanner.showAll.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: scanner.showAll ? "eye.slash" : "eye")
                        if scanner.showAll {
                            Text("show only adapters")
                        } else {
                            // The count leads in both languages, so the rest is one translatable phrase.
                            Text("\(scanner.hiddenCount)").font(.data(.subheadline))
                            Text("SHOW_ALL")
                        }
                    }
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(minHeight: Theme.tapTarget, alignment: .leading)
                }
                .inset()
            }
        }
    }

    private var wifi: some View {
        DisclosureGroup(isExpanded: $showWiFi) {
            VStack(alignment: .leading, spacing: 14) {
                Text("The phone must be joined to the adapter's own Wi-Fi network.")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledField(label: "host", text: $host)
                LabeledField(label: "tcp port", text: $port)
                Button("Connect over Wi-Fi") {
                    session.connect(host: host.trimmingCharacters(in: .whitespaces),
                                    port: UInt16(port) ?? 35000)
                }
                .buttonStyle(SecondaryButton())
                .disabled(host.isEmpty)
            }
            .padding(.top, 14)
        } label: {
            Text("Wi-Fi adapter")
                .font(.text(.headline))
                .foregroundStyle(Theme.ink)
                .frame(minHeight: Theme.tapTarget, alignment: .leading)
        }
        .tint(Theme.inkSecondary)
        .inset()
    }

    /// The vehicle protocol. Automatic unless the person knows better: a car the search gets wrong (a slow
    /// K-line ECU, a 250 kbit/s CAN bus) can be told which one it is. Applies from the next connection.
    private var protocolPicker: some View {
        HStack {
            Text("PROTOCOL_CHOICE").font(.text(.subheadline)).foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Picker("PROTOCOL_CHOICE", selection: $protocolChoice) {
                Text("PROTOCOL_AUTOMATIC").tag("auto")
                ForEach(ProtocolDetect.ladder.sorted(), id: \.self) { id in
                    Text(DataPackage.bundled.elmProtocols.first { $0.id == id }.map { "\(id) · \($0.name)" } ?? id).tag(id)
                }
            }
            .pickerStyle(.menu)
            .tint(Theme.signal)
            .disabled(session.isLive)
        }
        .frame(minHeight: Theme.tapTarget)
        .inset()
    }

    /// The promise the whole product rests on, kept in sight on the screen where you connect.
    private var readOnlyNote: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "lock.fill")
                .font(.text(.footnote))
                .foregroundStyle(Theme.verified)
            Text("READ_ONLY_NOTE")
                .font(.text(.footnote))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .inset()
    }

    /// Says which of the two situations the empty list is: nothing in range at all, or nothing that looks
    /// like an adapter. They need different things from the user.
    @ViewBuilder
    private var emptyState: some View {
        Text(scanner.devices.isEmpty
             ? (scanner.scanning ? "LOOKING" : "Tap Scan to look for the adapter.")
             : "NO_ADAPTER_FOUND")
            .font(.text(.subheadline))
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .inset()
    }

    /// Shown only until the first car is read. Three sentences, in the order they happen: the app is
    /// useless without an adapter in the car, and saying so once is kinder than an empty list.
    private var firstRun: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "getting started")
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(["STEP_1", "STEP_2", "STEP_3"].enumerated()), id: \.offset) { i, key in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(i + 1)")
                            .font(.data(.subheadline, .semibold))
                            .foregroundStyle(Theme.signal)
                            .frame(width: 26, height: 26)
                            .background(Theme.signal.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
                        Text(LocalizedStringKey(key))
                            .font(.text(.body))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 26, alignment: .center)
                    }
                }
            }
            .inset()
        }
    }

    private func connect(_ d: BLEDevice) {
        scanner.remember(d)
        scanner.stop()
        session.connect(ble: d)
    }
}

struct DeviceRow: View {
    let device: BLEDevice
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                StatusLED(color: device.isOBD ? Theme.verified : Theme.inkTertiary, lit: device.isOBD)
                VStack(alignment: .leading, spacing: 3) {
                    // The advertised name is whatever the adapter calls itself over the air, so it is
                    // set as data rather than as a name we chose.
                    Text(device.name)
                        .font(.data(.callout, .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    // Never "this is an adapter" — always the reason, so a wrong guess is visible.
                    Text(device.probing ? "PROBING" : (device.evidence.map { LocalizedStringKey($0) } ?? "NO_EVIDENCE"))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                SignalBars(bars: device.bars)
                Image(systemName: "chevron.right")
                    .font(.text(.footnote, .semibold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, Theme.page)
            .padding(.vertical, 13)
            .frame(minHeight: Theme.tapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Signal strength as bars. Instruments show a scale, not a number nobody can place.
struct SignalBars: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= bars ? Theme.signal : Theme.inkTertiary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(4 + i * 3))
            }
        }
        .accessibilityLabel(Text("signal"))
        .accessibilityValue(Text("\(bars)"))
    }
}
