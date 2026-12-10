#!/bin/sh
# Vendors the shared OBD data package into the app and its golden vectors into the tests.
#
# The package lives in the automulti.com repository (obd-data/). This app carries a byte-identical copy:
# definitions in OpenCar/Resources/obd-data (bundled as a folder, read by Core/DataPackage.swift) and the
# vectors in OpenCarTests/Fixtures/obd-vectors (run by OpenCarTests/DataPackageTests.swift). Each copy has
# a MANIFEST.json with the package version and the SHA-256 of every file, so a hand edit is detectable:
# never change a vendored file here, change it in the package and run this again.
#
#   tools/sync-obd-data.sh                         # package at ../automulti.com/obd-data
#   tools/sync-obd-data.sh /path/to/obd-data       # package somewhere else
#   tools/sync-obd-data.sh --check                 # exit 1 when a vendored copy differs from its manifest
set -eu
cd "$(dirname "$0")/.."

DATA=OpenCar/Resources/obd-data
VECTORS=OpenCarTests/Fixtures/obd-vectors

if [ "${1:-}" = "--check" ]; then
    PACKAGE="${2:-../automulti.com/obd-data}"
    python3 "$PACKAGE/tools/sync.py" --check "$DATA"
    python3 "$PACKAGE/tools/sync.py" --check "$VECTORS"
    exit 0
fi

PACKAGE="${1:-../automulti.com/obd-data}"
python3 "$PACKAGE/tools/sync.py" --dest "$DATA" --vectors "$VECTORS"
echo "Run 'xcodegen generate' if files were added or removed."
