/// The protocol to try first: the one this adapter's last vehicle used.
///
/// Nothing is stored for this. Every recorded session already keeps the vehicle it belongs to and the
/// adapter's identity as it was at connect (`diagnostic_sessions.vehicle_id`, `.adapter_identity`), and
/// that identity holds both the adapter (the Bluetooth peripheral, or host and port) and the ELM protocol
/// number that was found. The most recent session with the same adapter is the memory.
///
/// A phone has no "selected vehicle" before it connects, so the memory is per adapter; whether the car
/// that answered is the one it was remembered for is checked afterwards, from the VIN (`otherVehicle`).
import Foundation

enum ProtocolMemory {
    struct Remembered: Equatable {
        let vehicleID: String
        /// ELM protocol number, one of `ProtocolDetect.ladder`.
        let protocolID: String
    }

    /// What names the adapter in an identity: the Bluetooth peripheral, or host and port. Nil when the
    /// identity names none (then nothing is remembered: any adapter could be any car's).
    static func adapterKey(_ identity: [String: String]) -> String? {
        if let id = identity["ble_id"], !id.isEmpty { return "ble:\(id)" }
        if let host = identity["host"], !host.isEmpty { return "tcp:\(host):\(identity["port"] ?? "")" }
        return nil
    }

    /// `sessions`: recorded sessions, newest first, as (vehicle id, stored adapter identity JSON).
    /// The newest one made with `adapter` decides: its protocol, or nothing when it has none.
    static func pick(sessions: [(vehicleID: String, identity: String?)], adapter: [String: String]) -> Remembered? {
        guard let key = adapterKey(adapter) else { return nil }
        for session in sessions {
            guard let text = session.identity, let data = text.data(using: .utf8),
                  let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let identity = stored.compactMapValues { $0 as? String }
            guard adapterKey(identity) == key else { continue }
            guard let id = ProtocolDetect.chosen(identity["protocol_id"]) else { return nil }
            return Remembered(vehicleID: session.vehicleID, protocolID: id)
        }
        return nil
    }

    /// The remembered protocol answered, and the vehicle that answered is not the one it was remembered
    /// for. Said, so nobody reads the shortcut as "this is the same car".
    static func otherVehicle(_ remembered: Remembered?, hit: Bool, vehicleID: String?) -> Bool {
        guard let remembered, hit, let vehicleID else { return false }
        return remembered.vehicleID != vehicleID
    }
}
