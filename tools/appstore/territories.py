# Turns one App Store territory on or off, and prints the whole list.
#
# Availability is per app, not per version: this takes effect on what is live, not on the version waiting
# in review. There is a bulk form of this call — POST /v2/appAvailabilities with the complete set — and it
# is not used here on purpose: a wrong payload there replaces every territory at once, while PATCHing one
# territoryAvailability can only ever change the one named. A territory that this script switches off goes
# to PROCESSING_TO_NOT_AVAILABLE and is gone from that store within a few hours; switching it back on is
# the same call with --on, and the app returns without a new review.
#
#   uv run --with "pyjwt[crypto]" python territories.py                 # list
#   uv run --with "pyjwt[crypto]" python territories.py --off CHN       # remove one
#   uv run --with "pyjwt[crypto]" python territories.py --on CHN        # put it back
#
# CHN is off since 2026-12-13: App Store Connect's App Compliance section wants a Chinese security-assessment
# filing and an AIGC declaration for that store, and neither has been made. See docs/app-store.md.
import sys

from asc import app_id, call


def territories():
    """Every territory the app has a record for: code -> (id, available, statuses)."""
    out = {}
    url = f"/v2/appAvailabilities/{app_id()}/territoryAvailabilities?include=territory&limit=200"
    while url:
        page = call("GET", url)
        for t in page["data"]:
            code = (t["relationships"].get("territory", {}).get("data") or {}).get("id")
            out[code] = (t["id"], t["attributes"].get("available"),
                         t["attributes"].get("contentStatuses"))
        url = page.get("links", {}).get("next")
    return out


def main() -> None:
    args = sys.argv[1:]
    all_terr = territories()

    if not args:
        on = sorted(c for c, (_, a, _) in all_terr.items() if a)
        off = {c: s for c, (_, a, s) in all_terr.items() if not a}
        print(f"{len(on)} of {len(all_terr)} territories available")
        print("off:", off or "none")
        return

    if len(args) != 2 or args[0] not in ("--on", "--off"):
        sys.exit(__doc__ or "usage: territories.py [--on|--off] <TERRITORY>")
    want = args[0] == "--on"
    code = args[1].upper()
    if code not in all_terr:
        sys.exit(f"{code} is not a territory this app has a record for")

    tid, available, _ = all_terr[code]
    if available == want:
        print(f"{code} is already {'on' if want else 'off'}; nothing sent")
        return

    r = call("PATCH", f"/v1/territoryAvailabilities/{tid}", {"data": {
        "type": "territoryAvailabilities", "id": tid, "attributes": {"available": want}}})
    print(f"{code}: available={r['data']['attributes']['available']} "
          f"{r['data']['attributes'].get('contentStatuses')}")


if __name__ == "__main__":
    main()
