# App Store submission — AutoMulti

What App Store Connect asks for, and the answer for each. Everything here is content, not code: nothing in
this file changes the build.

## Listing

| Field | Value |
|---|---|
| Version | 1.1 (build 9), waiting for review since 8 December 2026. 1.0 (build 6) is live on the store. |
| Name | AutoMulti |
| Subtitle (EN) | Read what your car reports |
| Subtitle (TR) | Arabanın söylediğini oku |
| Primary category | Utilities |
| Secondary category | Developer Tools |
| Age rating | 4+ |
| Copyright | 2026 Taha Çalışkan |
| Price | Free (price point 0.00, base territory USA) |
| Territories | All 175 storefronts, released 2 December 2026 |
| Localisations | English (primary), Turkish |

### Description — English

AutoMulti reads your car through a standard OBD-II adapter and shows you what the car itself reported. Nothing
more.

It reads live values over OBD-II — engine speed, coolant temperature, calculated load, fuel trims, oxygen
sensors, intake and throttle readings, and well over a hundred more — and writes the identifier each value
came from next to it, so you can trace any number back to the request that produced it.

It recognises the car from what the car says about itself. There is no make and model to pick from a list.
Connect, and AutoMulti files the session under that vehicle.

It reads the emissions readiness your annual inspection looks at: whether the warning light is commanded on,
how many faults are stored, and which of the car's own self-tests have finished since the codes were last
cleared. It never says passed or failed — the rules differ by country and by station, and a verdict would be
this app claiming something no OBD request ever told it.

It measures the adapter too. A cheap clone that drops multi-frame replies will make any app look broken, so
AutoMulti times the link, counts what came back, and shows you every byte that went over the wire.

Every session becomes a report you can read on the phone or share as Markdown or JSON. Each report states what
it could not see, because a reader who does not know the limits cannot judge the findings.

What it does not do: it does not give you a repair diagnosis, and it does not promise to have found every
control unit. The module scan does reach ABS, airbag, body and comfort modules, but only the ones that answer
on an address pairing it tries and then name themselves; anything else is simply not listed, which is not
evidence the car does not have it.

By default it only reads. Clearing one module's fault memory, or writing a coding value, is possible only
after you turn on Pro mode yourself in Profile — and then one action at a time, with the car standing still,
after a confirmation that lists the bytes about to change, with the old value kept on the phone so you can put
it back. It reports; it does not conclude.

No account. Sessions are shared with AutoMulti under a random ID to improve the app; the app tells you on the live screen before anything is sent, and one tap turns it off.

Requires a separate OBD-II adapter (Bluetooth LE or Wi-Fi). Not included.

### Description — Turkish

AutoMulti, arabanı standart bir OBD-II adaptörüyle okur ve sana yalnızca arabanın kendi söylediğini gösterir.
Fazlasını değil.

Canlı değerleri OBD-II üzerinden okur — motor devri, soğutma suyu sıcaklığı, hesaplanan motor yükü, yakıt
düzeltmeleri, oksijen sensörleri, emme ve gaz kelebeği değerleri ve yüzü aşkın başkası — ve her değerin yanına
hangi tanımlayıcıdan geldiğini yazar; böylece her sayıyı onu üreten isteğe kadar geri takip edebilirsin.

Aracı, aracın kendi söylediklerinden tanır. Listeden marka model seçmek yok. Bağlan, AutoMulti oturumu o
aracın altına kaydeder.

Muayenenin baktığı emisyon hazırlığını okur: arıza lambasının yanması isteniyor mu, kaç arıza saklı, ve aracın
kendi öz testlerinden hangileri kodlar silindiğinden beri tamamlanmış. Geçti ya da kaldı demez — kurallar
ülkeye ve istasyona göre değişir, karar vermek bu uygulamanın hiçbir OBD isteğinin söylemediği bir şeyi iddia
etmesi olurdu.

Adaptörü de ölçer. Çok çerçeveli cevapları düşüren ucuz bir klon her uygulamayı bozuk gösterir; bu yüzden
AutoMulti bağlantıyı süreler, ne döndüğünü sayar ve hat üzerinden geçen her baytı sana gösterir.

