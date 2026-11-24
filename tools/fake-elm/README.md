# A fake ELM327

A vehicle that answers. Small on purpose: one ECU, a fixed set of PIDs, headers on and spaces off, the
way the app configures a real adapter.

It exists because the app's only end-to-end checks run against something simulated, and the simulated
thing should be one we can bend. This one announces exactly the PIDs needed to exercise the awkward
cases — multi-field PIDs where several readings come off one answer, support-gated fields that must be
recorded as absent rather than as zero, an oxygen sensor whose trim byte is 0xFF, and a monitor-status
byte with one test still running.

    python3 tools/fake-elm/fake_elm.py

Then in the app: Garage → Wi-Fi adapter → host `127.0.0.1`, port `35000` → Connect.

What a correct run looks like with the PIDs below: 21 readings, boost *commanded* present and boost
*actual* absent, particulate filter inlet present and outlet absent, oxygen sensor 2 voltage present and
its trim absent — and on the readiness screen, 7 of 8 self-tests done with the evaporative system still
running, 6 of 8 for the current drive cycle.

It is not a model of a car. Values are random within plausible bounds; only the shapes are real.
