# Attaches the build to the newest version and sends that version to review.
#
# Submitting is two steps at the API, and the names do not say so: a reviewSubmission is the envelope,
# and the version only goes to review once it is added to that envelope as an item and the envelope is
# marked submitted. A version sitting with every field filled in and no submission is exactly what
# "Unable to Add for Review" looks like from the outside.
#
#   uv run --with "pyjwt[crypto]" python submit.py 9
import sys
from asc import call, app_id

BUILD = sys.argv[1] if len(sys.argv) > 1 else None

aid = app_id()
ver = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]
vid, vname = ver["id"], ver["attributes"]["versionString"]
print(f"version {vname} ({ver['attributes']['appStoreState']})")

if BUILD:
    builds = [b for b in call("GET", f"/v1/builds?filter[app]={aid}&limit=20&sort=-version")["data"]
              if b["attributes"]["version"] == BUILD]
    if not builds:
        sys.exit(f"build {BUILD} is not on App Store Connect yet")
    b = builds[0]
    if b["attributes"]["processingState"] != "VALID":
        sys.exit(f"build {BUILD} is {b['attributes']['processingState']}, not VALID yet")
    call("PATCH", f"/v1/appStoreVersions/{vid}", {"data": {
        "type": "appStoreVersions", "id": vid,
        "relationships": {"build": {"data": {"type": "builds", "id": b["id"]}}}}})
    print(f"  build {BUILD} attached")

# One open submission at a time. Reuse it rather than adding a second, which Apple refuses.
open_subs = [s for s in call("GET", f"/v1/reviewSubmissions?filter[app]={aid}"
                                    "&filter[state]=READY_FOR_REVIEW,WAITING_FOR_REVIEW,IN_REVIEW"
                                    "&limit=5")["data"]]
if open_subs:
    sub = open_subs[0]
    print(f"  reusing submission {sub['id']} ({sub['attributes']['state']})")
else:
    sub = call("POST", "/v1/reviewSubmissions", {"data": {
        "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
        "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]
    print(f"  submission {sub['id']} created")

items = call("GET", f"/v1/reviewSubmissions/{sub['id']}/items")["data"]
if not any((i["relationships"].get("appStoreVersion", {}).get("data") or {}).get("id") == vid
           for i in items):
    call("POST", "/v1/reviewSubmissionItems", {"data": {
        "type": "reviewSubmissionItems",
        "relationships": {
            "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub["id"]}},
            "appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
    print(f"  {vname} added to the submission")
else:
    print(f"  {vname} already in the submission")

if sub["attributes"]["state"] == "READY_FOR_REVIEW":
    call("PATCH", f"/v1/reviewSubmissions/{sub['id']}", {"data": {
        "type": "reviewSubmissions", "id": sub["id"], "attributes": {"submitted": True}}})
    print("  submitted")

state = call("GET", f"/v1/reviewSubmissions/{sub['id']}")["data"]["attributes"]["state"]
print("submission state:", state)
print("version state:", call("GET", f"/v1/appStoreVersions/{vid}")["data"]["attributes"]["appStoreState"])