Her oturum bir rapora dönüşür; telefonda okuyabilir, Markdown veya JSON olarak paylaşabilirsin. Her rapor neyi
göremediğini de yazar, çünkü sınırları bilmeyen biri bulguları değerlendiremez.

Yapmadıkları: arıza teşhisi koymaz ve bütün kontrol ünitelerini bulduğunu garanti etmez. Modül taraması ABS,
airbag, gövde ve konfor modüllerine ulaşır, ama yalnızca denediği adres eşleşmesinde cevap verip kendini
adlandıranlara; diğerleri listede hiç görünmez, bu da araçta olmadıklarının kanıtı değildir.

Varsayılan olarak yalnızca okur. Bir modülün arıza hafızasını silmek ya da kodlama değeri yazmak, ancak
Profil'den Pro modu kendin açarsan mümkün — o zaman da tek tek, araç dururken, değişecek baytları gösteren bir
onaydan sonra ve eski değer telefonda saklanarak, geri alabilesin diye. Bildirir, karar vermez.

Hesap yok. Sen açmadıkça her şey telefonunda kalır; isteğe bağlı oturum paylaşımı varsayılan olarak kapalıdır.

Ayrı bir OBD-II adaptörü gerekir (Bluetooth LE veya Wi-Fi). Dâhil değildir.

### Keywords

- English: `obd2,obd,elm327,diagnostic,can bus,engine,scan tool,car,ecu,vehicle,sensor,inspection`
- Turkish: `obd2,obd,elm327,araç,teşhis,can bus,motor,tarayıcı,araba,ecu,sensör,muayene`

### Promotional text

- English: Every number carries the OBD request that produced it. No account, no diagnosis — only what the vehicle reported.
- Turkish: Her sayının yanında onu üreten OBD isteği yazar. Hesap yok, teşhis yok — yalnızca aracın bildirdiği.

## App Privacy

**Changes with the build that ships opt-in session sharing** (`Session/DataSharing.swift`), which is 1.2.
The label is set per app, not per version, so it applies to whatever is live the moment it is saved: change
it when 1.2 is submitted, not before, or the approved 1.1 — which collects nothing — would be declaring
collection. There is no endpoint for the questionnaire, so this is done by hand in the browser:

- "Do you or your third-party partners collect data from this app?" → **Yes**. Apple counts optional,
  opt-in collection as collection; being optional does not make it "Not Collected".
- **Diagnostics → Other Diagnostic Data**: the adapter traffic, the adapter's identity and the app/iOS
  version. Used for **App Functionality** (and **Analytics** if it is used to prioritise work).
  **Not linked to the user's identity. Not used for tracking.**
- **Usage Data → Product Interaction**: the session timings and MARK presses. Same purposes, not linked,
  not tracking.
- **Other Data → Other Data Types**: what the vehicle reported (readings, fault codes, VIN prefix,
  calibration IDs). Same purposes, not linked, not tracking.
- **User Content → Other User Content**, added with 1.9, which ships the AI tab (`Core/AIMechanic.swift`):
  the question the person types, and the conversation it belongs to. Used for **App Functionality** only —
  it is the feature, not a measurement of it, so not Analytics. **Not linked, not tracking.** "Not linked"
  is true of this request in particular: it carries `lang`, the messages and the vehicle context, and no
  install ID, device identifier or authorisation header — see `AIMechanic.ask`. Declared on 2027-01-01.
- Not collected: contact info, location, identifiers (the install ID is a random per-install value that is
  never combined with anything else, and the IP address is not stored — only the country), purchases,
  browsing, search.

"Not linked to identity" holds because nothing ties a session to a person: no account, no device or
advertising identifier, no IP address kept, the VIN only as a server-side keyed hash. The policy calls the
data pseudonymous for the VIN-hash reason, which is consistent with "not linked" in Apple's sense.

