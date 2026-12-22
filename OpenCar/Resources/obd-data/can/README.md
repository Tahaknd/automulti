# Broadcast CAN catalogues (`kind: "can_signals"`)

One file per CAN bus layout, imported from opendbc's DBC files (MIT, see `NOTICE.md`) by
`tools/import_opendbc_can.py`. A file lists the frames control units **broadcast by themselves**: wheel speeds,
steering angle, pedals, gear, doors, seat belts, lights and so on. Nothing here is a request: the data exists for
the app only if those frames reach the OBD port and the adapter listens.

## Which cars

| Situation | Frames heard on the OBD port? |
|---|---|
| Powertrain CAN wired straight to pins 6/14: roughly 2005–2015 Toyota, Honda before 2016, Hyundai/Kia before 2018, Nissan before 2019, Subaru, Mazda, Ford C1/EUCD, GM Global A, VW PQ | **Yes** |
| Central gateway in front of the connector: most 2016+ VAG (MQB), 2018+ Hyundai/Kia, TNGA Toyota, 2016+ Honda, PSA with BSI, Tesla | **No**: only diagnostic replies appear |
| A second bus on other pins (Ford MS-CAN 3/11, GM single wire pin 1) | Only with hardware that reaches those pins (not imported) |

So a listen on a gatewayed car usually hears nothing: `status: no_traffic`. That is expected, not a fault.

## How an app uses it (both apps, same rules)

1. **Listen** (`tools/can_signals.py` docstring and both apps): ELM327 on the car's CAN protocol, `ATH1`, `ATS0`,
   `ATCAF0` (raw frames), `ATCSM1` where accepted (silent: the adapter acknowledges nothing), then `ATMA` with a
   filter/mask window (`ATCF` / `ATCM`) so a clone's buffer does not overflow. The id space is listened to in 8
   windows (11-bit: 0x000-0x0FF ... 0x700-0x7FF); a window that overflows (`BUFFER FULL`) is split into 4 smaller
   ones, down to 16 ids. Each window: about 0.3 s. Afterwards `ATCAF1`, `ATCRA` (filters off), `ATAR`.
   Nothing is ever sent to the car; live polling is paused while listening.
2. **Match**: the heard frame ids (and data lengths) against every catalogue, `can_signals.match`.
3. **Decode**: the last frame of every id of the matched catalogue, `can_signals.decode_frames`; counters and
   checksums are left out.

`vectors/can_signals.json` holds the decode vectors (opendbc's reading) and the match vectors; both apps run them.

**Not verified on a car by AutoMulti.** Signal names are opendbc's (often German for VW); units may be `tbd`.
