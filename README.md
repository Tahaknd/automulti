# AutoMulti

A native iPhone app that talks to an OBD-II adapter and reports what the vehicle actually said.

It is a measurement instrument, not a car-care app. The codebase is still called OpenCar, which is
the name of the desktop engine it is ported from; AutoMulti is what ships.

It is read-only by default. It reads what SAE J1979 (standard OBD-II) defines, and on CAN cars it also
reads the manufacturer's other control modules over their own UDS (ISO 14229) services: identity, software
and fault memory. On its own only read services leave the phone (J1979 modes 01/02/03/06/07/09/0A, UDS
0x22 / 0x19, and the brand modules' 0x21 / 0x1A), enforced in code by one policy checked on the wire
(`WritePolicy`). A write is sent only after the person confirms it on screen: the OBD code clear (Mode 04, or
`14 FF FF 33` on a J1979-2 car), and in Pro mode module fault clears and coding / DID writes, with the old value
kept for undo. While the car moves, module writes reach only the comfort and information units `WhileDriving`
lists; every other unit needs a fresh speed read of 0 km/h. Security access is never
brute-forced: the only login is the classic VW one with the code the owner types.

## What it does

- Connects to a **Bluetooth LE** OBD adapter (CoreBluetooth) or a **Wi-Fi** adapter (TCP).
- Initialises the ELM327 command interface, classifies the adapter (STN / ELM327 / clone, from the data
  package's probes) and walks the OBD protocols itself: CAN 11/29-bit at 500 and 250 kbit/s, K-line
  (ISO 9141-2, KWP2000) and J1850.
- Recognises the dialect: classic J1979, OBD on UDS (SAE J1979-2) or ZEV on UDS (SAE J1979-3), and reads
  each with its own services.
- Asks the vehicle which signals it supports (Mode 01 and Mode 06 support bitmaps, every ECU) and polls
  only those. Every PID in the vendored data package (`OpenCar/Resources/obd-data`, about 200) is decoded,
  each with its identifier, formula and source; the Live tab also lists every announced PID, with "–" for
  one that gives no value.
- Readiness, freeze frames (Mode 02 / `19 04`), Mode 06 test results and Mode 09 vehicle information.
- Reads the VIN and the ECU names, and shows a VIN only when it has the ISO 3779 shape.
- Reads stored, pending and permanent fault codes (Mode 03 / 07 / 0A, or `19 42` / `19 55`) on request.
  The Codes tab is behind `Features.faultCodes`, which is still `false`.
- **Module scan.** On CAN (VW group and BMW catalogues on 11-bit, a generic 18DAxxF1 scan on 29-bit), reads the manufacturer's control
  modules — ABS, airbag, cluster, doors, radar and more — at their own CAN addresses, over read-only UDS.
  Each module is shown by the name it declares for itself (DID F197), with its part/software/hardware
  numbers, coding (or "locked" behind SFD) and its own fault memory with status. A catalogue of known
  addresses ships in the bundle (`OpenCar/Resources/vag-module-catalog.json`); an optional full sweep of
  request ids 0x700–0x775 (replies 0x76A–0x7DF) is offered too. The scan itself is read-only — services 0x22 and 0x19 only.
  With Pro mode on, a module's fault memory can be cleared and its coding or a data identifier written.
- **MARK**: one press stamps the instant you feel the car shake against what the engine was reporting.
- Shows every byte exchanged with the adapter, so a failure can be diagnosed instead of guessed at.

## iOS constraints that are not bugs

- **Bluetooth Classic (SPP) adapters cannot be used.** Apple requires MFi certification for that, so the
  cheap ELM327 clones that work on a laptop can never work on an iPhone. BLE and Wi-Fi are the only options.
- The iOS Simulator has no Bluetooth LE. Use a Wi-Fi adapter, or the fake ELM327 below, to test there.

## Layout

| Path | What is in it |
|---|---|
| `OpenCar/Core` | Pure logic: bytes, ELM327 parsing with ISO-TP reassembly, J1979 decoders, the signal registry. No UI, no I/O. |
| `OpenCar/Transport` | `BLEStream` (CoreBluetooth), `TCPStream` (Network.framework), and the buffer they share. |
| `OpenCar/Adapter` | The ELM327 command layer: AT initialisation, protocol detection, one request/response pair at a time. |
| `OpenCar/Session` | Connect → discover → poll, and the traffic log. |
| `OpenCar/UI` | SwiftUI screens and the instrument theme. |

The signal registry, the ELM327 parser and the J1979 decoders are deliberate ports of the desktop engine
(`opencar/engine/src/opencar/`), with the same keys, PIDs and formulas, so a reading here and a reading
there are the same number. Adding a signal in one place means adding it in the other.

## Build

The Xcode project is generated, so `project.yml` is the source of truth — edit that, not the `.xcodeproj`.

```sh
brew install xcodegen      # once
xcodegen generate
open OpenCar.xcodeproj
```

## Testing without a car

The desktop engine ships an ELM327 emulator. Run it on the Mac and point the app's Wi-Fi adapter at it;
the whole chain above the socket is then exercised exactly as it would be by a real Wi-Fi adapter.

```sh
cd ../opencar/engine && uv run python -m opencar --fake-elm 35000
```

Then in the app: Wi-Fi adapter → host `127.0.0.1`, port `35000` → Connect.

## Status

Verified against the desktop engine's ELM327 emulator, driven from the iOS Simulator: protocol detection,
Mode 01 and Mode 06 support bitmaps, live signals, multi-ECU attribution, multi-frame (ISO-TP) replies,
VIN, ECU names, and a stored P0171 decoded through Mode 03.

English and Turkish, following the phone's language. Both files carry the same keys.

The adapter classifier that decides which scanned devices are OBD adapters has its own test: 18 cases over
real adapter names, advertised service UUIDs, and devices that must not match.

The VAG module-scan decoders (ISO-TP reassembly across the pending/positive sequence, the ASCII identity
fields, long-coding and the SFD-locked case, and the service 0x19 DTC parsing) are checked against real
multi-frame captures from an Audi A3 8Y (`automulti.com/docs/captures-audi-a3-8y/`). The module scan has
been run only against those captures, not yet on a phone against a live car.

**Not yet tested on a phone against a real car, and the Bluetooth path has never run at all** — the simulator
has no BLE radio. Everything proven so far went over Wi-Fi TCP. The target adapter is a Vgate iCar Pro 2S,
which advertises as `IOS-Vlink` and whose GATT layout is in `KnownGATT.layouts`.