**Checked against share v3 on 2026-12-13, before submitting 1.5 — nothing had to change.** v3 widened what an
opted-in session carries (connections that failed, with the error and the traffic; the write journal; coding
backups), but every one of those falls inside a type already declared: the failures and traffic under
Diagnostics → Other Diagnostic Data, the writes as a user action under Usage Data → Product Interaction, and
the values themselves under Other Data → Other Data Types. Nothing v3 added is an Identifier, a Contact, a
Location or User Content, so the three declared types and "not linked, not tracking" still describe the app.
What is live reads: *Data Not Linked to You — Diagnostics, Other Data, Usage Data; three data types; used for
Analytics.* Note the purpose is **Analytics alone**, not App Functionality as the list above says: shared
sessions enable no feature for the person who sent them, so Analytics is the more accurate of the two and the
live answer is the one to keep.

One wording above is looser than the code: "the VIN only as a server-side keyed hash" describes where it ends
up, not what the phone sends. `SharePayload.Vehicle` encodes the whole VIN in `vehicle.vin` and the server
hashes the serial and drops it on arrival. That does not change any answer on the questionnaire — a VIN is
not an Apple identifier category and the app links it to no person — but hashing on the device would remove
the VIN from transit and from any log on the way, and `CryptoKit` is already in the app. Open.

### App Compliance (China mainland) — open, not done here

The App Compliance section (new in App Store Connect) lists two items as **Missing Info**, both for China
mainland only, neither blocking review of 1.5:

- **AI Generated or Synthetic Content** — "Does your app offer AIGC services in China mainland?" The answer is
  **No**: the app's only imports are CoreBluetooth, CryptoKit, Foundation, Network, SQLite3, StoreKit, SwiftUI,
  UIKit and UniformTypeIdentifiers, there is no ML framework and no model, and the one network destination is
  api.automulti.com. Selected but **not saved** — saving was refused as an action the owner should take.
- **Security Assessment** — a filing with the Chinese authorities. Nobody has done one, so this cannot be
  answered from here.

**Settled on 2026-12-13: China mainland is off.** Rather than declare into a regime nobody has filed under,
the territory was switched off — `tools/appstore/territories.py --off CHN`. 174 of 175 stores remain, CHN is
`PROCESSING_TO_NOT_AVAILABLE`, and the unanswered AIGC and Security Assessment items now apply to a store the
app is not in. Availability is per app, not per version, so this took effect on the live 1.4 and not on the
1.5 waiting in review. Putting China back is `--on CHN` and needs no new review — but the two compliance
items come back with it, so do the filing first.

The listing text also said there is no server, and that stopped being true with this build. The
description's closing line, the promotional text and the review notes have all been rewritten in
`tools/appstore/texts.py`; `listing.py` pushes them. The review notes' "what it sends to the vehicle"
paragraph was rewritten too, which the sharing work did not call for: the manufacturer module scan adds the
ISO 14229 read services 0x22 and 0x19, so "standard J1979 only" was no longer the whole truth. It now names
both read services and the two allowlists that keep a write off the wire.

`ITSAppUsesNonExemptEncryption` can stay `false`: the uploads use the system's HTTPS, which is exempt.

Privacy policy URL: required even when nothing is collected. The text is in
[privacy-policy.md](privacy-policy.md); it has to be published at a public URL before submitting.

## Export compliance

`ITSAppUsesNonExemptEncryption` is `false` in the Info.plist. The app uses no encryption of its own; OBD
traffic is plain text over Bluetooth LE or TCP.

## Review notes — the part that matters

The reviewer will not have an OBD adapter. State this plainly rather than hoping it goes unnoticed.
This is the text in App Store Connect, word for word:

