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
# A price schedule object exists for every app, free or paid; what App Store Connect actually wants
# is a chosen tier, and the difference between the two is what let "Unable to Add for Review"
# through once. Read the manual prices, not the schedule.
sched = call("GET", f"/v1/apps/{aid}/appPriceSchedule")["data"]
base = call("GET", f"/v1/appPriceSchedules/{sched['id']}/relationships/baseTerritory")["data"]
try:
    prices = call("GET", f"/v1/appPriceSchedules/{sched['id']}/manualPrices"
                         "?include=appPricePoint&limit=10")
    points = {i["id"]: i["attributes"].get("customerPrice")
              for i in prices.get("included", []) if i["type"] == "appPricePoints"}
    tiers = [points.get((m["relationships"]["appPricePoint"]["data"] or {}).get("id"))
             for m in prices["data"]]
    check("Price tier chosen", bool(tiers),
          f"{', '.join(str(t) for t in tiers)} in {base['id']}" if tiers else "no tier")
except Exception:
    missing.append("Price tier — could not be read; check Pricing and Availability in the browser")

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
check("Copyright", bool(ver["attributes"].get("copyright")), ver["attributes"].get("copyright"))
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
print("\nOne thing this cannot see: App Privacy. The questionnaire has no endpoint, so answer")
print("Data Not Collected in the browser. Everything else above was read from the API.")
print("version state:", ver["attributes"]["appStoreState"])
