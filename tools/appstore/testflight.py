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

WHAT_TO_TEST = """Build {build} — every mobile branch at once. This one needs a car.

Builds 13 and 14 were small. This is not: module naming on BMW, named coding settings, backups,
session compare, a recording that survives the lock screen, and faster live polling. If you have
an adapter and a car, this is the build to take out.

READ IS STILL THE DEFAULT. Pro mode is off until you turn it on in Profile, and every write still
asks the car for its speed first and shows you the bytes before it sends anything.

What to try, roughly in order of how likely it is to be wrong:
1. Module scan on a BMW. Enter the chassis code (G20, F30, …) when it asks. Each address should be
   titled with its ECU name, or with the candidates where generations share an address. Tell us any
   name that is wrong for your car — this table has not been checked against many cars.
2. Named settings (Features), Volkswagen group only. Read one. Do not write unless you are willing
   to put it back.
3. Backups: take one before anything else. Taking a backup only reads. Restoring needs Pro mode.
4. Lock the phone mid-session, or walk out of range for a few seconds. The recording should carry
   on, or pick up again, rather than end.
5. Live tab: readings should arrive faster than in 13. Each one carries the time it was taken.
   Electric or hybrid: battery state should appear where the car reports it.
6. In Turkish, readings and fault titles should now be Turkish. A stray English one is a bug.
7. Compare two recordings of the same car (Reports).

If you share sessions, failed connections now go too, with the error. That is deliberate: a
connection that never worked is the one we most need to see.

Still true from 13: Pro mode has had no real-car testing beyond the owner's own two cars."""

WHAT_TO_TEST_TR = """Build {build} — bütün mobil dallar bir arada. Bu build araba istiyor.

13 ve 14 küçüktü, bu değil: BMW'de modül adları, adlandırılmış kodlama ayarları, yedekler, oturum
karşılaştırma, kilit ekranında sürem kaydı ve daha hızlı canlı veri. Adaptörün ve araban varsa
yola çıkılacak build bu.

VARSAYILAN HÂLÂ OKUMA. Pro mod sen Profil'den açana kadar kapalı; her yazma yine önce araca hızını
soruyor ve göndermeden önce değişecek baytları gösteriyor.

Denenecekler, yanlış olma ihtimaline göre sıralı:
1. BMW'de modül taraması. Sorduğunda kasa kodunu gir (G20, F30, …). Her adres kendi ECU adıyla
   başlıklanmalı, nesiller adresi paylaşıyorsa adaylarla. Aracın için yanlış olan her adı bize
   söyle — bu tablo çok sayıda araçta denenmedi.
2. Adlandırılmış ayarlar (Özellikler), yalnızca Volkswagen grubu. Birini oku. Geri koymaya razı
   değilsen yazma.
3. Yedekler: her şeyden önce bir tane al. Yedek almak yalnızca okur. Geri yükleme Pro mod ister.
4. Oturum ortasında telefonu kilitle ya da birkaç saniye menzilden çık. Kayıt bitmemeli; devam
   etmeli ya da yeniden bağlanmalı.
5. Canlı sekmesi: ölçümler 13'tekinden hızlı gelmeli ve her biri alındığı anı taşımalı.
   Elektrikli ya da hibritsen araç bildiriyorsa batarya durumu görünmeli.
6. Türkçede ölçüm ve arıza başlıkları artık Türkçe olmalı. Arada kalan bir İngilizce hata demektir.
7. Aynı aracın iki kaydını karşılaştır (Raporlar).

Paylaşımı açtıysan başarısız bağlantılar da hatasıyla gidiyor. Bu bilerek: hiç çalışmamış bir
bağlantı en çok görmemiz gereken şey.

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