> AutoMulti reads a car through a separate OBD-II adapter (Bluetooth LE or Wi-Fi) plugged into the car's diagnostic port. The adapter is third-party hardware and is not included with the app. Hardware is required to see live vehicle data.
>
> WITHOUT AN ADAPTER, which is how you will see the app:
> - The app opens to the Garage tab and shows three steps explaining how to begin.
> - "Scan" starts a real Bluetooth LE scan. It finds no OBD adapter because none is present; any other BLE device in range is listed with the reason it is not considered an adapter.
> - The Reports and Profile tabs work fully. Profile states in the app itself what the app can and cannot do.
> - Wi-Fi adapter: tapping "Wi-Fi adapter" in the Garage tab opens a host and port field. Any TCP endpoint speaking the ELM327 command set will connect.
>
> WHAT IT SENDS TO THE VEHICLE, BY DEFAULT:
> Read requests only. Standard SAE J1979 / ISO 15031-5 — mode 01 (current data), 02 (freeze frame), 06 (test results), 09 (vehicle information) and the readiness bytes — and, in the optional module scan, the ISO 14229 read services 0x22 (ReadDataByIdentifier) and 0x19 (ReadDTCInformation). All of these are reads and change nothing in the vehicle.
>
> NEW IN THIS VERSION — AN OPTIONAL WRITE PATH:
> This release adds "Pro mode": a switch in Profile that is OFF by default and that only the user can turn on. While it is on, and only then, two kinds of action become available:
> - clearing one control module's fault memory (ISO 14229 service 0x14);
> - writing a coding value or a data identifier (service 0x2E): as raw bytes under "Advanced" on the module-scan screen, as a named setting on the Features screen (a catalogue entry that changes documented bits of such a value), or as a restore of values from a backup of the car the user took earlier (Backups; taking a backup only reads).
>
> Each one is gated, in this order, every single time:
> 1. Pro mode must be on; the controls do not exist in the interface otherwise.
> 2. The user confirms that exact action in a dialog naming the module and listing the bytes that will change.
> 3. The app asks the vehicle for its road speed at that moment (01 0D) and refuses if the car is moving or does not answer. A speed that is not known is not treated as a speed of zero.
> 4. A safety-relevant module (engine, gearbox, steering, brakes, airbag) needs a second, separate acknowledgement.
> 5. The current value is read and stored on the device before anything is sent, so the user can put it back, and the written value is read back and verified afterwards.
>
> No write is ever sent on its own or in the background. A confirmation covers exactly the writes it lists (one for a raw value; a named setting or a restore can list several), is valid once and for one minute, and each listed write is still checked on its own: the speed, a stored backup of the value it replaces, the read-back. All of this is enforced at a single point in code — WritePolicy.permits, called in Elm327Adapter before any frame leaves the phone. A request that is not a read service and was not approved by the user is not sent.
>
> BACKGROUND MODE (bluetooth-central): used only while a session the user started is reading their Bluetooth LE adapter, so a drive recording does not stop when the phone locks. Reads only; nothing scans in the background. If the link to that adapter drops, the app asks iOS to reconnect to that same adapter, for up to 4 hours, so the recording goes on after a stop. See Profile > Recording.
>
> Security access (0x27) is seed/key transport only, used solely when the user types in their own access code. The app contains no key solver, and no immobilizer, key-programming, ECU-reflashing or airbag crash-data function.
>
> PRIVACY:
> There is no account. Session sharing is on by default, announced on the live screen before anything is sent and switched off there or in Profile; it sends sessions to api.automulti.com with no personal identifier, no location and no stored IP. The VIN becomes a server-side keyed hash and is not stored. Sharing can be switched off and everything sent deleted, from Profile.
>
> Fault-code reading in the standard range is built but switched off, because it has not yet been verified against a real vehicle; it is not offered anywhere in the UI and the app does not claim it.

The notes field holds 4,000 characters, so the background mode gets one paragraph there. If review asks
about `UIBackgroundModes: bluetooth-central` (guideline 2.5.4), this is the longer answer:

