#!/usr/bin/env python3
"""Builds `OpenCar/Resources/opendbc-fw.json` from commaai/opendbc's fingerprint tables.

opendbc (https://github.com/commaai/opendbc, MIT) records, per car it supports, the firmware version
strings its ECUs answered with. We already take ECU addresses from that repository; this takes the
strings themselves, so that a part number the user's car just gave can be said to have been seen on a
named vehicle. It is a lookup of recorded text, not a diagnosis and not a model identification: one
part number is shared by many cars, opendbc only covers vehicles openpilot supports, and the table says
"seen on", never "your car is".

What is taken: the version strings, the ECU name and address they belong to, and the vehicle names
opendbc prints for that platform. Nothing else -- no DBC file, no signal definition, no control code.

    tools/import_opendbc_fw.py                 # pinned commit below, straight from raw.githubusercontent
    tools/import_opendbc_fw.py --ref master    # a different commit or branch
    tools/import_opendbc_fw.py --check         # exit 1 if the committed file differs from a fresh build

The source files are parsed with `ast`, never imported or executed: they are third-party Python.
"""

import argparse
import ast
import datetime
import json
import pathlib
import re
import sys
import urllib.request

# The commit the committed opendbc-fw.json was built from. Bump it with the data, never on its own:
# THIRD_PARTY_NOTICES.txt names this same commit and the two have to agree.
PINNED = "3846073c45e548167ffb62d1a85b8f4932c5966a"

RAW = "https://raw.githubusercontent.com/commaai/opendbc/{ref}/opendbc/car/{brand}/{name}.py"

# Brands with a fingerprint table. subaru is listed but contributes almost nothing: its strings are
# binary version bytes, not text, and the filter below drops them. That is intended -- an adapter reply
# the user can read is text, and matching on binary we cannot show would be a claim we cannot support.
BRANDS = ["volkswagen", "toyota", "hyundai", "honda", "ford", "subaru", "nissan",
          "mazda", "chrysler", "tesla", "gm", "psa", "rivian", "mg", "byd"]

OUT = pathlib.Path(__file__).resolve().parent.parent / "OpenCar" / "Resources" / "opendbc-fw.json"

# `\xf1\x87<text>\xf1\x89<text>` framing: a read-by-identifier answer with the DID echoed before each
# value. VW and Hyundai store the whole multi-DID answer in one fingerprint; the rest store one value.
MARKER = re.compile(rb"\xf1([\x00\x80-\x9f])")

MIN_LENGTH = 8

DID_NAME = {0x87: "part_number", 0x89: "software", 0x91: "hardware",
            0x00: "version", 0x81: "version", 0x88: "version", 0x95: "software"}


def fetch(ref, brand, name):
    url = RAW.format(ref=ref, brand=brand, name=name)
    try:
        with urllib.request.urlopen(url, timeout=60) as r:
            return r.read().decode()
    except Exception as e:  # a brand without that file is not an error
        print(f"  {brand}/{name}.py: {e}", file=sys.stderr)
        return None


def segments(raw: bytes):
    """The readable values inside one fingerprint, as (did_key, text) pairs."""
    out = []
    hits = list(MARKER.finditer(raw))
    if hits:
        for i, m in enumerate(hits):
            end = hits[i + 1].start() if i + 1 < len(hits) else len(raw)
            out.append((m.group(1)[0], raw[m.end():end]))
    else:
        out.append((None, raw))

    found = []
    for did, payload in out:
        # Toyota writes two values in one fingerprint, separated by NUL padding, and prefixes some with
        # a binary marker byte; VW's \xf1\x82 block and subaru's versions are binary throughout and the
        # printable test below drops them.
        for chunk in re.split(rb"\x00+", payload):
            text = chunk.lstrip(b"\x00\x01\x02\x03\x04\x05\x06\x07\x08").strip()
            if not (MIN_LENGTH <= len(text) <= 48):
                continue
            if not all(0x20 <= b < 0x7F for b in text):
                continue
            s = " ".join(text.decode("ascii").split())
            if not (any(c.isdigit() for c in s) and any(c.isalpha() for c in s)):
                continue                               # punctuation or digits alone identify nothing
            found.append((DID_NAME.get(did, "version") if did is not None else "version", s))
    return found


def car_names(values_src):
    """CAR member -> the vehicle names opendbc prints for it (`XCarDocs("Volkswagen Golf 2015-20")`)."""
    names = {}
    tree = ast.parse(values_src)
    for node in ast.walk(tree):
        if not (isinstance(node, ast.ClassDef) and node.name == "CAR"):
            continue
        for stmt in node.body:
            if not (isinstance(stmt, ast.Assign) and isinstance(stmt.targets[0], ast.Name)):
                continue
            member, got = stmt.targets[0].id, []
            for call in ast.walk(stmt.value):
                if (isinstance(call, ast.Call) and isinstance(call.func, ast.Name)
                        and call.func.id.endswith("CarDocs") and call.args
                        and isinstance(call.args[0], ast.Constant)
                        and isinstance(call.args[0].value, str)):
                    got.append(call.args[0].value)
            if got:
                names[member] = got
    return names


