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

By default it only reads. Clearing one module's fault memory, or writing a coding value, is possible only after you turn on Pro mode yourself in Profile — and then one action at a time, with the car standing still, after a confirmation that lists the bytes about to change, with the old value kept on the phone so you can put it back. It reports; it does not conclude.

No account. Everything stays on your phone unless you turn on optional session sharing, which is off until you do.

Requires a separate OBD-II adapter (Bluetooth LE or Wi-Fi). Not included."""

DESC_TR = """AutoMulti, arabanı standart bir OBD-II adaptörüyle okur ve sana yalnızca arabanın kendi söylediğini gösterir. Fazlasını değil.

Canlı değerleri OBD-II üzerinden okur — motor devri, soğutma suyu sıcaklığı, hesaplanan motor yükü, yakıt düzeltmeleri, oksijen sensörleri, emme ve gaz kelebeği değerleri ve yüzü aşkın başkası — ve her değerin yanına hangi tanımlayıcıdan geldiğini yazar; böylece her sayıyı onu üreten isteğe kadar geri takip edebilirsin.

Aracı, aracın kendi söylediklerinden tanır. Listeden marka model seçmek yok. Bağlan, AutoMulti oturumu o aracın altına kaydeder.

Muayenenin baktığı emisyon hazırlığını okur: arıza lambasının yanması isteniyor mu, kaç arıza saklı, ve aracın kendi öz testlerinden hangileri kodlar silindiğinden beri tamamlanmış. Geçti ya da kaldı demez — kurallar ülkeye ve istasyona göre değişir, karar vermek bu uygulamanın hiçbir OBD isteğinin söylemediği bir şeyi iddia etmesi olurdu.

Adaptörü de ölçer. Çok çerçeveli cevapları düşüren ucuz bir klon her uygulamayı bozuk gösterir; bu yüzden AutoMulti bağlantıyı süreler, ne döndüğünü sayar ve hat üzerinden geçen her baytı sana gösterir.

Her oturum bir rapora dönüşür; telefonda okuyabilir, Markdown veya JSON olarak paylaşabilirsin. Her rapor neyi göremediğini de yazar, çünkü sınırları bilmeyen biri bulguları değerlendiremez.

Yapmadıkları: arıza teşhisi koymaz ve bütün kontrol ünitelerini bulduğunu garanti etmez. Modül taraması ABS, airbag, gövde ve konfor modüllerine ulaşır, ama yalnızca denediği adres eşleşmesinde cevap verip kendini adlandıranlara; diğerleri listede hiç görünmez, bu da araçta olmadıklarının kanıtı değildir.

Varsayılan olarak yalnızca okur. Bir modülün arıza hafızasını silmek ya da kodlama değeri yazmak, ancak Profil'den Pro modu kendin açarsan mümkün — o zaman da tek tek, araç dururken, değişecek baytları gösteren bir onaydan sonra ve eski değer telefonda saklanarak, geri alabilesin diye. Bildirir, karar vermez.

Hesap yok. Sen açmadıkça her şey telefonunda kalır; isteğe bağlı oturum paylaşımı varsayılan olarak kapalıdır.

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
REVIEW_NOTES = """AutoMulti reads a car through a separate OBD-II adapter (Bluetooth LE or Wi-Fi) plugged into the car's diagnostic port. The adapter is third-party hardware, not included, and required to see any live vehicle data.

WITHOUT AN ADAPTER, which is how you will see the app:
- It opens to the Garage tab and shows three steps explaining how to begin.
- "Scan" runs a real Bluetooth LE scan and finds no OBD adapter, because none is present; any other BLE device in range is listed with the reason it is not one. A device that advertises nothing may be briefly connected to read its service list; that is how a silent adapter is found. Nothing is written.
- Reports and Profile work fully; Profile holds the Pro mode switch below.

WHAT IT SENDS TO THE VEHICLE, BY DEFAULT:
Read requests only. Standard SAE J1979 modes 01, 02, 06, 09 and the readiness bytes, plus ISO 14229 read services 0x22 and 0x19 in the optional module scan. All are reads and change nothing.

THE OPTIONAL WRITE PATH (added in 1.3; unchanged in this version):
"Pro mode" is a switch in Profile, OFF by default, that only the user can turn on. While it is on, and only then, two actions become available: clearing one module's fault memory (0x14), and writing a coding value or data identifier (0x2E) — as raw bytes under "Advanced", as a named setting on Features, or restored from a backup the user took earlier (taking one only reads).

Each is gated, in this order, every time:
1. Pro mode must be on; the controls do not exist otherwise.
2. The user confirms that exact action in a dialog naming the module and the bytes that will change.
3. The app asks the vehicle for its road speed (01 0D) then and refuses if the car is moving or does not answer; an unknown speed is not treated as zero.
4. A safety-relevant module (engine, gearbox, steering, brakes, airbag) needs a second, separate acknowledgement.
5. The old value is read and stored on the device first; the written value is read back and verified.

No write is ever sent on its own or in the background. A confirmation is valid once, for one minute, and each write it lists is checked on its own. All of it is enforced at one point in code — WritePolicy.permits, called in Elm327Adapter before any frame leaves the phone. Security access (0x27) is seed/key transport only, used when the user types in their own code: no key solver, and no immobilizer, key-programming, ECU-reflashing or airbag crash-data function.

BACKGROUND MODE (bluetooth-central): only while a session the user started is reading their BLE adapter, so a drive recording does not stop when the phone locks. Reads only; nothing scans or connects in the background. Fault-code reading in the standard OBD range is built but switched off, so the "Codes" tab is not shown; the module scan reads each module's own fault memory instead.

BUNDLED REFERENCE DATA (why content rights says third-party content is used): the app ships and displays tables it did not author — fault-code titles, parameter definitions and ECU addressing facts. Each is named, with its licence and what was taken, in THIRD_PARTY_NOTICES.txt in the bundle. No carmaker software, repair procedure or coding definition is included, and nothing claims manufacturer endorsement.

PRIVACY: no account. Everything stays on the device unless the user turns on optional session sharing (off by default, switch in Profile), which sends diagnostic sessions to api.automulti.com with no account, device or advertising identifier, no location and no stored IP address. The switch lists in full what a session carries before it is turned on: control-unit scans, readings, fault codes, raw adapter traffic, plus failed connections with their error and Pro-mode writes with the values they replaced. The VIN is sent over HTTPS only to be turned into a keyed hash on the server and is not stored; its serial is stripped from the traffic on the phone first. Sharing can be switched off and everything this install sent deleted, from Profile."""
