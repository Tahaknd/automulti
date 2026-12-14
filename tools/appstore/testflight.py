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

WHAT_TO_TEST = """Build {build} — the module scan goes deeper, and nothing is lost when the phone locks.

Build 15 was the big one. This is narrower, but two of its parts only show themselves on a real car,
so if you have an adapter and somewhere to park, these are worth the trip.

READ IS STILL THE DEFAULT. Pro mode is off until you turn it on in Profile, and every write still
asks the car for its speed first and shows you the bytes before it sends anything. The clutch card
below is a read, like the rest of the scan.

What to try, roughly in order of how likely it is to be wrong:
1. Module scan, VW group. An address that refuses to identify itself is now asked for its fault
   memory instead, so the scan may list a module it used to skip — on some cars the engine. Tell us
   if a module appears that plainly is not there, or if the scan now takes noticeably longer.
2. DQ200 only (seven-speed dry DSG — Golf, Polo, A3 and the like, not the wet seven-speed and not
   the DQ250 six-speed). A clutch card reads the gearbox's own adaptations. Read it twice, a few
   days and some driving apart: the second reading should show which way each value moved. It will
   not tell you how much clutch is left, and it is not supposed to.
3. Fault times from a module. If your car has a stored fault with a time, it should read in your own
   clock — the time you would have seen on the dashboard, not three hours off.
4. Lock the phone, or let the desktop app take the adapter, in the middle of a long session. The
   session should still be there afterwards. Open its report: it now says whether it was sent, and
   offers to send it again.
5. A cheap adapter that shows up as "Unnamed device" in the Bluetooth list should now be found on
   its own. If you have a clone that the app used to miss, this is the build to try it on.

If you share sessions: text a control unit stored about you — a paired phone's name, an address —
is now kept out of what is sent. Nothing you have to do; it is mentioned because it changes what
leaves the phone.

Still true from 13: Pro mode has had no real-car testing beyond the owner's own two cars."""

WHAT_TO_TEST_TR = """Build {build} — modül taraması derinleşti, telefon kilitlenince hiçbir şey kaybolmuyor.

Büyük olan 15'ti. Bu daha dar, ama iki parçası ancak gerçek araçta kendini gösteriyor; adaptörün ve
park edecek yerin varsa bunlar yola çıkmaya değer.

VARSAYILAN HÂLÂ OKUMA. Pro mod sen Profil'den açana kadar kapalı; her yazma yine önce araca hızını
soruyor ve göndermeden önce değişecek baytları gösteriyor. Aşağıdaki kavrama kartı da taramanın
geri kalanı gibi bir okuma.

Denenecekler, yanlış olma ihtimaline göre sıralı:
1. Modül taraması, VW grubu. Kimliğini vermeyi reddeden adrese artık arıza belleği soruluyor, yani
   tarama eskiden atladığı bir modülü listeleyebilir — bazı araçlarda motoru. Orada olmadığı belli
   bir modül çıkarsa ya da tarama gözle görülür biçimde uzadıysa söyle.
2. Yalnızca DQ200 (yedi ileri kuru DSG — Golf, Polo, A3 ve benzeri; ıslak yedi ileri değil, DQ250
   altı ileri hiç değil). Kavrama kartı şanzımanın kendi adaptasyonlarını okuyor. Arada birkaç gün
   ve biraz yol olacak şekilde iki kez oku: ikinci okuma her değerin hangi yöne gittiğini
   göstermeli. Kaç kilometre kavraman kaldığını söylemez, söylemesi de gerekmiyor.
3. Modülün verdiği arıza saatleri. Aracında saatli kayıtlı bir arıza varsa kendi saatinle okunmalı —
   gösterge panelinde göreceğin saat, üç saat kaymış hâli değil.
4. Uzun bir oturumun ortasında telefonu kilitle ya da adaptörü masaüstü uygulamaya kaptır. Oturum
   sonrasında yerinde durmalı. Raporunu aç: artık gönderilip gönderilmediğini söylüyor ve yeniden
   göndermeyi öneriyor.
5. Bluetooth listesinde "Adlandırılmamış cihaz" olarak çıkan ucuz adaptör artık kendiliğinden
   bulunmalı. Uygulamanın eskiden göremediği bir klonun varsa deneyeceğin build bu.

Paylaşımı açtıysan: kumanda ünitesinin senin hakkında sakladığı metin — eşleştirilmiş telefonun adı,
bir adres — artık gönderilenin dışında tutuluyor. Yapman gereken bir şey yok; telefondan çıkanı
değiştirdiği için yazıyorum.

13'ten beri değişmeyen: Pro mod, sahibinin kendi iki aracı dışında gerçek araçta denenmedi."""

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