def fingerprints(src):
    """FW_VERSIONS as {CAR member: [(ecu, address, [raw bytes])]}, read without executing the file."""
    tree = ast.parse(src)
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and node.targets and isinstance(node.targets[0], ast.Name):
            target = node.targets[0]
        elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            target = node.target          # ford: `FW_VERSIONS: OfflineFwVersions = {...}`
        else:
            continue
        if not (target.id == "FW_VERSIONS" and isinstance(node.value, ast.Dict)):
            continue
        out = {}
        for car_key, ecus in zip(node.value.keys, node.value.values):
            if not (isinstance(car_key, ast.Attribute) and isinstance(ecus, ast.Dict)):
                continue
            rows = []
            for ecu_key, versions in zip(ecus.keys, ecus.values):
                if not (isinstance(ecu_key, ast.Tuple) and len(ecu_key.elts) >= 2
                        and isinstance(ecu_key.elts[0], ast.Attribute)
                        and isinstance(versions, ast.List)):
                    continue
                addr = ecu_key.elts[1]
                rows.append((
                    ecu_key.elts[0].attr,
                    addr.value if isinstance(addr, ast.Constant) and isinstance(addr.value, int) else None,
                    [v.value for v in versions.elts
                     if isinstance(v, ast.Constant) and isinstance(v.value, bytes)],
                ))
            if rows:
                out[car_key.attr] = rows
        return out
    return {}


def build(ref):
    vehicles, ecus, entries = [], [], {}
    v_index, e_index = {}, {}

    def intern(table, index, value):
        if value not in index:
            index[value] = len(table)
            table.append(value)
        return index[value]

    for brand in BRANDS:
        fp = fetch(ref, brand, "fingerprints")
        if fp is None:
            continue
        names = car_names(fetch(ref, brand, "values") or "")
        table = fingerprints(fp)
        kept = 0
        for member, rows in sorted(table.items()):
            labels = names.get(member) or [member.replace("_", " ").title()]
            v_ids = sorted(intern(vehicles, v_index, n) for n in labels)
            for ecu, addr, raws in rows:
                e_id = intern(ecus, e_index, ecu)
                for raw in raws:
                    for did_key, text in segments(raw):
                        row = entries.setdefault(text, {"v": [], "e": [], "a": [], "d": []})
                        for key, vals in (("v", v_ids), ("e", [e_id]),
                                          ("a", [addr] if addr is not None else []), ("d", [did_key])):
                            for val in vals:
                                if val not in row[key]:
                                    row[key].append(val)
                        kept += 1
        print(f"  {brand}: {len(table)} platforms, {kept} values")

    for row in entries.values():
        for key in row:
            row[key].sort(key=lambda x: (x is None, x))

    return {
        "schema": 1,
        "kind": "firmware_sightings",
        "title": "Firmware version strings opendbc recorded, and the vehicles they were read on",
        "note": ("A lookup of text, not an identification. One part number is shared by many cars, and "
                 "opendbc only covers vehicles openpilot supports, so a hit means the string was recorded "
                 "on that vehicle -- never that this is that vehicle. A miss means nothing at all. Built "
                 "by tools/import_opendbc_fw.py; do not edit by hand."),
        "source": {
            "name": "commaai/opendbc",
            "url": "https://github.com/commaai/opendbc",
            "license": "MIT",
            "copyright": "Copyright (c) 2020, Comma.ai, Inc.",
            "commit": ref,
            "files": "opendbc/car/<brand>/fingerprints.py and values.py",
            "retrieved": datetime.date.today().isoformat(),
            "use": "data",
        },
        "fields": {"v": "indices into vehicles", "e": "indices into ecus",
                   "a": "diagnostic request addresses", "d": "which identification value this is"},
        "vehicles": vehicles,
        "ecus": ecus,
        "entries": entries,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", default=PINNED, help="opendbc commit or branch (default: the pinned commit)")
    ap.add_argument("--check", action="store_true", help="exit 1 if the committed file is out of date")
    args = ap.parse_args()

    print(f"opendbc @ {args.ref}")
    data = build(args.ref)
    text = json.dumps(data, indent=1, sort_keys=False, ensure_ascii=False) + "\n"

    if args.check:
        current = OUT.read_text() if OUT.exists() else ""
        fresh = json.loads(text)
        old = json.loads(current) if current else {}
        for d in (fresh, old):
            d.get("source", {}).pop("retrieved", None)
        if fresh != old:
            print("opendbc-fw.json is out of date; run tools/import_opendbc_fw.py", file=sys.stderr)
            return 1
        print("opendbc-fw.json is up to date")
        return 0

    OUT.write_text(text)
    print(f"{OUT}: {len(data['entries'])} strings, {len(data['vehicles'])} vehicles, "
          f"{OUT.stat().st_size // 1024} KiB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
