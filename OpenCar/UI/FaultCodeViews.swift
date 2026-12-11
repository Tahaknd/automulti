import SwiftUI

/// The line under a fault code that says what the code is.
///
/// For a code in the ISO/SAE-controlled ranges that is its standard title from the data package. For a
/// manufacturer-controlled code there is no title this app could show without guessing, so it says exactly
/// that instead of leaving the row bare. A title names what the ECU reported, not a cause or a repair.
struct DTCMeaning: View {
    let code: String
    /// Set where the row already names the code's J2012 area: then only a real title is worth a line.
    var titleOnly = false
    /// The titles are parsed in the background; until they are there the row shows the code alone.
    @ObservedObject private var titles = DTCTitleStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if titles.ready {
                let info = DTCInfo.lookup(code)
                if let text = titleOnly ? info.title : info.summary {
                    Text(text)
                        .font(.text(.subheadline))
                        .foregroundStyle(info.title == nil ? Theme.inkSecondary : Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The third byte of a UDS code: how the fault shows itself (short to ground, no signal …).
                if !titleOnly, let failure = info.failureType {
                    Text(String(format: String(localized: "DTC_FAILURE_TYPE"), failure))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { titles.warm() }
    }
}

/// The freeze frame under the stored codes: the conditions the ECU recorded when it stored a code.
/// Read only when asked for — it costs a few dozen requests — and shown as the vehicle reported it.
struct FreezeFrameSection: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "FREEZE_FRAME", note: "02")
            Button(session.readingFreezeFrame ? String(localized: "Reading…") : String(localized: "FREEZE_FRAME_READ")) {
                session.readFreezeFrame()
            }
            .buttonStyle(SecondaryButton())
            .disabled(session.readingFreezeFrame || session.readingDtcs || !session.isLive)
            .inset()

            if let read = session.freezeFrame {
                if read.frames.isEmpty {
                    Text(read.answered.isEmpty && read.problems.isEmpty ? "FREEZE_FRAME_NO_ANSWER" : "FREEZE_FRAME_NONE")
                        .font(.text(.subheadline))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                }
                ForEach(read.frames, id: \.ecu) { frame in
                    Panel(inset: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 12) {
                                    Text(frame.dtc)
                                        .font(.data(.title3, .medium))
                                        .foregroundStyle(Theme.ink)
                                    Spacer(minLength: 8)
                                    Chip(text: "ECU \(frame.ecu)")
                                }
                                DTCMeaning(code: frame.dtc)
                                Text("FREEZE_FRAME_CAUSE").provenance()
                            }
                            .padding(.horizontal, Theme.page)
                            .padding(.vertical, 12)
                            ForEach(Array(frame.items.enumerated()), id: \.offset) { _, item in
                                Hairline()
                                DataRow(label: item.name, value: DecodedText.value(item.value),
                                        source: "02 \(Bytes.hx(Int(item.pid)))")
                                    .padding(.horizontal, Theme.page)
                                    .padding(.vertical, 8)
                            }
                            if frame.items.isEmpty {
                                Hairline()
                                Text("FREEZE_FRAME_NO_VALUES")
                                    .font(.text(.footnote))
                                    .foregroundStyle(Theme.inkSecondary)
                                    .padding(.horizontal, Theme.page)
                                    .padding(.vertical, 10)
                            }
                        }
                    }
                }
                ForEach(Array(read.problems.enumerated()), id: \.offset) { _, problem in
                    Text("\(problem.ecu): \(problem.message)")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .inset()
                }
            }
        }
    }
}
