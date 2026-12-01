# Chooses the app's price tier: free, everywhere, from now on.
#
# App Store Connect will not let a version be added for review until a tier has been chosen, and a
# price schedule object existing is not the same as a tier being chosen — this is the gap that let
# "Unable to Add for Review" through. Run it again and it replaces the schedule with the same thing.
from asc import call, app_id

TERRITORY = "USA"   # the base territory; every other store is priced from it

aid = app_id()
points = call("GET", f"/v1/apps/{aid}/appPricePoints"
                     f"?filter[territory]={TERRITORY}&limit=200")["data"]
free = next(p for p in points if float(p["attributes"]["customerPrice"]) == 0.0)
print("free price point:", free["attributes"]["customerPrice"], "in", TERRITORY)

call("POST", "/v1/appPriceSchedules", {
    "data": {"type": "appPriceSchedules", "relationships": {
        "app": {"data": {"type": "apps", "id": aid}},
        "baseTerritory": {"data": {"type": "territories", "id": TERRITORY}},
        "manualPrices": {"data": [{"type": "appPrices", "id": "${price-free}"}]}}},
    "included": [{"type": "appPrices", "id": "${price-free}", "attributes": {},
                  "relationships": {"appPricePoint": {
                      "data": {"type": "appPricePoints", "id": free["id"]}}}}]})
print("price tier set: free")
