import os, urllib.error
from asc import call, app_id
# App Store Connect refuses notes over this length with a 409, after the rest of the script has run.
NOTES_LIMIT = 4000

from texts import REVIEW_NOTES

assert len(REVIEW_NOTES) <= NOTES_LIMIT, f"review notes are {len(REVIEW_NOTES)} characters, limit {NOTES_LIMIT}"

aid = app_id()
vid = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]["id"]
rd = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")["data"]
# App Store Connect carries the contact details into a new version's review detail. Take the phone from
# there when it is already set, so a routine note update does not need the number typed in again.
phone = os.environ.get("REVIEW_PHONE") or (rd or {}).get("attributes", {}).get("contactPhone")
if not phone:
    raise SystemExit("set REVIEW_PHONE: this version has no review contact phone yet")
attrs = {"contactFirstName": "Taha", "contactLastName": "Caliskan",
         "contactEmail": "alchimate@icloud.com",
         "contactPhone": phone,
         "demoAccountRequired": False, "notes": REVIEW_NOTES}
if rd:
    call("PATCH", f"/v1/appStoreReviewDetails/{rd['id']}", {"data": {
        "type": "appStoreReviewDetails", "id": rd["id"], "attributes": attrs}})
    print("review detail updated")
else:
    call("POST", "/v1/appStoreReviewDetails", {"data": {
        "type": "appStoreReviewDetails", "attributes": attrs,
        "relationships": {"appStoreVersion": {"data": {
            "type": "appStoreVersions", "id": vid}}}}})
    print("review detail created")

got = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")["data"]["attributes"]
print("  contact:", got["contactFirstName"], got["contactLastName"])
print("  email set:", bool(got.get("contactEmail")), "| phone set:", bool(got.get("contactPhone")))
print("  demo account required:", got.get("demoAccountRequired"))
print("  notes:", len(got.get("notes") or ""), "characters")
