# Sets the TestFlight "What to Test" notes on the newest processed build, in English and Turkish.
#
# This is separate from newversion.py's release notes: those go to App Store customers, these go to the
# testers, and the two say different things. A build uploaded for TestFlight alone never reaches the version
# record at all, so there is nowhere else to write them.
#
# Usage: uv run --with "pyjwt[crypto]" python testflight.py [build-number]
# With no argument it takes the highest build number App Store Connect reports.
import sys
from asc import call, app_id

WHAT_TO_TEST = {
    "en-US": """Build {build} — the module scan and the offline coding tools.

Everything here reads. The app sends no write, clears no fault code and actuates nothing; two
separate allowlists refuse a write service before it is put on the wire.

What to try:
1. Connect the adapter, let the vehicle be recognised, then open Module scan.
   - On a VW-group car it now asks the gateway which control units the car was built with and
     scans exactly those, instead of walking the whole catalogue. Faster, and it stops inventing
     modules the car does not have.
   - On any other make it reads each standard address with standard UDS. Allow it time: this
     sweeps the full 0x700-0x7F7 range and can take about two and a half minutes.
   - On a BMW it needs an adapter that supports ATCEA (Vgate iCar Pro, vLinker, OBDLink). This
     path has not been tried on a car yet - please say what happens, including a failure.
2. Open a fault. It should now show what the module stored with it: how often, its priority, the
   mileage and the date, plus the SAE J2012 failure-type name.
3. Profile > Coding tools. All four tabs work with no car and no adapter: paste an OBDeleven text
   backup, check an MK60 ABS coding, work out an SVM key or a dataset checksum, decode a VIN or
   a PR code.

What we need from you: whether a module the car really has was missed, whether anything shown is
wrong for your car, and how long the scan took. A wrong reading matters more to us than a crash.""",
    "tr": """Build {build} — modül taraması ve çevrimdışı kodlama araçları.

Buradaki her şey okuma. Uygulama hiçbir yazma göndermiyor, arıza silmiyor, hiçbir şeyi
tetiklemiyor; iki ayrı izin listesi yazma servisini tele çıkmadan reddediyor.

Denenecekler:
1. Adaptörü bağla, araç tanınsın, sonra Modül taraması'nı aç.
   - VW grubu bir araçta artık geçide aracın hangi kontrol üniteleriyle üretildiğini soruyor ve
     tam o listeyi tarıyor, kataloğun tamamını gezmiyor. Hem hızlı, hem araçta olmayan modülleri
     uydurmuyor.
   - Diğer markalarda her standart adresi standart UDS ile okuyor. Süre tanıyın: 0x700–0x7F7
     aralığının tamamını geziyor, iki buçuk dakika kadar sürebilir.
   - BMW'de ATCEA destekleyen bir adaptör gerekiyor (Vgate iCar Pro, vLinker, OBDLink). Bu yol
     henüz araçta denenmedi — ne olduğunu yazın, başarısızlığı da.
2. Bir arızayı aç. Modülün onunla birlikte sakladıklarını göstermesi lazım: kaç kez, önceliği,
   kilometre ve tarih, ayrıca SAE J2012 hata tipi adı.
3. Profil > Kodlama araçları. Dört sekme de araçsız ve adaptörsüz çalışıyor: OBDeleven metin
   yedeği yapıştır, MK60 ABS kodlamasını kontrol et, SVM anahtarı veya veri seti toplamı hesapla,
   VIN veya PR kodu çöz.

Bizim ihtiyacımız: araçta gerçekten olan bir modül atlandı mı, gösterilen bir şey sizin aracınız
için yanlış mı, ve tarama ne kadar sürdü. Yanlış bir okuma bizim için çökmekten daha önemli.""",
}


def main():
    aid = app_id()
    builds = call("GET", f"/v1/builds?filter[app]={aid}&limit=20&sort=-version")["data"]
    if len(sys.argv) > 1:
        want = sys.argv[1]
        picked = [b for b in builds if b["attributes"]["version"] == want]
        assert picked, f"build {want} is not in the newest 20 builds"
        build = picked[0]
    else:
        build = builds[0]
    bid, attrs = build["id"], build["attributes"]
    print(f"build {attrs['version']}  processing={attrs.get('processingState')}  {bid}")
    if attrs.get("processingState") != "VALID":
        print("still processing: the notes can be written anyway, but TestFlight will not hand it out yet")

    existing = {loc["attributes"]["locale"]: loc["id"]
                for loc in call("GET", f"/v1/builds/{bid}/betaBuildLocalizations")["data"]}
    for locale, text in WHAT_TO_TEST.items():
        text = text.format(build=attrs["version"])
        if locale in existing:
            call("PATCH", f"/v1/betaBuildLocalizations/{existing[locale]}",
                 {"data": {"type": "betaBuildLocalizations", "id": existing[locale],
                           "attributes": {"whatsNew": text}}})
            print(f"  {locale}: updated")
        else:
            call("POST", "/v1/betaBuildLocalizations",
                 {"data": {"type": "betaBuildLocalizations",
                           "attributes": {"locale": locale, "whatsNew": text},
                           "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
            print(f"  {locale}: created")


if __name__ == "__main__":
    main()
