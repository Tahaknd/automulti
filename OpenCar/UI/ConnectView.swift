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

                TerminalBlock(label: "Bluetooth LE adapters", accessory: scanner.scanning ? "scanning" : nil)

                if let message = scanner.stateMessage {
                    Text(message)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                } else if scanner.devices.isEmpty {
                    Text(scanner.scanning
                         ? "Plug the adapter into the OBD port — it is powered from the car — then wait."
                         : "Tap Scan to look for the adapter.")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(scanner.devices) { d in
                            DeviceRow(device: d) {
                                scanner.stop()
                                session.connect(ble: d)
                            }
                            if d.id != scanner.devices.last?.id {
                                Rectangle().fill(Theme.hairline).frame(height: 1)
                            }
                        }
                    }
                    .background(Theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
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
                StatusLED(color: device.knownService ? Theme.verified : Theme.muted, lit: device.knownService)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                    Text(device.knownService ? "known OBD serial service" : "unrecognised — may not be an adapter")
                        .silkscreen()
                }
                Spacer()
                Text("\(device.rssi)")
                    .font(.system(size: 13, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
                Image(systemName: "chevron.right").foregroundStyle(Theme.muted).font(.system(size: 11))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
