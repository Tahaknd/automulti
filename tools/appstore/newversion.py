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
        "\u2022 A control unit that will not say what it is still gets read: where it refuses to identify "
        "itself, the module scan asks its own fault memory instead. On some cars that is where a "
        "drivetrain warning sits.\n"
        "\u2022 Fault times from a module are kept as real UTC and shown in your own time zone, so a "
        "fault the car set at 18:25 reads 18:25 wherever you open it.\n"
        "\u2022 A finished recording is written down before it is prepared, so a session that ends "
        "because the phone locked is not lost. Its report now says what became of it, and lets you send "
        "it again.\n"
        "\u2022 Bluetooth: the cheap adapters that advertise neither a name nor a service \u2014 the "
        "ones that show up as \"Unnamed device\" \u2014 are found by a short look at what they offer.\n"
        "\u2022 DQ200 seven-speed dry DSG: a clutch card that reads the gearbox's own clutch "
        "adaptations and keeps them per car, so the next reading shows which way they have moved. It "
        "shows the values and the change, not a verdict \u2014 this gearbox has no wear percentage to "
        "report, and the app does not invent one.\n"
        "\u2022 If you have turned sharing on: text a control unit stored about you \u2014 the name of a "
        "paired phone, an address \u2014 is kept out of what is sent. Sharing is still off until you turn "
        "it on."
    ),
    "tr": (
        "\u2022 Ne oldu\u011funu s\u00f6ylemeyen kumanda \u00fcnitesi de okunuyor: kimli\u011fini vermeyi reddetti\u011finde "
        "mod\u00fcl taramas\u0131 bu kez kendi ar\u0131za belle\u011fini soruyor. Baz\u0131 ara\u00e7larda aktarma organ\u0131 uyar\u0131s\u0131 "
        "orada duruyor.\n"
        "\u2022 Mod\u00fcl\u00fcn verdi\u011fi ar\u0131za saatleri art\u0131k ger\u00e7ek UTC olarak saklan\u0131p senin saat diliminde "
        "g\u00f6steriliyor: arac\u0131n 18:25'te kaydetti\u011fi ar\u0131za nerede a\u00e7arsan a\u00e7 18:25 g\u00f6r\u00fcn\u00fcyor.\n"
        "\u2022 Biten kay\u0131t haz\u0131rlanmadan \u00f6nce diske yaz\u0131l\u0131yor; telefon kilitlendi\u011fi i\u00e7in biten bir oturum "
        "art\u0131k kaybolmuyor. Raporu ne oldu\u011funu s\u00f6yl\u00fcyor ve yeniden g\u00f6ndermene izin veriyor.\n"
        "\u2022 Bluetooth: ne ad ne servis yay\u0131nlayan ucuz adapt\u00f6rler \u2014 listede \"Adland\u0131r\u0131lmam\u0131\u015f "
        "cihaz\" olarak \u00e7\u0131kanlar \u2014 k\u0131sa bir yoklamayla bulunuyor.\n"
        "\u2022 DQ200 yedi ileri kuru DSG: kavrama kart\u0131 \u015fanz\u0131man\u0131n kendi kavrama adaptasyonlar\u0131n\u0131 okuyup "
        "ara\u00e7 ba\u015f\u0131na saklıyor, b\u00f6ylece bir sonraki okuma hangi y\u00f6ne gittiklerini g\u00f6steriyor. De\u011ferleri ve "
        "de\u011fi\u015fimi g\u00f6steriyor, h\u00fck\u00fcm vermiyor \u2014 bu \u015fanz\u0131manda y\u00fczde cinsinden a\u015f\u0131nma diye bir \u015fey yok, "
        "uygulama da uydurmuyor.\n"
        "\u2022 Payla\u015f\u0131m\u0131 a\u00e7t\u0131ysan: kumanda \u00fcnitesinin senin hakk\u0131nda saklad\u0131\u011f\u0131 metin \u2014 e\u015fle\u015ftirilmi\u015f "
        "telefonun ad\u0131, bir adres \u2014 g\u00f6nderilenin d\u0131\u015f\u0131nda tutuluyor. Payla\u015f\u0131m sen a\u00e7ana kadar yine kapal\u0131."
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
