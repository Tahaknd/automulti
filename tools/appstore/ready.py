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

# Which stores it actually sells in. Before any territory is chosen this endpoint 404s, and that
# 404 is the whole signal: the version can sit at READY_FOR_SALE with every other field green and
# still have no store page anywhere, which is exactly what happened on 2 December 2026.
try:
    terr, url = {}, f"/v2/appAvailabilities/{aid}/territoryAvailabilities?include=territory&limit=200"
    while url:
        r = call("GET", url)
        for t in r["data"]:
            code = (t["relationships"].get("territory", {}).get("data") or {}).get("id")
            if code:
                terr[code] = t["attributes"].get("available")
        url = r.get("links", {}).get("next")
    live = [c for c, v in terr.items() if v]
    check("Territories", bool(live), f"{len(live)} of {len(terr)}"
          + ("" if "TUR" in live else "; Turkey NOT among them"))
except Exception:
    missing.append("Territories — no availability record, so the app sells nowhere")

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
    # A universal app needs an iPad set as well as an iPhone one, and App Store Connect refuses the
    # submission without it, so count each display type rather than the shots in total.
    by_type = {s["attributes"]["screenshotDisplayType"]:
               len(call("GET", f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"])
               for s in sets}
    for want, label in (("APP_IPHONE_67", "iPhone 6.9\""), ("APP_IPAD_PRO_3GEN_129", "iPad 12.9\"")):
        check(f"[{loc}] screenshots, {label}", by_type.get(want, 0) > 0, f"{by_type.get(want, 0)}")

rd = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")["data"]
a = rd["attributes"] if rd else {}
check("Review contact", bool(a.get("contactEmail") and a.get("contactPhone")))
check("Review notes", bool(a.get("notes")), f"{len(a.get('notes') or '')} chars")

print(f"READY ({len(ok)}):")
for x in ok: print("  ok  ", x)
if missing:
    print(f"\nMISSING ({len(missing)}):")
    for x in missing: print("  --  ", x)
print("\nOne thing this cannot see: App Privacy. The questionnaire has no endpoint, so it has to be")
print("answered in the browser. From 1.2 the answer is no longer Data Not Collected: opt-in session")
print("sharing collects, and Apple counts opt-in collection as collection. See docs/app-store.md,")
print("App Privacy, for the exact categories. Everything else above was read from the API.")
print("version state:", ver["attributes"]["appStoreState"])
