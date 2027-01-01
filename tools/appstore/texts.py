# -*- coding: utf-8 -*-
# The owner of the exclusive rights, with the year they were obtained. App Store Connect refuses to
# add a version for review without it.
COPYRIGHT = "2026 Taha Çalışkan"

# The App Store indexes the name, the subtitle and the keyword field — and nothing else. The
# description is not searched, only read. So the 30 characters of each of these are the whole of
# this app's discoverability, and a name that is only the brand spends them on a word nobody
# searches for (ASO audit, docs/store/aso-audit.md, 2026-12-11).
#
# Deliberately absent from the name and the subtitle: "diagnosis" / "teşhis". The app does not
# diagnose, and the listing is not the place to start claiming it. The word stays in KEYWORDS,
# where it matches a search without making a claim on the page.
NAME = {"en-US": "AutoMulti: OBD2 Live Car Data", "tr": "AutoMulti: OBD2 Araç Verisi"}

SUBTITLE = {"en-US": "Live OBD2 data and readiness", "tr": "Canlı OBD2 verisi ve muayene"}

DESC_EN = """AutoMulti reads your car through a standard OBD-II adapter and shows you what the car itself reported. Nothing more.

It reads live values over OBD-II — engine speed, coolant temperature, calculated load, fuel trims, oxygen sensors, intake and throttle readings, and well over a hundred more — and writes the identifier each value came from next to it, so you can trace any number back to the request that produced it.

It recognises the car from what the car says about itself. There is no make and model to pick from a list. Connect, and AutoMulti files the session under that vehicle.

It reads the emissions readiness your annual inspection looks at: whether the warning light is commanded on, how many faults are stored, and which of the car's own self-tests have finished since the codes were last cleared. It never says passed or failed — the rules differ by country and by station, and a verdict would be this app claiming something no OBD request ever told it.

It measures the adapter too. A cheap clone that drops multi-frame replies will make any app look broken, so AutoMulti times the link, counts what came back, and shows you every byte that went over the wire.

Every session becomes a report you can read on the phone or share as Markdown or JSON. Each report states what it could not see, because a reader who does not know the limits cannot judge the findings.

What it does not do: it does not give you a repair diagnosis, and it does not promise to have found every control unit. The module scan does reach ABS, airbag, body and comfort modules, but only the ones that answer on an address pairing it tries and then name themselves; anything else is simply not listed, which is not evidence the car does not have it.

By default it only reads. Clearing one module's fault memory, or writing a coding value, is possible only after you turn on Pro mode yourself in Profile — and then one action at a time, with the car standing still for engine, transmission, brake, steering, airbag and unknown units, after a confirmation that lists the bytes about to change, with the old value kept on the phone so you can put it back. It reports; it does not conclude.

No account. Sessions are shared with AutoMulti under a random ID to improve the app; the app tells you on the live screen before anything is sent, and one tap turns it off.

Requires a separate OBD-II adapter (Bluetooth LE or Wi-Fi). Not included."""

DESC_TR = """AutoMulti, arabanı standart bir OBD-II adaptörüyle okur ve sana yalnızca arabanın kendi söylediğini gösterir. Fazlasını değil.

Canlı değerleri OBD-II üzerinden okur — motor devri, soğutma suyu sıcaklığı, hesaplanan motor yükü, yakıt düzeltmeleri, oksijen sensörleri, emme ve gaz kelebeği değerleri ve yüzü aşkın başkası — ve her değerin yanına hangi tanımlayıcıdan geldiğini yazar; böylece her sayıyı onu üreten isteğe kadar geri takip edebilirsin.

Aracı, aracın kendi söylediklerinden tanır. Listeden marka model seçmek yok. Bağlan, AutoMulti oturumu o aracın altına kaydeder.

Muayenenin baktığı emisyon hazırlığını okur: arıza lambasının yanması isteniyor mu, kaç arıza saklı, ve aracın kendi öz testlerinden hangileri kodlar silindiğinden beri tamamlanmış. Geçti ya da kaldı demez — kurallar ülkeye ve istasyona göre değişir, karar vermek bu uygulamanın hiçbir OBD isteğinin söylemediği bir şeyi iddia etmesi olurdu.

Adaptörü de ölçer. Çok çerçeveli cevapları düşüren ucuz bir klon her uygulamayı bozuk gösterir; bu yüzden AutoMulti bağlantıyı süreler, ne döndüğünü sayar ve hat üzerinden geçen her baytı sana gösterir.

Her oturum bir rapora dönüşür; telefonda okuyabilir, Markdown veya JSON olarak paylaşabilirsin. Her rapor neyi göremediğini de yazar, çünkü sınırları bilmeyen biri bulguları değerlendiremez.

Yapmadıkları: arıza teşhisi koymaz ve bütün kontrol ünitelerini bulduğunu garanti etmez. Modül taraması ABS, airbag, gövde ve konfor modüllerine ulaşır, ama yalnızca denediği adres eşleşmesinde cevap verip kendini adlandıranlara; diğerleri listede hiç görünmez, bu da araçta olmadıklarının kanıtı değildir.

Varsayılan olarak yalnızca okur. Bir modülün arıza hafızasını silmek ya da kodlama değeri yazmak, ancak Profil'den Pro modu kendin açarsan mümkün — o zaman da tek tek, değişecek baytları gösteren bir onaydan sonra ve eski değer telefonda saklanarak, geri alabilesin diye. Motor, şanzıman, fren, direksiyon, hava yastığı ve bilinmeyen üniteler için araç durmalı. Bildirir, karar vermez.

Hesap yok. Oturumlar, uygulamayı geliştirmek için rastgele bir kimlikle AutoMulti ile paylaşılır; uygulama bir şey göndermeden önce bunu canlı ekranda söyler ve tek dokunuşla kapatırsın.

Ayrı bir OBD-II adaptörü gerekir (Bluetooth LE veya Wi-Fi). Dâhil değildir."""

