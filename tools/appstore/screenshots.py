# Uploads a localisation's screenshot set. Apple's upload is a four-step dance: reserve the
# screenshot, PUT the bytes to the operations it hands back, then confirm with the file's checksum.
import hashlib, json, os, sys, urllib.request, urllib.error
from asc import call, app_id, TOKEN

# Which set to upload. The default is the iPhone set; "ipad" uploads the 12.9-inch iPad set, which
# App Store Connect requires of a universal app and refuses to let you submit without.
#   uv run --with "pyjwt[crypto]" python screenshots.py          # iPhone
#   uv run --with "pyjwt[crypto]" python screenshots.py ipad
WHICH = sys.argv[1] if len(sys.argv) > 1 else "iphone"
ROOT = "/Users/knd/Projects/automulti/docs/store/screenshots"
# The `captioned` directories, not `dark`: the raw device screenshots say nothing to someone
# scrolling search results. `tools/store/captions.py` builds them from `dark` and numbers them in
# the order the store should show them.
DISPLAYS = {
    # 6.9" / 6.7"; 1320x2868 belongs here.
    "iphone": ("APP_IPHONE_67", {"en-US": f"{ROOT}/en/captioned", "tr": f"{ROOT}/tr/captioned"}),
    # 12.9"/13"; 2048x2732 belongs here.
    "ipad": ("APP_IPAD_PRO_3GEN_129",
             {"en-US": f"{ROOT}/ipad/en/captioned", "tr": f"{ROOT}/ipad/tr/captioned"}),
}
DISPLAY, SETS = DISPLAYS[WHICH]

aid = app_id()
# The newest version record, which is the one being prepared — not whatever is live.
vid = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]["id"]
locs = {l["attributes"]["locale"]: l["id"]
        for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]}

def upload(op, blob):
    req = urllib.request.Request(op["url"], method=op["method"],
                                 data=blob[op["offset"]:op["offset"] + op["length"]])
    for h in op["requestHeaders"]:
        req.add_header(h["name"], h["value"])
    urllib.request.urlopen(req).read()

for locale, folder in SETS.items():
    loc_id = locs[locale]
    existing = call("GET", f"/v1/appStoreVersionLocalizations/{loc_id}/appScreenshotSets")["data"]
    set_id = next((s["id"] for s in existing
                   if s["attributes"]["screenshotDisplayType"] == DISPLAY), None)
    if set_id:
        for s in call("GET", f"/v1/appScreenshotSets/{set_id}/appScreenshots")["data"]:
            call("DELETE", f"/v1/appScreenshots/{s['id']}")
        print(f"[{locale}] reusing set {set_id}, cleared old shots")
    else:
        set_id = call("POST", "/v1/appScreenshotSets", {"data": {
            "type": "appScreenshotSets", "attributes": {"screenshotDisplayType": DISPLAY},
            "relationships": {"appStoreVersionLocalization": {"data": {
                "type": "appStoreVersionLocalizations", "id": loc_id}}}}})["data"]["id"]
        print(f"[{locale}] created set {set_id}")

    for name in sorted(os.listdir(folder)):
        if not name.endswith(".png"):
            continue
        path = os.path.join(folder, name)
        blob = open(path, "rb").read()
        shot = call("POST", "/v1/appScreenshots", {"data": {
            "type": "appScreenshots",
            "attributes": {"fileSize": len(blob), "fileName": name},
            "relationships": {"appScreenshotSet": {"data": {
                "type": "appScreenshotSets", "id": set_id}}}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            upload(op, blob)
        call("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {
            "type": "appScreenshots", "id": shot["id"],
            "attributes": {"uploaded": True,
                           "sourceFileChecksum": hashlib.md5(blob).hexdigest()}}})
        print(f"    {name}  {len(blob)//1024} KB")
print("done")
