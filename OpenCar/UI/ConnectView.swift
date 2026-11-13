import CoreBluetooth
import SwiftUI

/// Picking the adapter. Bluetooth LE adapters are listed from a live scan; Wi-Fi adapters are entered by
/// host and port. These are the only two kinds iOS can use — a Bluetooth Classic adapter cannot be reached
/// from a normal app at all, and saying so plainly is better than a scan that never finds it.
struct ConnectView: View {
    @EnvironmentObject var session: VehicleSession
    @StateObject private var scanner = BLEScanner()
    @State private var host = "192.168.0.10"
    @State private var port = "35000"
    @State private var showWiFi = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                if case .failed(let why) = session.phase {
                    FailureBlock(message: why)
                }

                TerminalBlock(
                    label: "adapters",
                    accessory: scanner.scanning ? "scanning" : (scanner.devices.isEmpty ? nil : "idle"))

                if let message = scanner.stateMessage {
                    Text(message)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                } else if scanner.visible.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        ForEach(scanner.visible) { d in
                            DeviceRow(device: d) { connect(d) }
                            if d.id != scanner.visible.last?.id {
                                Rectangle().fill(Theme.hairline).frame(height: 1)
                            }
                        }
                    }
                    .background(Theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
                }

                // The filter is a guess, so it must never be a dead end: whatever it hid stays reachable.
                if scanner.hiddenCount > 0 {
                    Button {
                        scanner.showAll.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: scanner.showAll ? "eye.slash" : "eye")
                                .font(.system(size: 11))
                            Text(scanner.showAll
                                 ? "show only adapters"
                                 : "\(scanner.hiddenCount) other device\(scanner.hiddenCount == 1 ? "" : "s") hidden — show all")
                                .font(.system(size: 11, design: .monospaced))
                        }
                        .foregroundStyle(Theme.muted)
                    }
                }

                Button(scanner.scanning ? "Stop" : "Scan") {
                    scanner.scanning ? scanner.stop() : scanner.start()
                }
                .buttonStyle(PanelButton())

                DisclosureGroup(isExpanded: $showWiFi) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("The phone must be joined to the adapter's own Wi-Fi network.")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                        LabeledField(label: "host", text: $host)
                        LabeledField(label: "tcp port", text: $port)
                        Button("Connect over Wi-Fi") {
                            session.connect(host: host.trimmingCharacters(in: .whitespaces),
                                            port: UInt16(port) ?? 35000)
                        }
                        .buttonStyle(PanelButton())
                        .disabled(host.isEmpty)
                    }
                    .padding(.top, 12)
                } label: {
                    Text("Wi-Fi adapter").silkscreen()
                }
                .tint(Theme.muted)

                Text("Read-only. OpenCar sends standard OBD-II read requests and nothing else; it never writes "
                     + "to the vehicle.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 8)
            }
            .padding(20)
        }
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
    }

    private func connect(_ d: BLEDevice) {
        scanner.remember(d)
        scanner.stop()
        session.connect(ble: d)
    }

    /// Says which of the two situations the empty list is: nothing in range at all, or nothing that looks
    /// like an adapter. They need different things from the user.
    @ViewBuilder
    private var emptyState: some View {
        if !scanner.scanning && scanner.devices.isEmpty {
            Text("Tap Scan to look for the adapter.")
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.muted)
        } else if scanner.devices.isEmpty {
            Text("Looking… Plug the adapter into the OBD port — it is powered from the car — and switch the "
                 + "ignition on.")
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.muted)
        } else {
            Text("\(scanner.devices.count) device\(scanner.devices.count == 1 ? "" : "s") in range, none of "
                 + "which announces itself as an OBD adapter. If yours is here under an unfamiliar name, "
                 + "show all and pick it.")
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.muted)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AUTOMULTI")
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .tracking(3)
            Text("vehicle readings, not diagnoses").silkscreen()
        }
        .padding(.bottom, 4)
    }
}

struct DeviceRow: View {
    let device: BLEDevice
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                StatusLED(color: device.isOBD ? Theme.verified : Theme.muted, lit: device.isOBD)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    // Never "this is an adapter" — always the reason, so a wrong guess is visible.
                    Text(device.evidence ?? "nothing in its advertisement names an OBD adapter")
                        .silkscreen()
                        .lineLimit(1)
                }
                Spacer()
                SignalBars(bars: device.bars)
                Image(systemName: "chevron.right").foregroundStyle(Theme.muted).font(.system(size: 11))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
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
                Rectangle()
                    .fill(i <= bars ? Theme.signal : Theme.muted.opacity(0.25))
                    .frame(width: 3, height: CGFloat(4 + i * 3))
            }
        }
    }
}

struct FailureBlock: View {
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusLED(color: Theme.alert)
                Text("last attempt failed").silkscreen()
            }
            Text(message)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Theme.alert.opacity(0.08))
        .overlay(Rectangle().fill(Theme.alert).frame(width: 2), alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}

struct LabeledField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).silkscreen()
            TextField("", text: $text)
                .font(.system(size: 15, design: .monospaced))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.numbersAndPunctuation)
                .padding(10)
                .background(Theme.raised)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
    }
}

struct PanelButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium, design: .monospaced))
            .tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(configuration.isPressed ? Theme.signal.opacity(0.22) : Theme.raised)
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairline, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}
