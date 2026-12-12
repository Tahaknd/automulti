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
REVIEW_NOTES = """AutoMulti reads a car through a separate OBD-II adapter (Bluetooth LE or Wi-Fi) plugged into the car's diagnostic port. The adapter is third-party hardware and is not included with the app. Hardware is required to see live vehicle data.

WITHOUT AN ADAPTER, which is how you will see the app:
- The app opens to the Garage tab and shows three steps explaining how to begin.
- "Scan" starts a real Bluetooth LE scan. It finds no OBD adapter because none is present; any other BLE device in range is listed with the reason it is not considered an adapter.
- The Reports and Profile tabs work fully. Profile states in the app itself what the app can and cannot do, and holds the Pro mode switch described below.
- Wi-Fi adapter: tapping "Wi-Fi adapter" in the Garage tab opens a host and port field. Any TCP endpoint speaking the ELM327 command set will connect.

WHAT IT SENDS TO THE VEHICLE, BY DEFAULT:
Read requests only. Standard SAE J1979 / ISO 15031-5 — mode 01 (current data), 02 (freeze frame), 06 (test results), 09 (vehicle information) and the readiness bytes — and, in the optional module scan, the ISO 14229 read services 0x22 (ReadDataByIdentifier) and 0x19 (ReadDTCInformation). All of these are reads and change nothing in the vehicle.

NEW IN THIS VERSION — AN OPTIONAL WRITE PATH:
This release adds "Pro mode": a switch in Profile that is OFF by default and that only the user can turn on. While it is on, and only then, two kinds of action become available:
- clearing one control module's fault memory (ISO 14229 service 0x14);
- writing a coding value or a data identifier (service 0x2E): as raw bytes under "Advanced" on the module-scan screen, as a named setting on the Features screen (a catalogue entry that changes documented bits of such a value), or as a restore of values from a backup of the car the user took earlier (Backups; taking a backup only reads).

Each one is gated, in this order, every single time:
1. Pro mode must be on; the controls do not exist in the interface otherwise.
2. The user confirms that exact action in a dialog naming the module and listing the bytes that will change.
3. The app asks the vehicle for its road speed at that moment (01 0D) and refuses if the car is moving or does not answer. A speed that is not known is not treated as a speed of zero.
4. A safety-relevant module (engine, gearbox, steering, brakes, airbag) needs a second, separate acknowledgement.
5. The current value is read and stored on the device before anything is sent, so the user can put it back, and the written value is read back and verified afterwards.

No write is ever sent on its own or in the background. A confirmation covers exactly the writes it lists (one for a raw value; a named setting or a restore can list several), is valid once and for one minute, and each listed write is still checked on its own: the speed, a stored backup of the value it replaces, the read-back. All of this is enforced at a single point in code — WritePolicy.permits, called in Elm327Adapter before any frame leaves the phone. A request that is not a read service and was not approved by the user is not sent.

BACKGROUND MODE (bluetooth-central): used only while a session the user started is reading their Bluetooth LE adapter, so a drive recording does not stop when the phone locks. Reads only; nothing scans or connects in the background. See Profile > Recording.

Security access (0x27) is seed/key transport only, used solely when the user types in their own access code. The app contains no key solver, and no immobilizer, key-programming, ECU-reflashing or airbag crash-data function.

Fault-code reading in the standard OBD range is built but still switched off, so the "Codes" tab is not shown; the module scan reads each module's own fault memory instead.

PRIVACY:
There is no account. Everything stays on the device unless the user turns on optional session sharing (off by default; the offer appears on the live screen and the switch is in Profile), which sends diagnostic sessions to api.automulti.com carrying no personal identifier — no account, no device or advertising identifier, no location, and no stored IP address. The VIN is sent over HTTPS only to be turned into a keyed hash on the server and is not stored; its serial number is removed from the traffic on the phone before it is sent. The user can switch sharing off and delete everything this install has sent, from Profile. Sharing a report is the other way data leaves the phone."""
