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
        "\u2022 Module names on a BMW: enter the chassis code and the scan titles each address with the "
        "ECU that belongs to it, or lists the candidates where several generations share one.\n"
        "\u2022 Named settings for Volkswagen group cars: the coding values the app knows by name, with "
        "what each bit does, instead of a row of bytes to work out yourself.\n"
        "\u2022 Backups. Take a copy of a module's coding and adaptation values before you touch "
        "anything; taking one only reads, and a backup can be put back later in Pro mode.\n"
        "\u2022 Compare two recordings of the same car side by side.\n"
        "\u2022 Readings keep coming when the phone locks or the link drops for a moment: the recording "
        "survives both instead of ending.\n"
        "\u2022 Faster live data \u2014 several values per request where the car allows it, and each "
        "reading carries the time it was actually taken rather than the time it was asked for.\n"
        "\u2022 Electric and hybrid cars: battery state on the Live tab where the car reports it.\n"
        "\u2022 In Turkish, readings and fault titles now come in Turkish rather than English.\n"
        "\u2022 If you have turned sharing on, connections that failed are sent too, with the error \u2014 "
        "a connection that never worked is the one we most need to see. Sharing is still off until you "
        "turn it on, and the switch still lists everything it sends."
    ),
    "tr": (
        "\u2022 BMW'de mod\u00fcl adlar\u0131: kasa kodunu gir, tarama her adresi ona ait ECU'nun ad\u0131yla "
        "ba\u015fl\u0131kl\u0131yor; ayn\u0131 adresi birden fazla nesil payla\u015f\u0131yorsa hepsini listeliyor.\n"
        "\u2022 Volkswagen grubu ara\u00e7lar i\u00e7in adland\u0131r\u0131lm\u0131\u015f ayarlar: uygulaman\u0131n ad\u0131yla "
        "bildi\u011fi kodlama de\u011ferleri, hangi bitin ne yapt\u0131\u011f\u0131yla birlikte \u2014 kendi \u00e7\u00f6zmen "
        "gereken bir bayt dizisi yerine.\n"
        "\u2022 Yedekler. Bir \u015feye dokunmadan \u00f6nce mod\u00fcl\u00fcn kodlama ve adaptasyon de\u011ferlerinin "
        "kopyas\u0131n\u0131 al; yedek almak yaln\u0131zca okur, yedek sonradan Pro modda geri y\u00fcklenebilir.\n"
        "\u2022 Ayn\u0131 arac\u0131n iki kayd\u0131n\u0131 yan yana kar\u015f\u0131la\u015ft\u0131r.\n"
        "\u2022 Telefon kilitlenince ya da ba\u011flant\u0131 bir an kopunca \u00f6l\u00e7\u00fcm devam ediyor: kay\u0131t "
        "ikisinde de bitmiyor.\n"
        "\u2022 Daha h\u0131zl\u0131 canl\u0131 veri \u2014 ara\u00e7 izin verdi\u011finde tek istekte birka\u00e7 de\u011fer, ve her "
        "\u00f6l\u00e7\u00fcm soruldu\u011fu an\u0131 de\u011fil al\u0131nd\u0131\u011f\u0131 an\u0131 ta\u015f\u0131yor.\n"
        "\u2022 Elektrikli ve hibrit ara\u00e7lar: ara\u00e7 bildiriyorsa batarya durumu Canl\u0131 sekmesinde.\n"
        "\u2022 T\u00fcrk\u00e7ede \u00f6l\u00e7\u00fcm ve ar\u0131za ba\u015fl\u0131klar\u0131 art\u0131k \u0130ngilizce de\u011fil T\u00fcrk\u00e7e geliyor.\n"
        "\u2022 Payla\u015f\u0131m\u0131 a\u00e7t\u0131ysan ba\u015far\u0131s\u0131z ba\u011flant\u0131lar da hatas\u0131yla g\u00f6nderiliyor \u2014 hi\u00e7 "
        "\u00e7al\u0131\u015fmam\u0131\u015f bir ba\u011flant\u0131 en \u00e7ok g\u00f6rmemiz gereken \u015fey. Payla\u015f\u0131m sen a\u00e7ana kadar yine "
        "kapal\u0131 ve anahtar hâlâ ne g\u00f6nderdi\u011fini tek tek yaz\u0131yor."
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
