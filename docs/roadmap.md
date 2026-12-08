# Where the reading stands, and what to add

Written 24 November 2026, after surveying the OBD apps on the Turkish App Store.

## 1. Is the data reading sound? Honestly: unproven, not wrong

What is actually verified:

- **The formulas.** 54 signals, each citing the public standard its identifier and conversion come from.
  Unit-checked against worked examples.
- **The plumbing, end to end.** Connect, identify the vehicle, discover which PIDs it supports, poll each
  at its own interval, store, build a report. Verified from the simulator against the desktop engine's
  `FakeElm327` over TCP, including the two bugs that pass caught — actor reentrancy dropping answers, and
  the ECU filter never being restored after a targeted read.
- **Discovery is honest.** The app polls only what the vehicle itself said it supports (mode 01 PIDs
  0x00/0x20/…/0xA0 bitmaps), so it never invents a reading.

What is **not** verified:

- **No real vehicle has ever been read by this app.** Every end-to-end test was against a simulated
  adapter. A fake adapter answers instantly, never drops a frame, and never sends a malformed one; a
  ten-euro ELM327 clone does all three.
- **No regression tests in the repository.** The formula and report checks were run as throwaway scripts.
  A test target is missing.
- **One real-car attempt failed.** On the Mégane, fault-code reading reported nothing while another app
  found codes. Unexplained, because the traffic log from that attempt was never captured.

So: the reading is *probably* right and *certainly* unproven. Nothing here should be presented to anyone
as a measurement they can rely on until it has been checked against a car whose values are known.

**The single most valuable next step is not a feature.** It is one session on a real car with the traffic
log saved, compared against another app's numbers.

## 2. What the competition sells

From the Turkish App Store listings. Car Scanner ELM OBD2 dominates by a wide margin (≈5,500 ratings
against ≈900 for the next one), and it is the app this project keeps being measured against.

Present in nearly every competitor and absent here:

| Feature | Mode | Who has it |
|---|---|---|
| Freeze frame — the conditions when a fault was stored | 02 | Car Scanner, OBD Auto Doctor, Carly |
| Emissions / inspection readiness | 01 PID 01, 41 | Car Scanner, OBD Auto Doctor, Carly |
| On-board test results | 06 | Car Scanner |
| Fault-code descriptions | — | all of them, "15,000+ definitions" |
| Custom dashboard, gauges, charts | — | all of them |
| Acceleration measurement (0–100) | 01 PID 0D | Car Scanner, EOBD Facile |
| Trip computer, fuel consumption | computed | Car Scanner, Infocar, OBD Auto Doctor |
| PDF report | — | EOBD Facile |
| Adapter quality test | — | EOBD Facile |
| Clearing codes | 04 | all of them |

Two of those we will not do. **Clearing codes** writes to the vehicle and is out by the project's own
safety rule. **Manufacturer-specific code descriptions** are licensed data and are not ours to ship.

## 3. What to add

### First — the ones that are both standard and evidence

1. ~~**The other 39 PIDs.**~~ *Done — 149 signals now, from 58.* The desktop engine already decodes 93 mode 01 PIDs where this app decodes 54:
   DPF pressure and temperature, turbo inlet and boost, wastegate, wide-range oxygen sensors, torque
   points, fuel rate, engine runtime. The formulas are written and in use. This is a port, not research,
   and it is the direct answer to "we read far too little".

2. ~~**Readiness — "will it pass inspection?"**~~ *Done — its own tab in a session.* Mode 01 PID 01 carries the MIL state, the stored-fault
   count and which monitors have completed; PID 41 carries the same for this drive cycle. In Turkey that
   maps onto a question everyone actually asks before TÜVTÜRK, and it is answerable *purely* from what
   the car reports — no diagnosis, no claim. No competitor localises it for Turkey. This is the strongest
   single feature on the list.

3. ~~**An adapter quality test.**~~ *Done — its own tab in a session.* Round-trip latency, whether multi-frame replies survive, which protocol
   was negotiated, how many requests went unanswered. Every one of those numbers already passes through
   the traffic log. It tells a person whether their cheap clone is the reason something did not work —
   which is exactly the question left open on both the Duster and the Mégane — and it is the honest
   companion to "we report, we do not conclude".

4. **Freeze frame (mode 02).** The sensor values at the moment a fault was stored. It is the single most
   evidential thing OBD offers, and it belongs to this app more than to any of the others. Gated behind
   the same flag as fault-code reading until that works.

5. **Mode 06 test results.** The app already reads which monitor IDs the vehicle supports but not their
   results and limits. Raw on-board test data with its pass/fail thresholds is exactly what the audience
   that distrusts vague claims wants.

### Then — make the data usable

