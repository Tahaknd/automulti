# AutoMulti — Privacy Policy

_Last updated: 8 December 2026_

> The page actually served to the public is [`site/privacy.html`](site/privacy.html), which
> carries this same text in English and Turkish. Change both together.

AutoMulti does not collect your data unless you ask it to. There is no account and no analytics. There is
one optional feature, off until you turn it on, that sends your diagnostic sessions to AutoMulti; it is
described in full below.

## What the app stores

Everything AutoMulti records stays in its own storage area on your phone:

- the vehicles it has connected to, and what each vehicle reported about itself (VIN, fuel type, OBD
  standard, the addresses of the control units that answered);
- the readings taken during a session, with the time each was taken;
- the raw adapter traffic for the session, which is the request and reply text exchanged with the
  adapter;
- your own settings and any name you gave a vehicle.

Deleting the app deletes all of it. The Profile screen also has a button that deletes it on demand.

## What leaves your phone

Nothing, unless you send it yourself. Data leaves the device in three ways only, and you choose all three:

- when you share or export a report, to wherever you send it;
- if you turn on **Share sessions anonymously with AutoMulti**, described next;
- when you ask a question on the **AI** tab, described below. Nothing is sent from that tab until you
  send a question.

## Sharing sessions with AutoMulti (optional, off by default)

This is off when you install the app. While it is off, the live screen of a session offers a tick box,
"Share this session anonymously with AutoMulti", for at most five sessions and then never again. Ticking
it, or the switch in Profile, turns sharing on; the same switch turns it off at any time.

**Why.** To learn, across many cars, which vehicles, adapters and protocols work and how, so the app can
be made to work with more of them. The raw adapter traffic is the most useful part.

**What is sent**, once per session, when the session ends, over an encrypted (HTTPS) connection to
`api.automulti.com`:

- the session: when it started and ended, the transport kind (Bluetooth LE or Wi-Fi) and the bus protocol;
- the adapter: what it reported itself to be, and its Bluetooth name;
- what the vehicle reported about itself: maker, model year, fuel type, OBD standard, calibration
  identifiers, the addresses and names of the control units that answered, and which signals it supports;
- the readings taken, the fault codes read, and the times you pressed MARK;
- the raw adapter traffic, i.e. the request and reply text exchanged with the adapter;
- the control-unit scans: each unit's identification, coding and fault memory;
- in Pro mode, every value you write to a control unit with the value it replaced and the result, and the
  backups of coding and adaptation values read from the car (not your note on them);
- connections that failed, with the error and the traffic up to that point, and why a session ended;
- the app version, the iOS version and the phone's language and region setting;
- a random identifier created on your phone for this purpose (the "install ID"). It is not linked to any
  other identifier, account or advertising ID.

**The VIN.** The first 11 characters of the VIN (maker, model, model year, plant) are sent as they are.
The full VIN is sent in one field only, so the server can turn it into a keyed hash (HMAC-SHA256 with a key
held only by the server) and then discard it; the full VIN is never stored. The last six characters, the
vehicle's serial number, are removed from the adapter traffic on your phone before anything is sent. Because
a keyed hash of a VIN still lets sessions from the same car be grouped together, this data is
**pseudonymous** rather than strictly anonymous, and we treat it that way.

**What is not sent:** your name, email or any account (there is none); your location; the vehicle's
nickname, notes, photo or mileage; the Wi-Fi adapter's network address; the identifier iOS assigns to the
Bluetooth adapter; sessions from the simulator or test adapters. Your **IP address is not stored**: the
server is hosted on Cloudflare, which sees the address in transit as any web host does, and AutoMulti keeps
only the country Cloudflare derives from it.

**Deleting it.** Profile has a **Delete my shared data** button. It asks the server to delete every session
sent under your install ID, and then starts a new install ID, so anything sent later cannot be linked to
what was deleted. Turning sharing off also discards any sessions still waiting on the phone to be sent;
it does not by itself delete what was already sent, which is what the button is for.

Sessions that could not be sent at the time (no signal) wait on the phone and are retried when the app is
next opened or brought back to the screen, or after the next session, for up to seven days.

## Asking the AI (only when you ask)

The **AI** tab sends the question you type to `api.automulti.com/v1/ai/chat` over HTTPS, and our server
passes it to third-party AI providers: one checks the topic of the question, one generates the answer. Nothing is sent unless you send a
question; closing the tab sends nothing.

**What is sent.** Your question and the earlier questions and answers of that chat (the last 20, each cut
to 4000 characters). If **Send vehicle context** is on — it is a switch on that screen, and the screen
summarises what it covers — the make, model and model year, up to 40 fault codes read in this session and
up to 40 recent live values go with it (opened from a stored car in the garage: its last stored fault codes and no
live values), and so does a summary of that car's last four recorded drives: when
each started, averages over time of the main engine readings (such as speed, temperatures and pressures), and the
lowest, average and highest value of each reading. **The VIN is never sent from this tab**, in whole or in part, and
neither is the install ID, your location, the car's nickname, your notes or photo, or the raw traffic.

**What is stored.** Our server keeps a daily count of requests, to limit abuse. It does not store the
questions, the answers or the vehicle context. What the AI providers keep is governed by their own terms;
we send them no identifier of you or of your phone.

**What the answers are.** Guidance, written by a language model, not a diagnosis. The app says so on the
screen. Nothing the AI answers is read from your car — the readings elsewhere in the app are; these are
not. Do not act on an answer about brakes, airbags, steering or anything else safety-related without a
qualified workshop.

## Permissions

- **Bluetooth** — to talk to a Bluetooth LE OBD adapter plugged into your car.
- **Local network** — to talk to a Wi-Fi OBD adapter on the network it creates.

Both are used only to reach the adapter. By default AutoMulti only reads from the vehicle. It writes to it only in Pro mode
(off unless you switch it on), and each write is sent only after you confirm it on screen.

## Children

AutoMulti is a tool for reading a vehicle's own diagnostic port. It is not directed at children and
collects nothing from anyone unless they turn on the optional sharing described above.

## Changes

If this policy changes, the date at the top changes with it. A change here means the app started doing
something it did not do before, and it is said plainly — as with the optional session sharing added on
8 December 2026, which stays off unless you turn it on.

## Contact

Questions about this policy: open an issue at the project's repository.
