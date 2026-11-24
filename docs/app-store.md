# App Store submission — AutoMulti

What App Store Connect asks for, and the answer for each. Everything here is content, not code: nothing in
this file changes the build.

## Listing

| Field | Value |
|---|---|
| Name | AutoMulti |
| Subtitle (EN) | Read what your car reports |
| Subtitle (TR) | Arabanın söylediğini oku |
| Primary category | Utilities |
| Secondary category | Developer Tools |
| Age rating | 4+ |
| Price | Free |
| Localisations | English (primary), Turkish |

### Description — English

AutoMulti reads your car through a standard OBD-II adapter and shows you what the car itself reported.
Nothing more.

It reads live values over OBD-II — engine speed, coolant temperature, load, fuel trims, oxygen sensors,
intake and throttle readings — and writes the identifier each value came from next to it, so you can
trace any number back to the request that produced it.

It reads the fault memory of the control units in the standard OBD address range, and says for each code
whether the fault is happening now or is only remembered from an earlier drive.

It recognises the car from what the car says about itself. There is no make and model to pick from a list.
Connect, and AutoMulti files the session under that vehicle.

Every session becomes a report you can read on the phone or export as Markdown or JSON. Each report states
what it could not see, because a reader who does not know the limits cannot judge the findings.

What it does not do: it does not reach the ABS, airbag, body or comfort modules, which live at
manufacturer-specific addresses this app does not guess at. It does not give you a repair diagnosis. It
does not clear codes or write anything to the car. It reports; it does not conclude.

No account. No server. Everything stays on your phone.

Requires a separate OBD-II adapter (Bluetooth LE or Wi-Fi). Not included.

### Description — Turkish

AutoMulti, arabanı standart bir OBD-II adaptörüyle okur ve sana yalnızca arabanın kendi söylediğini
gösterir. Fazlasını değil.

Canlı değerleri OBD-II üzerinden okur — motor devri, soğutma suyu sıcaklığı, motor yükü, yakıt düzeltmeleri,
oksijen sensörleri, emme ve gaz kelebeği değerleri — ve her değerin yanına hangi tanımlayıcıdan geldiğini
yazar; böylece her sayıyı onu üreten isteğe kadar geri takip edebilirsin.

Standart OBD adres aralığındaki kontrol ünitelerinin arıza hafızasını okur ve her kod için arızanın şu an mı
olduğunu yoksa önceki bir sürüşten mi hatırlandığını söyler.

Aracı, aracın kendi söylediklerinden tanır. Listeden marka model seçmek yok. Bağlan, AutoMulti oturumu o
aracın altına kaydeder.

Her oturum bir rapora dönüşür; telefonda okuyabilir, Markdown veya JSON olarak dışa aktarabilirsin. Her
rapor neyi göremediğini de yazar, çünkü sınırları bilmeyen biri bulguları değerlendiremez.

Yapmadıkları: ABS, airbag, gövde ve konfor modüllerine ulaşmaz — onlar üreticiye özel adreslerde durur ve bu
uygulama adres tahmin etmez. Arıza teşhisi koymaz. Kod silmez, araca hiçbir şey yazmaz. Bildirir, karar
vermez.

Hesap yok. Sunucu yok. Her şey telefonunda kalır.

Ayrı bir OBD-II adaptörü gerekir (Bluetooth LE veya Wi-Fi). Dâhil değildir.

### Keywords

`obd2,obd,elm327,arıza kodu,dtc,araç,diagnostic,can bus,motor,scan tool,araba,ecu`

## App Privacy

Answer **Data Not Collected** to every category. The app has no account, no server, no analytics and no
third-party SDKs. The only egress is a report the person shares themselves.

Privacy policy URL: required even when nothing is collected. The text is in
[privacy-policy.md](privacy-policy.md); it has to be published at a public URL before submitting.

## Export compliance

`ITSAppUsesNonExemptEncryption` is `false` in the Info.plist. The app uses no encryption of its own; OBD
traffic is plain text over Bluetooth LE or TCP.

## Review notes — the part that matters

The reviewer will not have an OBD adapter. State this plainly rather than hoping it goes unnoticed:

> AutoMulti reads a car through a separate OBD-II adapter (Bluetooth LE or Wi-Fi) plugged into the car's
> diagnostic port. The adapter is third-party hardware and is not included with the app.
>
> Without an adapter and a vehicle, the app opens to the Garage tab and shows how to begin; Scan finds no
> adapters because none is present. The Reports and Profile tabs work without hardware.
>
> The app only reads. It sends standard OBD-II read requests (SAE J1979 modes 01, 03, 06, 07, 09, 0A and
> ISO 14229 service 0x19 ReadDTCInformation) and never writes to the vehicle, clears codes or actuates
> anything.
>
> There is no account and no server. All data stays on the device.

If review rejects it under guideline 2.1 for not being exercisable, the fix is a demo mode that replays a
recorded session — see "Open" below.

## Screenshots

Required: 6.9" (1320 × 2868). One set covers all iPhone sizes.

Planned five, in this order:

1. Garage with a vehicle and the scan control.
2. A live session: readings with their identifiers.
3. Fault codes, showing the now/remembered distinction.
4. A report.
5. Profile: what the app can and cannot do.

Take them on the 6.9" simulator with real-looking data, not an empty install. The app follows
the phone's appearance, so take the set in dark and check the same screens in light before submitting.

## Open

- **Privacy policy hosting.** The repository is private, so GitHub Pages will not serve it as-is. Needs a
  public page somewhere.
- **Demo mode.** The strongest answer to guideline 2.1, and useful to anyone deciding whether to buy an
  adapter: ship one recorded session the app can replay. Not built.
- **Support URL and marketing contact e-mail** are required fields and are not decided yet.
