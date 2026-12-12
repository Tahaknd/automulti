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
    "en-US": "\u2022 A new app icon.",
    "tr": "\u2022 Yeni uygulama simgesi.",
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
