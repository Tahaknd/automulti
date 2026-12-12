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

WHAT_TO_TEST = """Build {build} — the same app as 13, with a new icon and one question.

Nothing in the diagnostic path changed between 13 and 14. If you already tested 13, there is
nothing new on the car to try.

What is different:
1. The app icon. It is now an A with an orange crossbar instead of the connector drawing. Check
   that it looks right on your home screen, light and dark wallpaper, and in Spotlight.
2. The app may ask you to rate it, once. It only asks after a session that ran at least a minute,
   wrote at least 120 readings and did not end in an error — and only on the third such session.
   It never asks after a connection that failed. If it asks you at a moment that feels wrong,
   that is the bug we want to hear about.

Everything else from build 13 still stands, Pro mode included: read is the default, Pro mode is
off until you turn it on in Profile, every write asks the car for its speed first, and that path
still has had no real-car testing."""

WHAT_TO_TEST_TR = """Build {build} — 13 ile aynı uygulama, yeni simge ve tek bir soru.

13 ile 14 arasında teşhis tarafında hiçbir şey değişmedi. 13'ü zaten denediysen araçta yeni
denenecek bir şey yok.

Farklı olan:
1. Uygulama simgesi. Konnektör çizimi yerine artık turuncu çizgili bir A. Ana ekranında, açık ve
   koyu duvar kâğıdında ve Spotlight'ta doğru göründüğüne bak.
2. Uygulama bir kez puan isteyebilir. Yalnızca en az bir dakika süren, en az 120 okuma yazan ve
   hatayla bitmeyen bir oturumdan sonra, üstelik bu şartı sağlayan üçüncü oturumda soruyor.
   Başarısız bir bağlantının ardından asla sormuyor. Sana yanlış bir anda sorarsa, duymak
   istediğimiz hata tam olarak odur.

Build 13'ten gelen her şey geçerli, Pro mod dahil: varsayılan okuma, Pro mod sen Profil'den
açana kadar kapalı, her yazma önce araca hızını soruyor ve o yol gerçek araçta hâlâ denenmedi."""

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
