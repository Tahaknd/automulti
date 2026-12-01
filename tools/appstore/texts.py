# -*- coding: utf-8 -*-
# The owner of the exclusive rights, with the year they were obtained. App Store Connect refuses to
# add a version for review without it.
COPYRIGHT = "2026 Taha Çalışkan"

SUBTITLE = {"en-US": "Read what your car reports", "tr": "Arabanın söylediğini oku"}

DESC_EN = """AutoMulti reads your car through a standard OBD-II adapter and shows you what the car itself reported. Nothing more.

It reads live values over OBD-II — engine speed, coolant temperature, calculated load, fuel trims, oxygen sensors, intake and throttle readings, and well over a hundred more — and writes the identifier each value came from next to it, so you can trace any number back to the request that produced it.

It recognises the car from what the car says about itself. There is no make and model to pick from a list. Connect, and AutoMulti files the session under that vehicle.

It reads the emissions readiness your annual inspection looks at: whether the warning light is commanded on, how many faults are stored, and which of the car's own self-tests have finished since the codes were last cleared. It never says passed or failed — the rules differ by country and by station, and a verdict would be this app claiming something no OBD request ever told it.

It measures the adapter too. A cheap clone that drops multi-frame replies will make any app look broken, so AutoMulti times the link, counts what came back, and shows you every byte that went over the wire.

Every session becomes a report you can read on the phone or share as Markdown or JSON. Each report states what it could not see, because a reader who does not know the limits cannot judge the findings.

What it does not do: it does not reach the ABS, airbag, body or comfort modules, which live at manufacturer-specific addresses this app does not guess at. It does not give you a repair diagnosis. It does not clear codes or write anything to the car. It reports; it does not conclude.

No account. No server. Everything stays on your phone.

Requires a separate OBD-II adapter (Bluetooth LE or Wi-Fi). Not included."""

DESC_TR = """AutoMulti, arabanı standart bir OBD-II adaptörüyle okur ve sana yalnızca arabanın kendi söylediğini gösterir. Fazlasını değil.

Canlı değerleri OBD-II üzerinden okur — motor devri, soğutma suyu sıcaklığı, hesaplanan motor yükü, yakıt düzeltmeleri, oksijen sensörleri, emme ve gaz kelebeği değerleri ve yüzü aşkın başkası — ve her değerin yanına hangi tanımlayıcıdan geldiğini yazar; böylece her sayıyı onu üreten isteğe kadar geri takip edebilirsin.

Aracı, aracın kendi söylediklerinden tanır. Listeden marka model seçmek yok. Bağlan, AutoMulti oturumu o aracın altına kaydeder.

Muayenenin baktığı emisyon hazırlığını okur: arıza lambasının yanması isteniyor mu, kaç arıza saklı, ve aracın kendi öz testlerinden hangileri kodlar silindiğinden beri tamamlanmış. Geçti ya da kaldı demez — kurallar ülkeye ve istasyona göre değişir, karar vermek bu uygulamanın hiçbir OBD isteğinin söylemediği bir şeyi iddia etmesi olurdu.

Adaptörü de ölçer. Çok çerçeveli cevapları düşüren ucuz bir klon her uygulamayı bozuk gösterir; bu yüzden AutoMulti bağlantıyı süreler, ne döndüğünü sayar ve hat üzerinden geçen her baytı sana gösterir.

Her oturum bir rapora dönüşür; telefonda okuyabilir, Markdown veya JSON olarak paylaşabilirsin. Her rapor neyi göremediğini de yazar, çünkü sınırları bilmeyen biri bulguları değerlendiremez.

Yapmadıkları: ABS, airbag, gövde ve konfor modüllerine ulaşmaz — onlar üreticiye özel adreslerde durur ve bu uygulama adres tahmin etmez. Arıza teşhisi koymaz. Kod silmez, araca hiçbir şey yazmaz. Bildirir, karar vermez.

Hesap yok. Sunucu yok. Her şey telefonunda kalır.

Ayrı bir OBD-II adaptörü gerekir (Bluetooth LE veya Wi-Fi). Dâhil değildir."""

KEYWORDS = {
    "en-US": "obd2,obd,elm327,diagnostic,can bus,engine,scan tool,car,ecu,vehicle,sensor,inspection",
    "tr": "obd2,obd,elm327,araç,teşhis,can bus,motor,tarayıcı,araba,ecu,sensör,muayene",
}

PROMO = {
    "en-US": "Every number carries the OBD request that produced it. No account, no server, no diagnosis — only what the vehicle reported.",
    "tr": "Her sayının yanında onu üreten OBD isteği yazar. Hesap yok, sunucu yok, teşhis yok — yalnızca aracın bildirdiği.",
}

REVIEW_NOTES = """AutoMulti reads a car through a separate OBD-II adapter (Bluetooth LE or Wi-Fi) plugged into the car's diagnostic port. The adapter is third-party hardware and is not included with the app. Hardware is required to see live vehicle data.

WITHOUT AN ADAPTER, which is how you will see the app:
- The app opens to the Garage tab and shows three steps explaining how to begin.
- "Scan" starts a real Bluetooth LE scan. It finds no OBD adapter because none is present; any other BLE device in range is listed with the reason it is not considered an adapter.
- The Reports and Profile tabs work fully. Profile states in the app itself what the app can and cannot do.
- Wi-Fi adapter: tapping "Wi-Fi adapter" in the Garage tab opens a host and port field. Any TCP endpoint speaking the ELM327 command set will connect.

WHAT IT SENDS TO THE VEHICLE:
Standard SAE J1979 / ISO 15031-5 requests only — mode 01 (current data), mode 09 (vehicle information), and the readiness bytes at 01 01 and 01 41. The app never writes to the vehicle, never clears fault codes, and never actuates anything. It is read-only by design and there is no code path that sends a write.

PRIVACY:
There is no account and no server. Everything stays on the device. The only way data leaves the phone is if the user shares a report themselves.

This is version 1.0. Fault-code reading is built but switched off, because it has not yet been verified against a real vehicle; it is not offered anywhere in the UI and the app does not claim it."""
