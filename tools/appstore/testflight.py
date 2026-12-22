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

WHAT_TO_TEST = """Build {build} — two new reads, and a session that used to give up on itself.

Five changes, and three of them only show themselves on a real car. The CAN listen in item 2 is the one
we know least about: it has never run on a car, and it needs an older one.

READ IS STILL THE DEFAULT. Pro mode is off until you turn it on in Profile, and every write still asks the
car for its speed first and shows you the bytes before it sends anything. Nothing below writes — CAN listen
sends nothing to the car at all, it only configures the adapter and listens.

What to try, roughly in order of how likely it is to be wrong:
1. Module scan, the model banner. After a scan it names the model it worked out from the firmware of every
   control unit that answered, with how many answers it compared. Check it against what the car actually is.
   "Fits several models" and "not recognised" are both correct answers — the fingerprints cover mostly 2016
   and newer — but tell us if it names a model confidently and is simply wrong.
2. CAN listen, older cars only (roughly 2005-2015 Toyota, Honda, Hyundai/Kia, Nissan, Subaru, Mazda, Ford,
   GM, VW PQ). The button is on the module scan screen. It should either decode some values, or say it
   heard nothing because of a central gateway — that second answer is normal, not a fault. Tell us if it
   hangs, if the poll does not resume after it finishes, or if a value is plainly wrong (a wheel speed of
   900 km/h). Signal names come from opendbc and we have confirmed none of them on a car.
3. Let one control unit go quiet mid-scan, if you can. This is the bug: on a G20 the engine module said it
   was busy and stopped answering, and the app decided a different car had been plugged in and ended the
   session. The session should now stay alive as long as the units that do answer are the same ones.
4. The coding tab. It should sit right after Live instead of hiding under "More".
5. Connection log after a BMW module scan. The empty addresses used to fill it with hundreds of identical
   "no_data" lines; it should now be one line with a count.
"""

WHAT_TO_TEST_TR = """Build {build} — iki yeni okuma, ve kendinden vazgeçen oturumun düzelmesi.

Beş değişiklik var, üçü ancak gerçek araçta görünüyor. 2. maddedeki CAN dinleme en az bildiğimiz kısım:
hiçbir araçta çalışmadı ve eski bir araç istiyor.

VARSAYILAN HÂLÂ OKUMA. Pro modu sen Profil'den açana kadar kapalı ve her yazma önce araca hızını soruyor,
göndermeden önce baytları sana gösteriyor. Aşağıdakilerin hiçbiri yazmıyor — CAN dinleme araca hiçbir şey
göndermiyor, yalnızca adaptörü ayarlayıp dinliyor.

Denenecekler, yanlış olma ihtimaline göre sıralı:
1. Modül taraması, model banner'ı. Tarama bitince cevap veren bütün kumanda ünitelerinin yazılımından
   çıkardığı modeli, kaç cevabı karşılaştırdığıyla birlikte yazıyor. Aracının gerçekte ne olduğuyla
   karşılaştır. "Birden fazla modele uyuyor" ve "tanınmadı" da doğru cevaplar — parmak izleri ağırlıklı
   olarak 2016 ve sonrasını kapsıyor — ama kendinden emin bir model yazıp yanılıyorsa söyle.
2. CAN dinleme, yalnızca eski araçlarda (kabaca 2005-2015 Toyota, Honda, Hyundai/Kia, Nissan, Subaru,
   Mazda, Ford, GM, VW PQ). Düğme modül taraması ekranında. Ya birkaç değer çözmeli, ya da merkezi gateway
   yüzünden hiçbir şey duymadığını söylemeli — ikincisi normal, arıza değil. Takılırsa, bitince anket
   (poll) geri başlamazsa, ya da bir değer apaçık saçmaysa (900 km/s tekerlek hızı) söyle. Sinyal adları
   opendbc'den geliyor ve hiçbirini araçta doğrulamadık.
3. Yapabiliyorsan tarama ortasında bir kumanda ünitesini sustur. Hata tam buydu: G20'de motor beyni meşgul
   deyip sustu, uygulama da başka bir araç takıldığına karar verip oturumu bitirdi. Artık cevap veren
   üniteler aynı kaldığı sürece oturum yaşamaya devam etmeli.
4. Kodlama sekmesi. "Daha fazla"nın altında saklanmak yerine Canlı'nın hemen ardında olmalı.
5. BMW modül taramasından sonra bağlantı günlüğü. Boş adresler eskiden yüzlerce aynı "no_data" satırıyla
   dolduruyordu; artık tek satır ve bir sayı olmalı.
"""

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
