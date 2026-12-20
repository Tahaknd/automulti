# Opens the next version record and carries the listing text over from the version before it.
#
# App Store Connect's own website copies the description, keywords and URLs forward when you start a new
# version; the API does not, so a version created here would otherwise go up with empty text in both
# languages. This reads the newest existing version, creates the one named on the command line, and writes
# each localisation back with WHATS_NEW in place of the old release note.
#
#   uv run --with "pyjwt[crypto]" python newversion.py 1.1
import sys
from asc import call, app_id

VERSION = sys.argv[1]

# What changed in this release, in the words the store shows. One line per fix, in the order a user
# would notice them.
WHATS_NEW = {
    "en-US": (
        '• A session the phone ended by itself is no longer lost. When iOS closes the app — the screen locked, the connection dropped, the phone ran out of memory — the session is written down at each checkpoint along the way, and picked up again the next time you open the app. Two sessions that had gone missing were what sent us looking.\n• The session report has a new section, "Read from the car": the clutch card, each brand-module reading and the module scan now hang off the session they were read in, instead of only existing on the screen you read them on.\n• Module scan: under a part number the car gave, the app now says which vehicles that exact number has been recorded on, from the open opendbc database. It says recorded, not identified — one part number is shared across a whole platform, and a number nobody wrote down says nothing at all.\n• If you have turned sharing on: all of the traffic between the phone and the car now goes, in parts, instead of being cut to fit one request. A long drive no longer loses its middle. Sharing is still off until you turn it on, and what it sends is listed in full before you do.'
    ),
    "tr": (
        '• Telefonun kendiliğinden bitirdiği oturum artık kaybolmuyor. iOS uygulamayı kapattığında — ekran kilitlendi, bağlantı koptu, telefonun belleği doldu — oturum yol boyunca her kontrol noktasında diske yazılıyor ve uygulamayı bir sonraki açışında kaldığı yerden alınıyor. Kaybolan iki oturum yüzünden bakmaya başlamıştık.\n• Oturum raporunda yeni bir bölüm var, "Araçtan okunanlar": kavrama kartı, her marka modülü okuması ve modül taraması artık okundukları oturuma bağlanıyor; sadece okudukları ekranda kalmıyor.\n• Modül taraması: aracın verdiği parça numarasının altında, o numaranın tam olarak hangi araçlarda kaydedildiği yazıyor — açık kaynak opendbc veritabanından. Kaydedildi diyor, tespit edildi demiyor: bir parça numarası bütün bir platformda ortak olabiliyor, kimsenin yazmadığı bir numara ise hiçbir şey söylemiyor.\n• Paylaşımı açtıysan: telefonla araç arasındaki trafiğin tamamı artık tek bir isteğe sığsın diye kırpılmak yerine parçalar hâlinde gidiyor. Uzun bir sürüş artık ortasını kaybetmiyor. Paylaşım sen açana kadar yine kapalı ve açmadan önce ne gönderdiği tek tek yazıyor.'
    ),
}

# Fields that belong to the listing rather than to one release: these are carried over unchanged.
CARRIED = ["description", "keywords", "marketingUrl", "promotionalText", "supportUrl"]

aid = app_id()
prev = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]
print(f"carrying text over from {prev['attributes']['versionString']}")
old = {l["attributes"]["locale"]: l["attributes"]
       for l in call("GET", f"/v1/appStoreVersions/{prev['id']}/appStoreVersionLocalizations")["data"]}

vid = call("POST", "/v1/appStoreVersions", {"data": {
    "type": "appStoreVersions",
    "attributes": {"platform": "IOS", "versionString": VERSION, "releaseType": "AFTER_APPROVAL"},
    "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]["id"]
print(f"created {VERSION}: {vid}")

# Creating the version gives it one localisation, for the app's primary language; the rest are ours to add.
have = {l["attributes"]["locale"]: l["id"]
        for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]}

for locale, text in old.items():
    attrs = {k: text[k] for k in CARRIED}
    attrs["whatsNew"] = WHATS_NEW[locale]
    if locale in have:
        call("PATCH", f"/v1/appStoreVersionLocalizations/{have[locale]}", {"data": {
            "type": "appStoreVersionLocalizations", "id": have[locale], "attributes": attrs}})
        print(f"  {locale}: filled in")
    else:
        attrs["locale"] = locale
        call("POST", "/v1/appStoreVersionLocalizations", {"data": {
            "type": "appStoreVersionLocalizations", "attributes": attrs,
            "relationships": {"appStoreVersion": {"data": {
                "type": "appStoreVersions", "id": vid}}}}})
        print(f"  {locale}: added")
print("done")
