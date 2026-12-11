# -*- coding: utf-8 -*-
import re
import urllib.error

from asc import call, app_id
from texts import COPYRIGHT, NAME, SUBTITLE, DESC_EN, DESC_TR, KEYWORDS, PROMO

PRIVACY = "https://tahaknd.github.io/automulti/site/privacy.html"
SUPPORT = "https://tahaknd.github.io/automulti/site/index.html"

DESC = {"en-US": DESC_EN, "tr": DESC_TR}
aid = app_id()
# An app that is already on the store has two appInfos: the live one, which is frozen, and an editable
# one for the version being prepared. Taking [0] worked while the app had never shipped and there was only
# the editable one; now it picks the frozen record and every PATCH comes back 409. Choose by state.
infos = call("GET", f"/v1/apps/{aid}/appInfos")["data"]
editable = [i for i in infos if i["attributes"].get("state") != "READY_FOR_DISTRIBUTION"]
assert editable, "no editable appInfo: is a version open for submission?"
info = editable[0]["id"]
ver = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]
vid = ver["id"]
print("app", aid, "info", info, "version", vid, ver["attributes"]["versionString"])

# Content rights. From 1.3 the app shows data it did not write: generic fault-code titles (OBDex, CC0-1.0),
# manufacturer parameter definitions (OBDb, CC-BY-SA-4.0) and failure-type / NRC wording (Bitwerk VAGKit and
# udsoncan, MIT). Every one is open-licensed and named in the app's own Data sources screen and in
# Resources/THIRD_PARTY_NOTICES.txt, so the rights are held; the declaration has to say so.
call("PATCH", f"/v1/apps/{aid}", {"data": {"type": "apps", "id": aid,
     "attributes": {"contentRightsDeclaration": "USES_THIRD_PARTY_CONTENT"}}})
print("content rights set")

# Copyright lives on the version, not the app.
call("PATCH", f"/v1/appStoreVersions/{vid}", {"data": {
    "type": "appStoreVersions", "id": vid, "attributes": {"copyright": COPYRIGHT}}})
print("copyright set:", COPYRIGHT)

# Categories.
call("PATCH", f"/v1/appInfos/{info}", {"data": {"type": "appInfos", "id": info, "relationships": {
    "primaryCategory": {"data": {"type": "appCategories", "id": "UTILITIES"}},
    "secondaryCategory": {"data": {"type": "appCategories", "id": "REFERENCE"}}}}})
print("categories set")

# App-level localisations: name and subtitle. The URLs follow at the end.
have = {l["attributes"]["locale"]: l["id"]
        for l in call("GET", f"/v1/appInfos/{info}/appInfoLocalizations")["data"]}
for loc, sub in SUBTITLE.items():
    attrs = {"name": NAME[loc], "subtitle": sub}
    assert len(NAME[loc]) <= 30, (loc, len(NAME[loc]))
    if loc in have:
        call("PATCH", f"/v1/appInfoLocalizations/{have[loc]}",
             {"data": {"type": "appInfoLocalizations", "id": have[loc], "attributes": attrs}})
        print(f"  appInfo [{loc}] updated")
    else:
        attrs["locale"] = loc
        call("POST", "/v1/appInfoLocalizations", {"data": {
            "type": "appInfoLocalizations", "attributes": attrs,
            "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info}}}}})
        print(f"  appInfo [{loc}] created")

# Version localisations: description, keywords, promotional text.
have = {l["attributes"]["locale"]: l["id"]
        for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]}
for loc in ("en-US", "tr"):
    attrs = {"description": DESC[loc], "keywords": KEYWORDS[loc], "promotionalText": PROMO[loc]}
    assert len(KEYWORDS[loc]) <= 100, (loc, len(KEYWORDS[loc]))
    assert len(PROMO[loc]) <= 170, (loc, len(PROMO[loc]))
    assert len(SUBTITLE[loc]) <= 30, (loc, len(SUBTITLE[loc]))
    if loc in have:
        call("PATCH", f"/v1/appStoreVersionLocalizations/{have[loc]}", {"data": {
            "type": "appStoreVersionLocalizations", "id": have[loc], "attributes": attrs}})
        print(f"  version [{loc}] updated")
    else:
        attrs["locale"] = loc
        r = call("POST", "/v1/appStoreVersionLocalizations", {"data": {
            "type": "appStoreVersionLocalizations", "attributes": attrs,
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
        print(f"  version [{loc}] created {r['data']['id']}")

# Age rating: nothing in any category, which is 4+. The questionnaire mixes booleans and enums and
# the API corrects one attribute per reply, so flip whatever it names and send it again rather than
# guessing the whole shape up front — Apple has changed this shape before and will again.
NONE_STR = ["alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated",
            "horrorOrFearThemes", "matureOrSuggestiveThemes", "medicalOrTreatmentInformation",
            "profanityOrCrudeHumor", "sexualContentGraphicAndNudity", "sexualContentOrNudity",
            "violenceCartoonOrFantasy", "violenceRealistic",
            "violenceRealisticProlongedGraphicOrSadistic", "gunsOrOtherWeapons"]
FALSE_BOOL = ["gambling", "lootBox", "unrestrictedWebAccess", "advertising", "ageAssurance",
              "datingAndRelationships", "messagingAndChat", "parentalControls", "sharedLocation",
              "socialMedia", "socialMediaAgeRestricted", "userGeneratedContent",
              "healthOrWellnessTopics"]
age = {k: "NONE" for k in NONE_STR} | {k: False for k in FALSE_BOOL}
for _ in range(25):
    try:
        call("PATCH", f"/v1/ageRatingDeclarations/{info}",
             {"data": {"type": "ageRatingDeclarations", "id": info, "attributes": age}})
        break
    except urllib.error.HTTPError as e:
        m = re.search(r"attribute '(\w+)'\. Expected a (\w+)", getattr(e, "body", ""))
        if not m:
            raise
        age[m.group(1)] = False if m.group(2) == "BOOLEAN" else "NONE"
else:
    raise SystemExit("age rating: the API kept rejecting attribute types")
print("age rating set (4+)")

for l in call("GET", f"/v1/appInfos/{info}/appInfoLocalizations")["data"]:
    call("PATCH", f"/v1/appInfoLocalizations/{l['id']}", {"data": {
        "type": "appInfoLocalizations", "id": l["id"],
        "attributes": {"privacyPolicyUrl": PRIVACY}}})
    print(f"  privacy policy url set for {l['attributes']['locale']}")

for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]:
    call("PATCH", f"/v1/appStoreVersionLocalizations/{l['id']}", {"data": {
        "type": "appStoreVersionLocalizations", "id": l["id"],
        "attributes": {"supportUrl": SUPPORT}}})
    print(f"  support url set for {l['attributes']['locale']}")
