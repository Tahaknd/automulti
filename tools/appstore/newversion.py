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
        '• The Live screen now has gauges: engine speed, road speed, coolant and oil temperature, intake air, boost, throttle, engine load and module voltage, each with its normal band and the marks where the app calls a reading high or low. Those bands are general guidance, not your engine\'s limits, and the detail screen says so. Nothing extra is asked of the car; these are readings it already sends.\n• A new tab, "AI Mechanic": type a question about the car and the answer comes back from an AI model. The question goes to AutoMulti\'s server and on to an AI provider. Sending the vehicle context — make, model, year, the fault codes read and recent readings — is a switch you can turn off, the VIN is never sent, and the server keeps only a daily count. Answers are guidance, not a workshop diagnosis, and the screen says so before you ask.\n• Fault codes in that tab are now rated Critical, Warning or Info by the system they belong to. A code no rule covers stays unrated rather than guessed — the manufacturer ranges, for one.'
    ),
    "tr": (
        '• Canlı ekranda artık göstergeler var: motor devri, hız, soğutma suyu ve yağ sıcaklığı, emme havası, basınç, gaz kelebeği, motor yükü ve modül gerilimi. Her birinin normal bandı ve uygulamanın "yüksek" ya da "düşük" dediği işaretler yazıyor. Bu bantlar genel bilgidir, senin motorunun sınırları değil; detay ekranı bunu söylüyor. Araçtan fazladan bir şey istenmiyor, bunlar zaten gönderdiği değerler.\n• Yeni bir sekme, "AI Mekanik": araçla ilgili sorunu yazıyorsun, cevap bir yapay zekâ modelinden geliyor. Soru AutoMulti sunucusuna, oradan da bir AI sağlayıcısına gidiyor. Araç bağlamını göndermek — marka, model, yıl, okunan arıza kodları ve son değerler — kapatılabilir bir anahtar; VIN hiç gönderilmiyor, sunucu yalnızca günlük bir sayaç tutuyor. Cevaplar yol göstericidir, atölye teşhisi değildir, ve ekran bunu sen sormadan önce söylüyor.\n• O sekmedeki arıza kodları artık ait oldukları sisteme göre Kritik, Uyarı ya da Bilgi diye derecelendiriliyor. Hiçbir kuralın kapsamadığı kod — örneğin üretici aralıkları — tahmin edilmek yerine derecesiz kalıyor.'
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
