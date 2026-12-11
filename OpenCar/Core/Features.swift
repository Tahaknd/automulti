/// Things that are built but not switched on.
///
/// A flag here is not a half-finished feature hidden from view: the code behind each one is complete and
/// stays compiled, so turning it back on is this one line and nothing else.
enum Features {
    /// Fault-code reading — mode 03/07/0A and ISO 14229 service 0x19.
    ///
    /// Off because it has never been shown to work on a real car. It reads correctly against a simulated
    /// adapter, but on the one real vehicle it was tried on it reported nothing while another app found
    /// codes, and the traffic log that would say why has not been captured yet. An app that offers to
    /// read your fault codes and then quietly finds none is worse than an app that does not offer.
    ///
    /// To turn it back on: set this to `true`. Nothing else is gated on it except what it claims about
    /// itself — see `CAP_3` in the strings files and the App Store description.
    static let faultCodes = false

    /// The manufacturer-specific (VAG) module scan — read-only UDS identification and fault memory across
    /// the control modules at their own CAN addresses (see `VAGScan`).
    ///
    /// On because it reads correctly against the real captures it was built from, and because it is strictly
    /// read-only (services 0x22 and 0x19 only, enforced in `Elm327Adapter`). Shown only on ISO 15765-4 CAN
    /// 11-bit, which `VehicleSession.vagApplicable` decides. Set this to `false` to hide the screen entirely.
    static let moduleScan = true

    /// Manufacturer modules from the data package (`brands/**`): read-only values from a make's own
    /// control units, chosen by the VIN or by hand. Most are transcribed from open-source projects and not
    /// confirmed on a car, and the screen says so on every such module. Shown on CAN vehicles only.
    /// Set this to `false` to hide the screen entirely.
    static let brandModules = true
}
