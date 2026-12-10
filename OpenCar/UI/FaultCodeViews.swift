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

    var body: some View {
        let info = DTCInfo.lookup(code)
        if let text = titleOnly ? info.title : info.summary {
            Text(text)
                .font(.text(.subheadline))
                .foregroundStyle(info.title == nil ? Theme.inkSecondary : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
