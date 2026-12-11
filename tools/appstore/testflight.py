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

WHAT_TO_TEST = """Build {build} — every make, the shared data package, and the first write path.

READ IS STILL THE DEFAULT. Nothing is written to your car unless you turn on Pro mode yourself
in Profile and then confirm each single action. Leave Pro mode off and this build behaves like
the last one, only on more cars.

What to try:
1. Module scan, on any make now. VW group as before; BMW over D-CAN needs an adapter that does
   ATCEA (vLinker, OBDLink, Vgate iCar Pro); anything else is read on the standard or 29-bit
   addresses. A full sweep can take about two and a half minutes — let it finish.
2. Open a fault. It should carry its title in your language and what the module stored at the
   moment it was set.
3. Tap a module's "Full identification", and try "Read DID" with a DID you know.
4. Readiness, Mode 06 results with units and limits, and the freeze frame are now read per
   control unit. A module that said nothing must read "no answer", never "no faults".
5. Brand modules tab: read-only values for your make. Rows from community data say so on
   themselves — tell us when one is wrong for your car.
6. K-line / J1850 cars: these should connect now. Protocol can also be picked by hand.

IF YOU TEST PRO MODE (Profile), read this first:
- Only with the car standing still, and preferably not on a car you depend on tomorrow.
- It can clear one module's fault memory, and write a coding value or a DID.
- Every action asks the car for its speed first, shows you the bytes that change, keeps the old
  value on the phone and reads the value back afterwards. Undo is in the same screen.
- Security access only ever uses a code you type in yourself. The app has no key solver.
- This path has had no real-car testing at all. If you are not comfortable, leave it off; the
  rest of the build does not need it.

What we need from you: a module the car really has but the scan missed, anything shown that is
wrong for your car, and how long the scan took. A wrong reading matters more to us than a crash."""

WHAT_TO_TEST_TR = """Build {build} — her marka, ortak veri paketi ve ilk yazma yolu.

VARSAYILAN HÂLÂ OKUMA. Profil'den Pro modu kendin açıp her işlemi tek tek onaylamadıkça aracına
hiçbir şey yazılmaz. Pro mod kapalıyken bu build bir öncekiyle aynı davranır, sadece daha çok
araçta.

Denenecekler:
1. Modül taraması, artık her markada. VW grubu eskisi gibi; BMW D-CAN için ATCEA destekleyen bir
   adaptör gerekiyor (vLinker, OBDLink, Vgate iCar Pro); diğerleri standart ya da 29-bit
   adreslerden okunuyor. Tam tarama iki buçuk dakika kadar sürebilir, bitmesini bekle.
2. Bir arızayı aç. Kendi dilinde başlığı ve modülün arıza anında sakladığı veriyle gelmeli.
3. Modülün "Tam kimlik"ine bas; bildiğin bir DID ile "DID oku"yu dene.
4. Hazırlık testleri, birimi ve limitiyle Mode 06 sonuçları ve donmuş kare artık kontrol ünitesi
   başına okunuyor. Cevap vermeyen modül "cevap yok" yazmalı, "arıza yok" değil.
5. Marka modülleri sekmesi: markana ait salt-okunur değerler. Topluluk verisinden gelen satırlar
   bunu kendi üstünde yazıyor — biri aracında yanlışsa bize söyle.
6. K-line / J1850 araçlar artık bağlanmalı. Protokolü elle de seçebilirsin.

PRO MODU DENEYECEKSEN, önce şunu oku:
- Yalnızca araç dururken ve tercihen yarın muhtaç olmadığın bir araçta.
- Bir modülün arıza hafızasını silebilir, kodlama değeri ya da DID yazabilir.
- Her işlem önce araca hızını sorar, değişecek baytları gösterir, eski değeri telefonda saklar ve
  yazdıktan sonra geri okur. Geri alma aynı ekranda.
- Güvenlik erişimi yalnızca senin yazdığın kodu kullanır. Uygulamada anahtar çözücü yok.
- Bu yol gerçek araçta hiç denenmedi. İçine sinmiyorsa kapalı bırak; build'in geri kalanı buna
  ihtiyaç duymuyor.

Bizim sana ihtiyacımız: aracında olduğu hâlde taramanın bulamadığı bir modül, aracın için yanlış
gösterilen bir şey ve taramanın ne kadar sürdüğü. Yanlış bir okuma bizim için çökmekten önemli."""

WHAT_TO_TEST = {"en-US": WHAT_TO_TEST, "tr": WHAT_TO_TEST_TR}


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
