# Walks everything App Store Connect requires before a version can be submitted and says, for each,
# whether it is there. Reads only.
from asc import call, app_id

ok, missing = [], []
def check(label, condition, detail=""):
    (ok if condition else missing).append(f"{label}{(' — ' + detail) if detail else ''}")

aid = app_id()
app = call("GET", f"/v1/apps/{aid}")["data"]["attributes"]
check("Content rights declared", app.get("contentRightsDeclaration") is not None,
      app.get("contentRightsDeclaration"))
# Only that a price schedule exists, which it does for every app, free or paid. Whether it is free
# is not readable here: manualPrices 404s on this key, so an empty answer and no permission look the
# same. Saying "pricing ok" off this call would be claiming something unchecked.
sched = call("GET", f"/v1/apps/{aid}/appPriceSchedule")["data"]
base = call("GET", f"/v1/appPriceSchedules/{sched['id']}/relationships/baseTerritory")["data"]
check("Price schedule exists", bool(sched), f"base territory {base['id']}; free or paid not readable here")

info = call("GET", f"/v1/apps/{aid}/appInfos")["data"][0]["id"]
prim = call("GET", f"/v1/appInfos/{info}/primaryCategory")["data"]
check("Primary category", bool(prim), prim and prim["id"])
ar = call("GET", f"/v1/appInfos/{info}/ageRatingDeclaration")["data"]["attributes"]
check("Age rating answered", sum(1 for v in ar.values() if v is not None) > 20)

for l in call("GET", f"/v1/appInfos/{info}/appInfoLocalizations")["data"]:
    a, loc = l["attributes"], l["attributes"]["locale"]
    check(f"[{loc}] subtitle", bool(a.get("subtitle")))
    check(f"[{loc}] privacy policy URL", bool(a.get("privacyPolicyUrl")))

ver = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]
vid = ver["id"]
b = call("GET", f"/v1/appStoreVersions/{vid}/build")["data"]
bv = b and call("GET", f"/v1/builds/{b['id']}")["data"]["attributes"]
check("Build attached", bool(b), bv and f"{ver['attributes']['versionString']} ({bv['version']}), {bv['processingState']}")

for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]:
    a, loc = l["attributes"], l["attributes"]["locale"]
    check(f"[{loc}] description", bool(a.get("description")))
    check(f"[{loc}] keywords", bool(a.get("keywords")))
    check(f"[{loc}] support URL", bool(a.get("supportUrl")))
    sets = call("GET", f"/v1/appStoreVersionLocalizations/{l['id']}/appScreenshotSets")["data"]
    n = sum(len(call("GET", f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"]) for s in sets)
    check(f"[{loc}] screenshots", n > 0, f"{n} at 6.9\"")

rd = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")["data"]
a = rd["attributes"] if rd else {}
check("Review contact", bool(a.get("contactEmail") and a.get("contactPhone")))
check("Review notes", bool(a.get("notes")), f"{len(a.get('notes') or '')} chars")

print(f"READY ({len(ok)}):")
for x in ok: print("  ok  ", x)
if missing:
    print(f"\nMISSING ({len(missing)}):")
    for x in missing: print("  --  ", x)
print("\nNot visible to this API, check in the browser:")
print("  - App Privacy (answer Data Not Collected)")
print("  - Pricing and Availability (confirm the price is the one you want)")
print("version state:", ver["attributes"]["appStoreState"])