> The app records a drive: while a session is live it reads the vehicle's data continuously from the Bluetooth LE adapter the user connected, and stores it on the device. The background mode is declared so that this recording does not stop when the user locks the phone or switches to a navigation app during the drive. It is used only while a session the user started is connected to that adapter; the app does not scan in the background and connects to no other device. If the link to that adapter drops while the app is in the background (the user walks away from the car at a stop), the app leaves one connection request for that same adapter with iOS, and the recording goes on when the adapter is back in range; after 4 hours the session is not continued. With the app on screen the reconnect is given up after 90 seconds. When the user disconnects, all Bluetooth activity ends. In the background the app sends read requests only; the write actions above need the app on screen and a confirmation each time. A Wi-Fi adapter is not kept alive in the background: that session is paused when the phone locks and continued when the user returns. Profile > Recording explains this to the user and has the switch that keeps the screen on while recording (on by default). To see it without a car: this needs an adapter; without one, the background mode is never exercised because no session can become live.

If review rejects it under guideline 2.1 for not being exercisable, the fix is a demo mode that
replays a recorded session — see "Open" below.

## Screenshots

Two sets per language, because the app is universal and App Store Connect will not let a universal app be
submitted without an iPad set: 6.9" (1320 × 2868), which covers every iPhone size, and 12.9" (2048 × 2732),
which covers every iPad. Nine shots each, taken on the iPhone 17 Pro Max and iPad Pro 12.9" simulators with
`tools/fake-elm` driving a live session, in this order:

1. A live session: readings with their identifiers.
2. Readiness: the self-tests an inspection looks at.
3. The adapter measured — speed, drops, what it can carry.
4. Adapter traffic, every byte that went over the wire.
5. Garage with a vehicle and the scan control.
6. The vehicle: what it said it is, and its last readings.
7. A report: the summary strip and what the vehicle said it is.
8. The report's range bars.
9. Profile: what the app can and cannot do.

They live in `docs/store/screenshots/<language>/<appearance>/`, and the iPad ones under
`docs/store/screenshots/ipad/<language>/<appearance>/`. The App Store set is the dark one in each language;
the Turkish light set is kept for checking the app, not for the listing.

The language has to match the localisation it is uploaded to. On the iPhone that is enough to do with
`-AppleLanguages "(en)"` at launch, but an iPad also prints the date in its status bar, and that comes from
the device rather than the app — so the iPad sets are taken by setting `AppleLanguages` and `AppleLocale` in
the simulator's own `.GlobalPreferences.plist` and rebooting it, once per language.

`tools/appstore/screenshots.py` uploads a set to the newest version record; it takes `ipad` as its argument
for the iPad set and defaults to the iPhone one. A version created through the API carries no text of its
own, so `tools/appstore/newversion.py` opens the next version and copies the listing over from the one
before it, with the release note in place of the old one.

## Fault codes are not claimed

`Features.faultCodes` is `false` in this build, so the Codes tab does not exist and the app cannot read
fault memory. Nothing in the listing, the screenshots or the review notes may say otherwise: a feature
the reviewer cannot find is a rejection under guideline 2.3.1, and a claim the app does not keep is
worse than a shorter description. When the flag goes back on, the paragraph comes back with it.

## Open

- ~~**Privacy policy and support hosting.**~~ Done. The pages live in `docs/site/` and GitHub Pages
  serves them from this repository's `/docs` folder on `master`, which is why the repository is
  public — GitHub only serves Pages from a private repository on a paid plan. Nothing in it is
  sensitive: no recordings, no database, no real VIN, only the synthetic `VF1TESTVAN1234567` the fake
  adapter reports. Both URLs are in the listing:
  `https://tahaknd.github.io/automulti/site/privacy.html` (privacy policy, both localisations) and
  `https://tahaknd.github.io/automulti/site/index.html` (support URL, both localisations).
  Changing either page is a push; Pages rebuilds on its own.
- **App Review contact phone.** A required field that the App Store Connect API does not carry on the
  account, so it has to be supplied by hand.
- **App Privacy declaration.** "Data Not Collected" for every category in the live version. **Must be
  changed by hand in the App Store Connect web interface when the session-sharing build is submitted** —
  see "App Privacy" above for the new answers. The API has no endpoint for the questionnaire.
- **Demo mode.** The strongest answer to guideline 2.1, and useful to anyone deciding whether to buy an
  adapter: ship one recorded session the app can replay. Not built.
