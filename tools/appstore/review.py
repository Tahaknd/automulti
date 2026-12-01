import os, urllib.error
from asc import call, app_id
from texts import REVIEW_NOTES

aid = app_id()
vid = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]["id"]
attrs = {"contactFirstName": "Taha", "contactLastName": "Caliskan",
         "contactEmail": "alchimate@icloud.com",
         "contactPhone": os.environ["REVIEW_PHONE"],
         "demoAccountRequired": False, "notes": REVIEW_NOTES}
rd = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")["data"]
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
