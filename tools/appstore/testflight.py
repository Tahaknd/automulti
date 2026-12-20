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

WHAT_TO_TEST = """Build {build} — sessions the phone killed come back, and the report says what the car said.

Build 16 added things you could see on one screen. This one is mostly about what survives after you put
the phone down, which is harder to notice and easier to get wrong. Two real sessions were lost in December
before we found the cause, so the first item below is the one worth your time.

READ IS STILL THE DEFAULT. Pro mode is off until you turn it on in Profile, and every write still asks the
car for its speed first and shows you the bytes before it sends anything. Nothing below writes.

What to try, roughly in order of how likely it is to be wrong:
1. Let a session die badly, on purpose. Connect to the car, start a scan or let live values run, then lock
   the screen and leave it until iOS closes the app, or pull the adapter out, or switch to something heavy
   until the phone drops AutoMulti. Reopen the app. The session should be in the list, with what it had
   managed to read, and its report should say what became of it. Tell us if one is missing, if one appears
   twice, or if one appears that you never started.
2. The report's new "Read from the car" section. Read the clutch card or a brand module, or run a module
   scan, then open that session's report: what you read should be listed there. It should also still be
   there after "Send to AutoMulti", which is how we tell the readings are stored and not just on screen.
3. Module scan, part numbers. Under a part number you may now see which vehicles that exact number has
   been recorded on. Check one against what your car actually is. It will often name cars that are not
   yours — that is correct behaviour, a part number is shared across a platform — but tell us if it names
   something absurd, or if your own car's known part number brings up nothing where you expected it.
4. Sharing, only if you have it on. A long session's traffic should now arrive whole instead of losing its
   middle. You cannot see this from the phone; we check the server side. Just drive a long one and say so.

Known and not a bug: a part number with no entry shows no line at all. The database only covers cars that
openpilot supports, so silence there means nobody wrote that number down, not that your module is unknown.
"""

WHAT_TO_TEST_TR = """Build {build} — telefonun öldürdüğü oturumlar geri geliyor, rapor aracın söylediğini yazıyor.

Build 16 tek ekranda görülebilen şeyler eklemişti. Bu sürüm daha çok telefonu bıraktıktan sonra neyin hayatta
kaldığıyla ilgili; fark etmesi zor, yanlış yapması kolay. Aralık'ta sebebini bulana kadar iki gerçek oturum
kayboldu, o yüzden aşağıdaki ilk madde vaktine en çok değen madde.

VARSAYILAN HÂLÂ OKUMA. Pro modu sen Profil'den açana kadar kapalı ve her yazma önce araca hızını soruyor,
göndermeden önce de baytları sana gösteriyor. Aşağıdakilerin hiçbiri yazmıyor.

Denenecekler, yanlış olma ihtimaline göre sıralı:
1. Bir oturumu bilerek kötü bitir. Araca bağlan, tarama başlat ya da canlı değerleri açık bırak; sonra ekranı
   kilitle ve iOS uygulamayı kapatana kadar bekle, ya da adaptörü çek, ya da telefon AutoMulti'yi düşürene
   kadar ağır bir şeye geç. Uygulamayı yeniden aç. Oturum listede olmalı, okuyabildikleriyle birlikte, ve
   raporu ne olduğunu söylemeli. Eksik bir oturum, iki kere görünen bir oturum ya da hiç başlatmadığın bir
   oturum görürsen söyle.
2. Raporun yeni "Araçtan okunanlar" bölümü. Kavrama kartını ya da bir marka modülünü oku, veya modül taraması
   yap; sonra o oturumun raporunu aç: okuduğun şey orada listelenmeli. "AutoMulti'ye gönder" dedikten sonra da
   orada durmalı — okumaların ekranda değil diskte tutulduğunu böyle anlıyoruz.
3. Modül taraması, parça numaraları. Parça numarasının altında o numaranın tam olarak hangi araçlarda
   kaydedildiğini görebilirsin. Birini kendi aracınla karşılaştır. Çoğu zaman seninki olmayan araçları da
   sayacak — bu doğru davranış, bir parça numarası bütün platformda ortak olabiliyor — ama saçma bir şey
   sayarsa, ya da kendi aracının bildiğin parça numarası beklediğin yerde hiçbir şey getirmezse söyle.
4. Paylaşım, yalnızca açıksa. Uzun bir oturumun trafiği artık ortasını kaybetmeden gelmeli. Bunu telefondan
   göremezsin; sunucu tarafına biz bakıyoruz. Sen uzun bir tane sür ve haber ver.

Bilinen ve hata değil: karşılığı olmayan parça numarasının altında hiçbir satır çıkmaz. Veritabanı yalnızca
openpilot'un desteklediği araçları kapsıyor, yani oradaki sessizlik o numarayı kimsenin yazmadığı anlamına
gelir, modülünün tanınmadığı anlamına değil.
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
