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
        "• The module scan now works on every make, not only Volkswagen group cars: BMW over D-CAN, and "
        "anything that answers on the standard or 29-bit addresses. Each module reports its own part "
        "number, software version and fault memory.\n"
        "• Fault codes now carry their title in your language — 9,532 generic codes from the SAE tables — "
        "and what the module stored at the moment the fault was set.\n"
        "• Ask any module for its full identification, or for a single data identifier you type in.\n"
        "• Cars on K-line and J1850 now connect: the app walks the protocols, and you can also pick one "
        "by hand.\n"
        "• Readiness monitors, Mode 06 test results with their units and limits, and freeze frames are "
        "read per control unit. A module that did not answer is shown as no answer, never as no faults.\n"
        "• A manufacturer-modules screen with read-only values for 27 makes, each one marked when it "
        "comes from community data and has not been confirmed on a car.\n"
        "• New: Pro mode, off until you turn it on in Profile. It lets you clear one module's fault "
        "memory or write a coding value — one action at a time, with the car standing still, after a "
        "confirmation showing the bytes that change, and with the old value kept so you can undo it.\n"
        "• A Data sources screen names where every table came from and under what licence."
    ),
    "tr": (
        "• Modül taraması artık yalnızca Volkswagen grubu araçlarda değil, her markada çalışıyor: D-CAN "
        "üzerinden BMW ve standart ya da 29-bit adreslerde cevap veren her araç. Her modül kendi parça "
        "numarasını, yazılım sürümünü ve arıza hafızasını bildiriyor.\n"
        "• Arıza kodları artık kendi dilinde başlığıyla geliyor — SAE tablolarından 9.532 genel kod — "
        "ve arızanın oluştuğu andan modülün sakladığı veriyle birlikte.\n"
        "• Her modüle tam kimliğini ya da yazdığın tek bir veri tanımlayıcısını sorabilirsin.\n"
        "• K-line ve J1850 araçlar artık bağlanıyor: uygulama protokolleri sırayla deniyor, istersen "
        "elle de seçebiliyorsun.\n"
        "• Hazırlık testleri, birimi ve limitiyle Mode 06 sonuçları ve donmuş kare artık kontrol ünitesi "
        "başına okunuyor. Cevap vermeyen modül \"cevap yok\" diye gösteriliyor, \"arıza yok\" diye değil.\n"
        "• 27 marka için salt-okunur değerlerin bulunduğu bir üretici modülleri ekranı; topluluk "
        "verisinden gelen ve araçta doğrulanmamış olan her satır bunu kendi üstünde yazıyor.\n"
        "• Yeni: Pro mod, Profil'den sen açana kadar kapalı. Bir modülün arıza hafızasını silmeni ya da "
        "kodlama değeri yazmanı sağlıyor — tek tek, araç dururken, değişecek baytları gösteren bir "
        "onaydan sonra ve eski değer saklanarak, geri alabilesin diye.\n"
        "• Veri kaynakları ekranı, her tablonun nereden ve hangi lisansla geldiğini adıyla yazıyor."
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