6. **A chart per session.** Every sample is already stored with its timestamp; the app shows min, max and
   mean but never the shape. A graph is also where a MARK finally pays off: you see the spike you felt.
7. **Generic fault-code descriptions.** SAE J2012 powertrain codes with a second character of 0 are
   public. The desktop already carries a seeded file of them seeded with 27. Manufacturer ranges stay
   explicitly labelled "manufacturer-defined, not public" rather than silently missing.
8. **PDF report**, alongside the existing Markdown and JSON — the format a workshop will actually accept.
9. **Value watch.** Pick a signal and a threshold, get told when the car crosses it.

### Later — conventional, and fine

10. 0–100 acceleration measurement. 11. Trip computer and fuel consumption, clearly labelled as computed
rather than reported. 12. A big-number driving mode. 13. A Live Activity while a session runs.
14. Widgets and CarPlay.

### Never

Clearing codes, actuating anything, guessed manufacturer identifiers, and any sentence that tells a
person what is wrong with their car.

## 4. Still in English

Two user-facing strings are not translated and show in English in a Turkish app: the note when a vehicle
does not answer the VIN request, and the connection failure messages from the transport layer. They are
built in code rather than taken from the strings files, which is why the key-parity check never caught
them.

## 5. Fault codes, for now

Switched off in `Features.faultCodes`. The code is complete and compiled; it has simply never been shown
to work on a real vehicle, and an app that offers to read your fault codes and then quietly finds none is
worse than one that does not offer. Item 3 above is what will produce the evidence to turn it back on.

## 6. Known artifact: a second tab bar on the Reports tab

On iOS 26 in the simulator the Reports tab draws a faint second tab bar a couple of hundred points up
the screen, under the content. It is not the report code: replacing that whole screen with
`Color(Theme.base)` and a `Text("PROBE")` reproduces it unchanged. Nothing structural moved it either —
`List` or `ScrollView`, header as a `safeAreaInset` or as a stacked sibling, the `NavigationStack` owned
by the screen or supplied by `MainTabs`, content padded out to fill the viewport. The Garage and Profile
tabs never show it. Treated as a TabView bug on this runtime and left alone; check it on a real phone
before working around it.

## 7. iPad

The app ships universal (`TARGETED_DEVICE_FAMILY: "1,2"`), and the iPad rotates freely while the phone
stays portrait — one hand, in a car. Two rules carry the layout across the width:

- `ScreenScroll` holds a screen's content to `Theme.measure` (620 pt) and centres that column in the glass.
  It hangs from the top, under the heading each screen pins above it. Centring it vertically to fill the
  tablet's glass was tried and taken out again: the heading is pinned, so centring only stranded it at the
  top edge with a hand's depth of nothing between it and the list it names.
- The live readings grid is the exception: it is capped at `Theme.gridMeasure` (1040 pt) and goes to three
  columns on a regular width, because width there buys another column of values rather than a longer line.
  The traffic log takes the same wider measure, for the same reason.
- `ConnectingView` fills the glass. Without a width of its own the case colour came out as a stripe down
  the middle of an iPad, with the window showing either side; a phone never caught it, because there the
  message is as wide as the screen anyway.

The MARK key keeps a hand's width (`Theme.measure`) even on a tablet. Verified on iPad Air 11-inch (M3),
portrait and landscape, dark and light, and shot screen by screen on iPad Pro 12.9" for the store listing,
both against the fake ELM.

## 8. The phone going to sleep

Reported from a real drive: the recording stopped when the screen went off, and the adapter then had to
be unplugged and plugged back in before it would answer again. Two causes, both fixed:

- A locked phone is a suspended app, and a suspended app keeps neither its socket nor its run loop. While
  the app is reading a vehicle the auto-lock is now held off (`isIdleTimerDisabled`), released the moment
  the session stops. The screen can still be locked by hand, and then iOS suspends us whatever we asked.
- Nothing was watching for that. `VehicleSession.suspend()` now runs on the scene going to the background:
  it closes the session properly, so the row gets its end time and the adapter is hung up on rather than
  left holding a half-open connection — which is what made the replug necessary. The Garage screen says
  why it stopped.

Not done: BLE background mode (`bluetooth-central`), which would let a Bluetooth session survive a manual
lock. It needs CoreBluetooth state restoration and invites review scrutiny; the auto-lock fix covers the
reported case. A Wi-Fi adapter could never survive a suspension in any event.

## 9. A session with no end time

Same report: two recordings that had clearly run for minutes showed no length in the reports list. The
list printed a length only when `ended_at` was set, and a session the app never got to close has none.
The length now falls back to the last sample's timestamp — the end of what was actually read — in the
reports list, in the vehicle's own session list and in the report document, where a length derived this
way is dimmed rather than printed as a clean figure. The JSON export keeps `ended_cleanly` so the
distinction survives the export.