# No word that the name or the subtitle already carries: Apple matches across all three fields, so
# repeating one here spends characters twice. "fault"/"code" and "arıza"/"kod" are honest — the
# module scan does read a module's fault memory — and two-word terms are split, because the space
# costs a character Apple does not need.
KEYWORDS = {
    "en-US": "obd,elm327,obdii,scanner,diagnostic,dtc,fault,code,ecu,engine,vehicle,sensor,inspection,bluetooth",
    "tr": "obd,elm327,obdii,teşhis,arıza,kod,hata,dtc,motor,tarayıcı,araba,ecu,sensör,bluetooth,okuyucu",
}
# Promotional text sits above the description and is the one field that can be changed without
# shipping a version, so it carries whatever is newest.
PROMO = {
    "en-US": "The module scan now reaches every make: ABS, airbag, body and comfort units, each with its own part number, software version and fault memory. Read-only by default.",
    "tr": "Modül taraması artık her markada: ABS, airbag, gövde ve konfor üniteleri, her biri kendi parça numarası, yazılım sürümü ve arıza hafızasıyla. Varsayılan salt-okunur.",
}
REVIEW_NOTES = """AutoMulti reads a car through a separate OBD-II adapter (Bluetooth LE or Wi-Fi) in the car's diagnostic port. The adapter is third-party hardware, not included, and needed to see any live data.

WITHOUT AN ADAPTER, which is how you will see the app: it opens to Garage with three steps to begin, and Reports and Profile work fully (Pro mode's switch is in Profile). "Scan" runs a real Bluetooth LE scan and finds no OBD adapter; other BLE devices in range are listed with the reason each is not one. A device that advertises nothing may be briefly connected to read its service list, which is how a silent adapter is found; nothing is written.

WHAT IT SENDS TO THE VEHICLE, BY DEFAULT:
Read requests only. Standard SAE J1979 modes 01, 02, 06, 09 and the readiness bytes, plus ISO 14229 read services 0x22 and 0x19 in the optional module scan. All are reads and change nothing.

THE OPTIONAL WRITE PATH (added in 1.3):
"Pro mode" is a switch in Profile, OFF by default, that only the user turns on. While it is on, and only then, two actions exist: clearing one module's fault memory (0x14) and writing a coding value or data identifier (0x2E) — raw bytes under "Advanced", a named setting on Features, or a backup the user took earlier (taking one only reads).

Each is gated, in this order, every time:
1. Pro mode must be on; the controls do not exist otherwise.
2. The user confirms that action in a dialog naming the module and the bytes that will change.
3. It asks the road speed (01 0D) then. No answer: refused. Moving: only known comfort/information modules (e.g. climate, infotainment); all others refused.
4. A safety-relevant module (engine, gearbox, steering, brakes, airbag) needs a second acknowledgement.

No write is ever sent on its own or in background. A confirmation is valid once, for one minute, and each write it lists is checked on its own. Security access (0x27) is seed/key transport only, for a code the user types: no key solver, no immobilizer, key-programming, ECU-reflashing or airbag crash-data function.

BACKGROUND MODE (bluetooth-central): only while a session the user started reads their BLE adapter, so a drive recording survives the phone locking. Reads only; nothing scans or connects in background. Fault-code reading in the standard OBD range is built but off, so the "Codes" tab is hidden; the module scan reads each module's own fault memory instead.

BUNDLED REFERENCE DATA (why content rights says third-party content is used): the app ships and displays tables it did not author — fault-code titles, parameter definitions, ECU addressing facts, firmware strings recorded on named vehicles and CAN signal names. Each is named, with its licence and what was taken, in THIRD_PARTY_NOTICES.txt in the bundle. No carmaker software, repair procedure or coding definition is included, and nothing claims manufacturer endorsement.

PRIVACY: no account. The AI tab sends the typed question and, unless "Send vehicle context" is switched off, make, model, year, codes read and recent live values to api.automulti.com, which relays to a third-party model: no VIN, install ID or location, nothing before the user sends a question, only a daily count stored. The screen says answers are guidance, not a diagnosis. The other path is session sharing (on by default; announced with a ticked box on the live screen before anything is sent; switch there and in Profile), which sends sessions to api.automulti.com with no account, device or advertising identifier, no location and no stored IP. The switch in Profile lists in full what a session carries: control-unit scans, readings, fault codes, raw adapter traffic, failed connections with their error, and Pro-mode writes with the values they replaced. The VIN goes over HTTPS only to become a keyed hash on the server and is not stored; its serial is stripped from the traffic on the phone first. Sharing can be switched off and all this install sent deleted, from Profile."""
